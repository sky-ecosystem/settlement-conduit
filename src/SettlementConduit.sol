// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Dai Foundation
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

pragma solidity 0.8.24;

interface VatLike {
    function live() external view returns (uint256);
    function hope(address usr) external;
    function suck(address u, address v, uint256 rad) external;
}

interface UsdsJoinLike {
    function vat() external view returns (address);
    function usds() external view returns (address);
    function join(address usr, uint256 wad) external;
    function exit(address usr, uint256 wad) external;
}

interface GemLike {
    function approve(address spender, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
}

interface AllocatorVaultLike {
    function ilk() external view returns (bytes32);
    function buffer() external view returns (address);
    function draw(uint256 wad) external;
}

/// @title SettlementConduit
/// @notice Executes approved settlement legs between Sky Core and a Prime outside of ordinary executive spells.
/// @dev A settlement is made of gross legs that are never netted against each other:
///      - `PrimeToCore` pulls USDS from the Prime's buffer into this contract and joins it into the Vow, so that
///        Core's surplus increases by the amount. When the route has an AllocatorVault the USDS is first drawn from
///        it into the buffer and the Prime's debt increases as well; otherwise the Prime funds its buffer itself.
///      - `CoreToPrime` sucks internal dai from the Vow into this contract and exits it as USDS to the Prime's
///        configured recipient, normally its SubProxy. The Vow's `sin` increases by the amount.
///      Amounts are calculated, challenged and approved off-chain. Approvers record each approved leg on-chain,
///      operators execute it once its delay has elapsed, and governance (wards) controls every route, limit and role.
///      Nothing executes while `stopped` is set or the Vat is not live.
contract SettlementConduit {
    // --- Types ---

    /// @notice Direction of a settlement leg.
    enum Leg {
        PrimeToCore, // The Prime pays Core: a vault draw joined into the Vow
        CoreToPrime // Core pays the Prime: a Vow suck exited to the recipient
    }

    /// @notice Lifecycle state of a settlement leg.
    enum Status {
        None, // Never approved
        Pending, // Approved and waiting for execution
        Done, // Executed
        Cancelled // Cancelled before execution
    }

    /// @notice Fixed settlement route of a counterparty, keyed by ilk.
    /// @dev `PrimeToCore` legs need `buffer`; `CoreToPrime` legs need `recipient`. A route with only `recipient` set
    ///      describes an approved settlement recipient that is not a Prime, such as a SubProxy without an
    ///      allocator vault. A route with `buffer` but no `vault` describes a Prime that funds its buffer itself,
    ///      for example through its own ALM controller and rate limits, instead of letting this contract draw.
    struct Route {
        address vault; // AllocatorVault drawn from by `PrimeToCore` legs, if any; its `ilk()` must equal the key
        address buffer; // Address `PrimeToCore` legs pull USDS from; the vault's AllocatorBuffer when a vault is set
        address recipient; // Only allowed destination of `CoreToPrime` legs, normally the Prime's SubProxy
    }

    /// @notice Amount executed per ilk and leg in the current cap period.
    /// @dev A period is one `window`-long span aligned to multiples of `window` since the Unix epoch. The counter
    ///      restarts when an execution falls in a different period than the previous one, under the window in
    ///      force at that time. Filing a new `window` therefore never grants a fresh cap by itself: a longer window
    ///      extends the running period, and a shorter one ends it only if the previous execution already falls in
    ///      an earlier period of the new length.
    struct Spent {
        uint256 wad; // Amount in USDS with 18 decimals executed in the current period
        uint256 last; // Timestamp of the last execution, which fixes the current period
    }

    /// @notice An approved settlement leg.
    struct Settlement {
        bytes32 ilk; // Route key
        Leg leg; // Direction
        Status status; // Lifecycle state
        uint256 wad; // Amount in USDS with 18 decimals
        uint256 eta; // Earliest timestamp at which the leg can be executed
        uint256 prior; // Id of a leg that must be `Done` before this one executes; 0 for none
        bytes32 ref; // Off-chain reference such as the settlement period; unique per `(ilk, leg)`
        bytes32 route; // Route hash at approval time; execution requires the route to be unchanged
    }

    // --- Storage ---

    /// @notice Admin addresses, expected to be the PauseProxy and the Mom.
    mapping(address => uint256) public wards;
    /// @notice Addresses allowed to approve and cancel settlement legs.
    mapping(address => uint256) public approvers;
    /// @notice Addresses allowed to execute approved settlement legs.
    mapping(address => uint256) public operators;
    /// @notice Settlement routes keyed by ilk.
    mapping(bytes32 => Route) public routes;
    /// @notice Max amount per ilk and leg that can be executed within one cap period. Defaults to 0: nothing
    ///         executes. Periods are fixed, so up to twice this amount can execute across a period boundary.
    mapping(bytes32 => mapping(Leg => uint256)) public cap;
    /// @notice Amount per ilk and leg already executed in the current cap period, and when it was last executed.
    mapping(bytes32 => mapping(Leg => Spent)) public spent;
    /// @notice Settlement legs keyed by id. Ids start at 1.
    mapping(uint256 => Settlement) public settlements;
    /// @notice Id of the pending or done leg registered under `keccak256(abi.encode(ilk, leg, ref))`, 0 if none.
    mapping(bytes32 => uint256) public lookup;
    /// @notice Last assigned settlement id.
    uint256 public count;
    /// @notice Halts approvals and executions when non-zero. Cancellations stay available.
    uint256 public stopped;
    /// @notice Seconds that must elapse between the approval and the execution of a leg.
    uint256 public delay;
    /// @notice Length in seconds of a cap period, aligned to multiples of it since the Unix epoch. 0 means caps
    ///         never reset. See `Spent` for the effect of a change on running periods.
    uint256 public window;

    // --- Constants ---

    uint256 internal constant RAY = 10 ** 27;

    // --- Immutables ---

    /// @notice The Vat.
    VatLike public immutable vat;
    /// @notice The UsdsJoin adapter.
    UsdsJoinLike public immutable usdsJoin;
    /// @notice The USDS token.
    GemLike public immutable usds;
    /// @notice The Vow. It receives `PrimeToCore` joins and books the `sin` of `CoreToPrime` payments.
    address public immutable vow;

    // --- Events ---

    /// @notice `usr` was granted admin access.
    /// @param usr The address.
    event Rely(address indexed usr);
    /// @notice `usr` lost admin access.
    /// @param usr The address.
    event Deny(address indexed usr);
    /// @notice `usr` was granted approver access.
    /// @param usr The address.
    event AddApprover(address indexed usr);
    /// @notice `usr` lost approver access.
    /// @param usr The address.
    event RemoveApprover(address indexed usr);
    /// @notice `usr` was granted operator access.
    /// @param usr The address.
    event AddOperator(address indexed usr);
    /// @notice `usr` lost operator access.
    /// @param usr The address.
    event RemoveOperator(address indexed usr);
    /// @notice A global parameter was set.
    /// @param what The parameter name.
    /// @param data The new value.
    event File(bytes32 indexed what, uint256 data);
    /// @notice A route address of `ilk` was set.
    /// @param ilk The route key.
    /// @param what The route element name.
    /// @param data The new address.
    event File(bytes32 indexed ilk, bytes32 indexed what, address data);
    /// @notice A limit of `ilk` was set.
    /// @param ilk The route key.
    /// @param what The limit name.
    /// @param data The new value.
    event File(bytes32 indexed ilk, bytes32 indexed what, uint256 data);
    /// @notice A settlement leg was approved.
    /// @param id Id of the leg.
    /// @param ilk Route key.
    /// @param leg Direction.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param eta Earliest execution timestamp.
    /// @param prior Id of the leg that must execute first, 0 for none.
    /// @param ref Off-chain reference.
    event Approve(
        uint256 indexed id, bytes32 indexed ilk, Leg indexed leg, uint256 wad, uint256 eta, uint256 prior, bytes32 ref
    );
    /// @notice A pending settlement leg was cancelled.
    /// @param id Id of the leg.
    event Cancel(uint256 indexed id);
    /// @notice A settlement leg was executed.
    /// @param id Id of the leg.
    /// @param ilk Route key.
    /// @param leg Direction.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param to Where the value went: the Vow for `PrimeToCore`, the recipient for `CoreToPrime`.
    event Exec(uint256 indexed id, bytes32 indexed ilk, Leg indexed leg, uint256 wad, address to);

    // --- Modifiers ---

    modifier auth() {
        require(wards[msg.sender] == 1, "SettlementConduit/not-authorized");
        _;
    }

    // --- Constructor ---

    /// @param usdsJoin_ The UsdsJoin adapter. The Vat and the USDS token are read from it.
    /// @param vow_ The Vow.
    constructor(address usdsJoin_, address vow_) {
        wards[msg.sender] = 1;
        emit Rely(msg.sender);

        usdsJoin = UsdsJoinLike(usdsJoin_);
        vat = VatLike(usdsJoin.vat());
        usds = GemLike(usdsJoin.usds());
        vow = vow_;

        // Let UsdsJoin move this contract's internal dai on `exit` and burn its USDS on `join`.
        vat.hope(usdsJoin_);
        require(usds.approve(usdsJoin_, type(uint256).max), "SettlementConduit/approve-failed");
    }

    // --- Administration ---

    /// @notice Grants admin access to `usr`.
    /// @param usr The address.
    function rely(address usr) external auth {
        wards[usr] = 1;
        emit Rely(usr);
    }

    /// @notice Revokes admin access from `usr`.
    /// @param usr The address.
    function deny(address usr) external auth {
        wards[usr] = 0;
        emit Deny(usr);
    }

    /// @notice Allows `usr` to approve and cancel settlement legs.
    /// @param usr The address.
    function addApprover(address usr) external auth {
        approvers[usr] = 1;
        emit AddApprover(usr);
    }

    /// @notice Stops `usr` from approving and cancelling settlement legs.
    /// @param usr The address.
    function removeApprover(address usr) external auth {
        approvers[usr] = 0;
        emit RemoveApprover(usr);
    }

    /// @notice Allows `usr` to execute approved settlement legs.
    /// @param usr The address.
    function addOperator(address usr) external auth {
        operators[usr] = 1;
        emit AddOperator(usr);
    }

    /// @notice Stops `usr` from executing approved settlement legs.
    /// @param usr The address.
    function removeOperator(address usr) external auth {
        operators[usr] = 0;
        emit RemoveOperator(usr);
    }

    /// @notice Sets a global parameter.
    /// @dev Filing `"window"` does not reset any cap counter; see `Spent` for how running periods are affected.
    /// @param what `"stopped"` (non-zero halts approvals and executions), `"delay"` or `"window"`.
    /// @param data The new value.
    function file(bytes32 what, uint256 data) external auth {
        if (what == "stopped") stopped = data;
        else if (what == "delay") delay = data;
        else if (what == "window") window = data;
        else revert("SettlementConduit/file-unrecognized-param");
        emit File(what, data);
    }

    /// @notice Sets a route address of `ilk`.
    /// @dev Filing `"vault"` also stores the vault's buffer, and `"buffer"` can only be filed while no vault is set,
    ///      so that a drawn amount is always pulled from where the vault minted it. Any change invalidates the
    ///      pending legs of `ilk` until the route is restored or they are cancelled and re-approved.
    /// @param ilk The route key. It must equal the vault's `ilk()` when a vault is filed.
    /// @param what `"vault"`, `"buffer"` or `"recipient"`.
    /// @param data The new address. Zero clears the route element.
    function file(bytes32 ilk, bytes32 what, address data) external auth {
        Route storage r = routes[ilk];
        if (what == "vault") {
            if (data != address(0)) {
                require(AllocatorVaultLike(data).ilk() == ilk, "SettlementConduit/ilk-mismatch");
                r.buffer = AllocatorVaultLike(data).buffer();
            } else {
                r.buffer = address(0);
            }
            r.vault = data;
        } else if (what == "buffer") {
            require(r.vault == address(0), "SettlementConduit/vault-set");
            r.buffer = data;
        } else if (what == "recipient") {
            r.recipient = data;
        } else {
            revert("SettlementConduit/file-unrecognized-param");
        }
        emit File(ilk, what, data);
    }

    /// @notice Sets a limit of `ilk`.
    /// @param ilk The route key.
    /// @param what `"capPrimeToCore"` or `"capCoreToPrime"`: max amount of that leg executable within one cap
    ///             period.
    /// @param data The new value in USDS with 18 decimals.
    function file(bytes32 ilk, bytes32 what, uint256 data) external auth {
        if (what == "capPrimeToCore") cap[ilk][Leg.PrimeToCore] = data;
        else if (what == "capCoreToPrime") cap[ilk][Leg.CoreToPrime] = data;
        else revert("SettlementConduit/file-unrecognized-param");
        emit File(ilk, what, data);
    }

    // --- Settlement approval ---

    /// @notice Records an approved settlement leg so that an operator can execute it once `delay` has elapsed.
    /// @dev The leg is bound to the current route of `ilk` and executes against it verbatim. Approvers are trusted
    ///      to submit the amounts approved off-chain; caps bound the damage of a wrong submission.
    /// @param ilk Route key of the counterparty.
    /// @param leg Direction of the leg.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param ref Off-chain reference such as the settlement period. Only one pending or done leg can exist per
    ///            `(ilk, leg, ref)`, so a correction of an executed leg needs a new reference.
    /// @param prior Id of any leg that must be executed before this one, 0 for none. Prime-to-Core goes first, so a
    ///              `CoreToPrime` leg names the `PrimeToCore` leg of the same settlement when there is one.
    /// @return id Id of the new leg.
    function approve(bytes32 ilk, Leg leg, uint256 wad, bytes32 ref, uint256 prior) external returns (uint256 id) {
        require(approvers[msg.sender] == 1, "SettlementConduit/not-approver");
        require(stopped == 0, "SettlementConduit/stopped");
        require(wad > 0, "SettlementConduit/zero-wad");

        Route storage r = routes[ilk];
        require(
            leg == Leg.PrimeToCore ? r.buffer != address(0) : r.recipient != address(0),
            "SettlementConduit/route-not-set"
        );
        Status priorStatus = settlements[prior].status;
        require(
            prior == 0 || priorStatus == Status.Pending || priorStatus == Status.Done, "SettlementConduit/invalid-prior"
        );
        bytes32 key = keccak256(abi.encode(ilk, leg, ref));
        require(lookup[key] == 0, "SettlementConduit/ref-already-used");

        id = ++count;
        lookup[key] = id;
        uint256 eta = block.timestamp + delay;
        settlements[id] = Settlement({
            ilk: ilk, leg: leg, status: Status.Pending, wad: wad, eta: eta, prior: prior, ref: ref, route: _route(ilk)
        });
        emit Approve(id, ilk, leg, wad, eta, prior, ref);
    }

    /// @notice Cancels a pending settlement leg and frees its reference.
    /// @dev Available to approvers and wards, also while stopped. Legs that depend on `id` can no longer execute.
    /// @param id Id of the leg.
    function cancel(uint256 id) external {
        require(approvers[msg.sender] == 1 || wards[msg.sender] == 1, "SettlementConduit/not-authorized");
        Settlement storage s = settlements[id];
        require(s.status == Status.Pending, "SettlementConduit/not-pending");
        s.status = Status.Cancelled;
        delete lookup[keccak256(abi.encode(s.ilk, s.leg, s.ref))];
        emit Cancel(id);
    }

    // --- Settlement execution ---

    /// @notice Executes a pending settlement leg.
    /// @dev The whole leg completes atomically or the call reverts and the leg stays pending, for example when
    ///      the Prime's debt ceiling has no headroom for a `PrimeToCore` draw or its buffer is not funded yet.
    ///      Requirements:
    ///      - The caller is an operator, the contract is not stopped and the Vat is live.
    ///      - The leg is pending, its `eta` has passed and its `prior` leg, if any, is done.
    ///      - The route of its `ilk` is unchanged since approval.
    ///      - The amount fits in the remaining cap of `(ilk, leg)` for the current cap period.
    /// @param id Id of the leg.
    function exec(uint256 id) external {
        require(operators[msg.sender] == 1, "SettlementConduit/not-operator");
        require(stopped == 0, "SettlementConduit/stopped");
        require(vat.live() == 1, "SettlementConduit/vat-not-live");

        Settlement storage s = settlements[id];
        require(s.status == Status.Pending, "SettlementConduit/not-pending");
        require(block.timestamp >= s.eta, "SettlementConduit/premature");
        require(s.prior == 0 || settlements[s.prior].status == Status.Done, "SettlementConduit/prior-not-done");
        require(s.route == _route(s.ilk), "SettlementConduit/route-changed");

        Spent storage p = spent[s.ilk][s.leg];
        // A new cap period starts when this execution falls in a different window than the previous one.
        if (window != 0 && block.timestamp / window != p.last / window) p.wad = 0;
        uint256 total = p.wad + s.wad;
        require(total <= cap[s.ilk][s.leg], "SettlementConduit/cap-exceeded");
        p.wad = total;
        p.last = block.timestamp;

        s.status = Status.Done;

        Route storage r = routes[s.ilk];
        address to;
        if (s.leg == Leg.PrimeToCore) {
            // With a vault, increase the Prime's debt and mint the USDS into its buffer first. Without one, the
            // Prime has funded the buffer itself and the pull below reverts until it holds the amount.
            if (r.vault != address(0)) AllocatorVaultLike(r.vault).draw(s.wad);
            // Pulling from the buffer relies on the allowance granted by its wards to this contract.
            // forge-lint: disable-next-line(arbitrary-send-erc20)
            require(usds.transferFrom(r.buffer, address(this), s.wad), "SettlementConduit/transfer-failed");
            usdsJoin.join(vow, s.wad);
            to = vow;
        } else {
            // Book the payment as Vow sin, then exit the resulting internal dai as USDS to the recipient.
            vat.suck(vow, address(this), s.wad * RAY);
            usdsJoin.exit(r.recipient, s.wad);
            to = r.recipient;
        }
        emit Exec(id, s.ilk, s.leg, s.wad, to);
    }

    // --- Internals ---

    /// @dev Hash of the current route of `ilk`, used to detect route changes between approval and execution.
    function _route(bytes32 ilk) internal view returns (bytes32) {
        Route storage r = routes[ilk];
        return keccak256(abi.encode(r.vault, r.buffer, r.recipient));
    }
}
