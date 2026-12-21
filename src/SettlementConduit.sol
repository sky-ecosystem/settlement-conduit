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
/// @dev A settlement is made of gross legs that are never netted against each other. Each leg runs through one of
///      three execution paths, configured per ilk by governance and selected by the approver:
///      - `Draw`, a `PrimeToCore` leg: draws USDS from the Prime's AllocatorVault into the vault's buffer, pulls it
///        into this contract and joins it into the Vow. Core's surplus and the Prime's debt both increase.
///      - `Pull`, a `PrimeToCore` leg: pulls USDS the Prime has already placed in a pre-funded buffer and joins it
///        into the Vow. Core's surplus increases; no debt changes.
///      - `Send`, a `CoreToPrime` leg: sucks internal dai from the Vow into this contract and exits it as USDS to
///        the configured recipient, normally the Prime's SubProxy. The Vow's `sin` increases.
///      Caps and replay protection are shared by the paths of one direction, so a Prime with both `Draw` and `Pull`
///      configured has one `PrimeToCore` cap and one reference namespace.
///      Amounts are calculated, challenged and approved off-chain. Approvers record each approved leg on-chain,
///      operators execute it once its delay has elapsed, and governance (wards) controls every route, limit and role.
///      Nothing executes while `stopped` is set or the Vat is not live.
contract SettlementConduit {
    // --- Types ---

    /// @notice Direction of a settlement leg.
    enum Leg {
        PrimeToCore, // The Prime pays Core: USDS joined into the Vow
        CoreToPrime // Core pays the Prime: a Vow suck exited to the recipient
    }

    /// @notice Execution path of a settlement leg. `Draw` and `Pull` are `PrimeToCore` legs, `Send` is `CoreToPrime`.
    enum Path {
        Draw, // Draw from an AllocatorVault into its buffer, then pull from that buffer
        Pull, // Pull from a pre-funded buffer
        Send // Send to a recipient
    }

    /// @notice Lifecycle state of a settlement leg.
    enum Status {
        None, // Never approved
        Pending, // Approved and waiting for execution
        Done, // Executed by this contract
        Cancelled, // Cancelled before execution; its reference is free again
        Closed // Settled outside this contract, as recorded by governance; its reference stays consumed
    }

    /// @notice Amount executed per ilk and leg in the current cap period.
    /// @dev A period is one `window`-long span aligned to multiples of `window` since the Unix epoch. The counter
    ///      restarts when an execution falls in a different period than the previous one, under the window in
    ///      force at that time, so filing a new `window` never grants a fresh cap by itself. Two effects of a
    ///      change are accepted, as both stay within the caps that were in force: a longer window counts only the
    ///      running period's spend and not that of earlier periods it now covers, and a new window that is not a
    ///      multiple of the previous one can move the next restart earlier. Governance files a new window at a
    ///      boundary of the new length and together with the cap that goes with it.
    struct Spent {
        uint256 wad; // Amount in USDS with 18 decimals executed in the current period
        uint256 last; // Timestamp of the last execution, which fixes the current period
    }

    /// @notice An approved settlement leg.
    struct Settlement {
        bytes32 ilk; // Route key
        Path path; // Execution path; it fixes the direction
        Status status; // Lifecycle state
        uint256 wad; // Amount in USDS with 18 decimals
        uint256 eta; // Earliest timestamp at which the leg can be executed
        uint256 prior; // Id of a leg that must be `Done` or `Closed` before this one executes; 0 for none
        bytes32 ref; // Off-chain reference such as the settlement period; unique per `(ilk, leg)`
        address target; // Address of the path at approval time; execution requires it to be unchanged
    }

    // --- Storage ---

    /// @notice Admin addresses, expected to be the PauseProxy and the Mom.
    mapping(address => uint256) public wards;
    /// @notice Addresses allowed to approve and cancel settlement legs.
    mapping(address => uint256) public approvers;
    /// @notice Addresses allowed to execute approved settlement legs.
    mapping(address => uint256) public operators;
    /// @notice Address of each execution path per ilk: the AllocatorVault of `Draw`, the buffer of `Pull` and the
    ///         recipient of `Send`. Zero disables the path.
    mapping(bytes32 => mapping(Path => address)) public routes;
    /// @notice Max amount per ilk and leg that can be executed within one cap period. Defaults to 0: nothing
    ///         executes. Periods are fixed, so up to twice this amount can execute across a period boundary.
    mapping(bytes32 => mapping(Leg => uint256)) public cap;
    /// @notice Amount per ilk and leg already executed in the current cap period, and when it was last executed.
    mapping(bytes32 => mapping(Leg => Spent)) public spent;
    /// @notice Settlement legs keyed by id. Ids start at 1.
    mapping(uint256 => Settlement) public settlements;
    /// @notice Id of the pending, done or closed leg registered under `(ilk, leg, ref)`, 0 if none.
    mapping(bytes32 => mapping(Leg => mapping(bytes32 => uint256))) public lookup;
    /// @notice Last assigned settlement id.
    uint256 public count;
    /// @notice Halts approvals and executions when non-zero. Cancellations and closures stay available.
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
    /// @notice An execution path of `ilk` was set.
    /// @param ilk The route key.
    /// @param what The path name.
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
    /// @param path Execution path.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param eta Earliest execution timestamp.
    /// @param prior Id of the leg that must settle first, 0 for none.
    /// @param ref Off-chain reference.
    event Approve(
        uint256 indexed id, bytes32 indexed ilk, Path indexed path, uint256 wad, uint256 eta, uint256 prior, bytes32 ref
    );
    /// @notice A pending settlement leg was cancelled.
    /// @param id Id of the leg.
    event Cancel(uint256 indexed id);
    /// @notice A pending settlement leg was recorded as settled outside this contract.
    /// @param id Id of the leg.
    event Close(uint256 indexed id);
    /// @notice A settlement leg was executed.
    /// @param id Id of the leg.
    /// @param ilk Route key.
    /// @param path Execution path.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param to Where the value went: the Vow for `PrimeToCore` legs, the recipient for `CoreToPrime` legs.
    event Exec(uint256 indexed id, bytes32 indexed ilk, Path indexed path, uint256 wad, address to);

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

    /// @notice Sets the address of an execution path of `ilk`.
    /// @dev Changing a path invalidates the pending legs approved on it until it is restored or they are cancelled
    ///      and re-approved. The other paths of the ilk and their pending legs are unaffected.
    /// @param ilk The route key. It must equal the vault's `ilk()` when a `"draw"` vault is filed.
    /// @param what `"draw"` (an AllocatorVault), `"pull"` (a pre-funded buffer) or `"send"` (a recipient).
    /// @param data The new address. Zero disables the path.
    function file(bytes32 ilk, bytes32 what, address data) external auth {
        if (what == "draw") {
            if (data != address(0)) require(AllocatorVaultLike(data).ilk() == ilk, "SettlementConduit/ilk-mismatch");
            routes[ilk][Path.Draw] = data;
        } else if (what == "pull") {
            routes[ilk][Path.Pull] = data;
        } else if (what == "send") {
            routes[ilk][Path.Send] = data;
        } else {
            revert("SettlementConduit/file-unrecognized-param");
        }
        emit File(ilk, what, data);
    }

    /// @notice Sets a limit of `ilk`.
    /// @param ilk The route key.
    /// @param what `"capPrimeToCore"` or `"capCoreToPrime"`: max amount of that leg executable within one cap
    ///             period, whichever path it runs through.
    /// @param data The new value in USDS with 18 decimals.
    function file(bytes32 ilk, bytes32 what, uint256 data) external auth {
        if (what == "capPrimeToCore") cap[ilk][Leg.PrimeToCore] = data;
        else if (what == "capCoreToPrime") cap[ilk][Leg.CoreToPrime] = data;
        else revert("SettlementConduit/file-unrecognized-param");
        emit File(ilk, what, data);
    }

    // --- Settlement approval ---

    /// @notice Records an approved settlement leg so that an operator can execute it once `delay` has elapsed.
    /// @dev The leg is bound to the current address of its path and executes against it verbatim. Approvers are
    ///      trusted to submit the amounts approved off-chain; caps bound the damage of a wrong submission.
    /// @param ilk Route key of the counterparty.
    /// @param path Execution path, which must be configured for `ilk`. It fixes the direction of the leg.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param ref Off-chain reference such as the settlement period. Only one pending, done or closed leg can exist
    ///            per `(ilk, leg, ref)` across both `PrimeToCore` paths, so a correction of a settled leg needs a
    ///            new reference.
    /// @param prior Id of any leg that must be settled before this one, 0 for none. The approver sets the
    ///              dependency: Prime-to-Core goes first, so a `Send` leg names the `Draw` or `Pull` leg of the
    ///              same settlement when there is one.
    /// @return id Id of the new leg.
    function approve(bytes32 ilk, Path path, uint256 wad, bytes32 ref, uint256 prior) external returns (uint256 id) {
        require(approvers[msg.sender] == 1, "SettlementConduit/not-approver");
        require(stopped == 0, "SettlementConduit/stopped");
        require(wad > 0, "SettlementConduit/zero-wad");

        address target = routes[ilk][path];
        require(target != address(0), "SettlementConduit/route-not-set");
        Status priorStatus = settlements[prior].status;
        require(prior == 0 || priorStatus == Status.Pending || _settled(priorStatus), "SettlementConduit/invalid-prior");
        Leg leg = _leg(path);
        require(lookup[ilk][leg][ref] == 0, "SettlementConduit/ref-already-used");

        id = ++count;
        lookup[ilk][leg][ref] = id;
        uint256 eta = block.timestamp + delay;
        settlements[id] = Settlement({
            ilk: ilk, path: path, status: Status.Pending, wad: wad, eta: eta, prior: prior, ref: ref, target: target
        });
        emit Approve(id, ilk, path, wad, eta, prior, ref);
    }

    /// @notice Cancels a pending settlement leg and frees its reference.
    /// @dev Available to approvers and wards, also while stopped. Legs that depend on `id` can no longer execute
    ///      unless they are cancelled and re-approved with a new `prior`.
    /// @param id Id of the leg.
    function cancel(uint256 id) external {
        require(approvers[msg.sender] == 1 || wards[msg.sender] == 1, "SettlementConduit/not-authorized");
        Settlement storage s = settlements[id];
        require(s.status == Status.Pending, "SettlementConduit/not-pending");
        s.status = Status.Cancelled;
        delete lookup[s.ilk][_leg(s.path)][s.ref];
        emit Cancel(id);
    }

    /// @notice Records that a pending settlement leg was settled outside this contract, for example by an executive
    ///         that paid it directly. No funds move.
    /// @dev Available to wards only, also while stopped. The reference stays consumed, so the same obligation
    ///      cannot be approved again, and legs that depend on `id` become executable.
    /// @param id Id of the leg.
    function close(uint256 id) external auth {
        Settlement storage s = settlements[id];
        require(s.status == Status.Pending, "SettlementConduit/not-pending");
        s.status = Status.Closed;
        emit Close(id);
    }

    // --- Settlement execution ---

    /// @notice Executes a pending settlement leg.
    /// @dev The whole leg completes atomically or the call reverts and the leg stays pending, for example when
    ///      the Prime's debt ceiling has no headroom for a `Draw` or a `Pull` buffer is not funded yet.
    ///      Requirements:
    ///      - The caller is an operator, the contract is not stopped and the Vat is live.
    ///      - The leg is pending, its `eta` has passed and its `prior` leg, if any, is done or closed.
    ///      - The address of its path is unchanged since approval.
    ///      - The amount fits in the remaining cap of `(ilk, leg)` for the current cap period.
    /// @param id Id of the leg.
    function exec(uint256 id) external {
        require(operators[msg.sender] == 1, "SettlementConduit/not-operator");
        require(stopped == 0, "SettlementConduit/stopped");
        require(vat.live() == 1, "SettlementConduit/vat-not-live");

        Settlement storage s = settlements[id];
        require(s.status == Status.Pending, "SettlementConduit/not-pending");
        require(block.timestamp >= s.eta, "SettlementConduit/premature");
        require(s.prior == 0 || _settled(settlements[s.prior].status), "SettlementConduit/prior-not-done");
        address target = routes[s.ilk][s.path];
        require(target == s.target, "SettlementConduit/route-changed");

        Leg leg = _leg(s.path);
        Spent storage p = spent[s.ilk][leg];
        // A new cap period starts when this execution falls in a different window than the previous one.
        bool reset = window != 0 && block.timestamp / window != p.last / window;
        uint256 total = (reset ? 0 : p.wad) + s.wad;
        require(total <= cap[s.ilk][leg], "SettlementConduit/cap-exceeded");
        p.wad = total;
        p.last = block.timestamp;

        s.status = Status.Done;

        address to = leg == Leg.PrimeToCore ? _primeToCore(s.path, target, s.wad) : _coreToPrime(target, s.wad);
        emit Exec(id, s.ilk, s.path, s.wad, to);
    }

    // --- Internals ---

    /// @dev Direction of a path. `Send` pays out of Core, everything else pays into it.
    function _leg(Path path) internal pure returns (Leg) {
        return path == Path.Send ? Leg.CoreToPrime : Leg.PrimeToCore;
    }

    /// @dev Whether a leg counts as settled for the purpose of a `prior` dependency.
    function _settled(Status status) internal pure returns (bool) {
        return status == Status.Done || status == Status.Closed;
    }

    /// @dev Pulls `wad` USDS from the buffer of `path` into this contract and joins it into the Vow. On `Draw`, the
    ///      amount is first drawn from the vault `target` into its buffer, increasing the Prime's debt; on `Pull`,
    ///      `target` is the buffer itself and the call reverts until the Prime has funded it.
    function _primeToCore(Path path, address target, uint256 wad) internal returns (address to) {
        address buffer = target;
        if (path == Path.Draw) {
            buffer = AllocatorVaultLike(target).buffer();
            AllocatorVaultLike(target).draw(wad);
        }
        // Pulling from the buffer relies on the allowance granted by its wards to this contract.
        // forge-lint: disable-next-line(arbitrary-send-erc20)
        require(usds.transferFrom(buffer, address(this), wad), "SettlementConduit/transfer-failed");
        usdsJoin.join(vow, wad);
        return vow;
    }

    /// @dev Books `wad` as Vow sin, then exits the resulting internal dai as USDS to the recipient `target`.
    function _coreToPrime(address target, uint256 wad) internal returns (address to) {
        vat.suck(vow, address(this), wad * RAY);
        usdsJoin.exit(target, wad);
        return target;
    }
}
