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

interface UsdsLike {
    function approve(address spender, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
}

interface AllocatorVaultLike {
    function ilk() external view returns (bytes32);
    function buffer() external view returns (address);
    function draw(uint256 wad) external;
}

/// @title SettlementConduit
/// @notice Executes approved settlement legs between Sky Core and its counterparties outside of ordinary executive
///         spells.
/// @dev A settlement is made of gross legs that are never netted against each other. Directions are relative to
///      Sky Core. Each leg runs through one of three execution paths, configured per ilk by governance and selected
///      by the approver who plots the leg:
///      - `Draw`, an inflow: draws USDS from the counterparty's AllocatorVault into the vault's buffer, pulls it
///        into this contract and joins it into the Vow. Core's surplus and the counterparty's debt both increase.
///      - `Pull`, an inflow: pulls USDS the counterparty has already placed in a pre-funded buffer and joins it
///        into the Vow. Core's surplus increases; no debt changes.
///      - `Send`, an outflow: sucks internal dai from the Vow into this contract and exits it as USDS to the
///        configured recipient, normally the counterparty's SubProxy. The Vow's `sin` increases.
///      Caps and replay protection are shared by the paths of one direction, so a counterparty with both `Draw` and
///      `Pull` configured has one inflow cap and one reference namespace.
///      Amounts are calculated, challenged and approved off-chain. Approvers plot each approved leg on-chain,
///      executors execute it once its delay has elapsed, and governance (wards) controls every path, limit and role.
///      Nothing executes while `stopped` is set or the Vat is not live.
///      Storage keeps only what later calls read: the status of every leg, the reference of every obligation that
///      must not be plotted again and the instructions of the legs that wait for execution. The instructions of a
///      leg are deleted once it is executed, dropped or closed; the events keep its history.
contract SettlementConduit {
    // --- Types ---

    /// @notice Direction of a settlement leg from Sky Core's perspective.
    enum Dir {
        In, // The counterparty pays Core: USDS joined into the Vow
        Out // Core pays the counterparty: a Vow suck exited to the recipient
    }

    /// @notice Execution path of a settlement leg. `Draw` and `Pull` are inflows, `Send` is an outflow.
    enum Path {
        Draw, // Draw from an AllocatorVault into its buffer, then pull from that buffer
        Pull, // Pull from a pre-funded buffer
        Send // Send to a recipient
    }

    /// @notice Lifecycle state of a settlement leg.
    enum Status {
        None, // Never plotted
        Plotted, // Plotted and waiting for execution
        Executed, // Executed by this contract
        Dropped, // Dropped before execution; its reference is free again
        Closed // Settled outside this contract, as recorded by governance with `close`; its reference stays consumed
    }

    /// @notice Amount executed per ilk and direction in the current cap period.
    /// @dev A period is one `tau`-long span aligned to multiples of `tau` since the Unix epoch. The counter restarts
    ///      when an execution falls in a different period than the previous one, under the `tau` in force at that
    ///      time, so filing a new `tau` never grants a fresh cap by itself. Two effects of a change are accepted, as
    ///      both stay within the caps that were in force: a longer `tau` counts only the running period's spend and
    ///      not that of earlier periods it now covers, and a new `tau` that is not a multiple of the previous one can
    ///      move the next restart earlier. Governance files a new `tau` at a boundary of the new length and together
    ///      with the cap that goes with it.
    struct Spent {
        uint256 wad; // Amount in USDS with 18 decimals executed in the current period
        uint256 last; // Timestamp of the last execution, which fixes the current period
    }

    /// @notice Instructions of a plotted settlement leg. They are deleted once the leg is executed, dropped or closed.
    struct Settlement {
        bytes32 ilk; // Route key
        Path path; // Execution path; it fixes the direction
        address target; // Address of the path at plotting time; execution requires it to be unchanged
        uint256 wad; // Amount in USDS with 18 decimals
        uint256 eta; // Earliest timestamp at which the leg can be executed
        uint256 prior; // Id of a leg that must be `Executed` or `Closed` before this one executes; 0 for none
        bytes32 ref; // Off-chain reference such as the settlement period; unique per `(ilk, dir)`
    }

    // --- Storage ---

    /// @notice Admin addresses, expected to be the PauseProxy and the Mom.
    mapping(address => uint256) public wards;
    /// @notice Approvers: addresses allowed to plot and drop settlement legs.
    mapping(address => uint256) public can;
    /// @notice Executors: addresses allowed to execute plotted settlement legs.
    mapping(address => uint256) public may;
    /// @notice Address of each execution path per ilk: the AllocatorVault of `Draw`, the buffer of `Pull` and the
    ///         recipient of `Send`. Zero disables the path.
    mapping(bytes32 => mapping(Path => address)) public routes;
    /// @notice Max amount per ilk and direction that can be executed within one cap period. Defaults to 0: nothing
    ///         executes. Periods are fixed, so up to twice this amount can execute across a period boundary.
    mapping(bytes32 => mapping(Dir => uint256)) public cap;
    /// @notice Amount per ilk and direction already executed in the current cap period, and when it was last
    ///         executed.
    mapping(bytes32 => mapping(Dir => Spent)) public spent;
    /// @notice Instructions of the plotted legs, keyed by id. Empty for every other id.
    mapping(uint256 => Settlement) public settlements;
    /// @notice Lifecycle state of every leg, keyed by id. Ids start at 1.
    mapping(uint256 => Status) public status;
    /// @notice Id of the plotted, executed or closed leg registered under `(ilk, dir, ref)`, 0 if none.
    mapping(bytes32 => mapping(Dir => mapping(bytes32 => uint256))) public lookup;
    /// @notice Last assigned settlement id.
    uint256 public ids;
    /// @notice Halts plotting and execution when non-zero. Dropping and closing stay available.
    uint256 public stopped;
    /// @notice Seconds that must elapse between the plotting and the execution of a leg.
    uint256 public delay;
    /// @notice Length in seconds of a cap period, aligned to multiples of it since the Unix epoch. 0 means caps
    ///         never reset. See `Spent` for the effect of a change on running periods.
    uint256 public tau;

    // --- Constants ---

    uint256 internal constant RAY = 10 ** 27;

    // --- Immutables ---

    /// @notice The Vat.
    VatLike public immutable vat;
    /// @notice The UsdsJoin adapter.
    UsdsJoinLike public immutable usdsJoin;
    /// @notice The USDS token.
    UsdsLike public immutable usds;
    /// @notice The Vow. It receives inflow joins and books the `sin` of outflows.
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
    event Hope(address indexed usr);
    /// @notice `usr` lost approver access.
    /// @param usr The address.
    event Nope(address indexed usr);
    /// @notice `usr` was granted executor access.
    /// @param usr The address.
    event Mate(address indexed usr);
    /// @notice `usr` lost executor access.
    /// @param usr The address.
    event Hate(address indexed usr);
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
    /// @notice A settlement leg was plotted. This event is the lasting record of its instructions, which leave
    ///         storage once the leg is executed, dropped or closed.
    /// @param id Id of the leg.
    /// @param ilk Route key.
    /// @param path Execution path.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param eta Earliest execution timestamp.
    /// @param prior Id of the leg that must settle first, 0 for none.
    /// @param ref Off-chain reference.
    event Plot(
        uint256 indexed id, bytes32 indexed ilk, Path indexed path, uint256 wad, uint256 eta, uint256 prior, bytes32 ref
    );
    /// @notice A plotted settlement leg was dropped.
    /// @param id Id of the leg.
    event Drop(uint256 indexed id);
    /// @notice A settlement obligation was recorded as settled outside this contract. `path` and `wad` describe
    ///         that settlement as the ward asserted it; the instructions of a plotted leg closed by it are in the
    ///         `Plot` event with the same `id` and can differ.
    /// @param id Id of the closed leg: the plotted leg that held the reference, or a new id that records the obligation.
    /// @param ilk Route key.
    /// @param path Execution path the obligation would have taken.
    /// @param wad Amount settled outside this contract, in USDS with 18 decimals.
    /// @param ref Off-chain reference.
    event Close(uint256 indexed id, bytes32 indexed ilk, Path indexed path, uint256 wad, bytes32 ref);
    /// @notice A settlement leg was executed.
    /// @param id Id of the leg.
    /// @param ilk Route key.
    /// @param path Execution path.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param to Where the value went: the Vow for inflows, the recipient for outflows.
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
        usds = UsdsLike(usdsJoin.usds());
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

    /// @notice Makes `usr` an approver, allowed to plot and drop settlement legs.
    /// @param usr The address.
    function hope(address usr) external auth {
        can[usr] = 1;
        emit Hope(usr);
    }

    /// @notice Removes `usr` from the approvers.
    /// @param usr The address.
    function nope(address usr) external auth {
        can[usr] = 0;
        emit Nope(usr);
    }

    /// @notice Makes `usr` an executor, allowed to execute plotted settlement legs.
    /// @param usr The address.
    function mate(address usr) external auth {
        may[usr] = 1;
        emit Mate(usr);
    }

    /// @notice Removes `usr` from the executors.
    /// @param usr The address.
    function hate(address usr) external auth {
        may[usr] = 0;
        emit Hate(usr);
    }

    /// @notice Sets a global parameter.
    /// @dev Filing `"tau"` does not reset any cap counter; see `Spent` for how running periods are affected.
    /// @param what `"stopped"` (non-zero halts plotting and execution), `"delay"` or `"tau"`.
    /// @param data The new value.
    function file(bytes32 what, uint256 data) external auth {
        if (what == "stopped") stopped = data;
        else if (what == "delay") delay = data;
        else if (what == "tau") tau = data;
        else revert("SettlementConduit/file-unrecognized-param");
        emit File(what, data);
    }

    /// @notice Sets the address of an execution path of `ilk`.
    /// @dev Changing a path invalidates the plotted legs on it until it is restored or they are dropped and plotted
    ///      again. The other paths of the ilk and their plotted legs are unaffected.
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
    /// @param what `"capIn"` or `"capOut"`: max amount of that direction executable within one cap period,
    ///             whichever path it runs through.
    /// @param data The new value in USDS with 18 decimals.
    function file(bytes32 ilk, bytes32 what, uint256 data) external auth {
        if (what == "capIn") cap[ilk][Dir.In] = data;
        else if (what == "capOut") cap[ilk][Dir.Out] = data;
        else revert("SettlementConduit/file-unrecognized-param");
        emit File(ilk, what, data);
    }

    // --- Plotting ---

    /// @notice Plots an approved settlement leg so that an executor can execute it once `delay` has elapsed.
    /// @dev The leg is bound to the current address of its path and executes against it verbatim. Approvers are
    ///      trusted to submit the amounts approved off-chain; caps bound the damage of a wrong submission.
    /// @param ilk Route key of the counterparty.
    /// @param path Execution path, which must be configured for `ilk`. It fixes the direction of the leg.
    /// @param wad Amount in USDS with 18 decimals.
    /// @param ref Off-chain reference such as the settlement period. Only one plotted, executed or closed leg can
    ///            exist per `(ilk, dir, ref)` across both inflow paths, so a correction of a settled leg needs a new
    ///            reference.
    /// @param prior Id of any leg that must be settled before this one, 0 for none. The approver sets the
    ///              dependency: inflows go first, so a `Send` leg names the `Draw` or `Pull` leg of the same
    ///              settlement when there is one.
    /// @return id Id of the new leg.
    function plot(bytes32 ilk, Path path, uint256 wad, bytes32 ref, uint256 prior) external returns (uint256 id) {
        require(can[msg.sender] == 1, "SettlementConduit/not-approver");
        require(stopped == 0, "SettlementConduit/stopped");
        require(wad > 0, "SettlementConduit/zero-wad");

        address target = routes[ilk][path];
        require(target != address(0), "SettlementConduit/route-not-set");
        Status priorStatus = status[prior];
        require(prior == 0 || priorStatus == Status.Plotted || _settled(priorStatus), "SettlementConduit/invalid-prior");
        Dir dir = _dir(path);
        require(lookup[ilk][dir][ref] == 0, "SettlementConduit/ref-already-used");

        id = ++ids;
        lookup[ilk][dir][ref] = id;
        status[id] = Status.Plotted;
        uint256 eta = block.timestamp + delay;
        settlements[id] = Settlement({ilk: ilk, path: path, target: target, wad: wad, eta: eta, prior: prior, ref: ref});
        emit Plot(id, ilk, path, wad, eta, prior, ref);
    }

    /// @notice Drops a plotted settlement leg, deletes its instructions and frees its reference.
    /// @dev Available to approvers and wards, also while stopped. Legs that depend on `id` can no longer execute
    ///      unless they are dropped and plotted again with a new `prior`.
    /// @param id Id of the leg.
    function drop(uint256 id) external {
        require(can[msg.sender] == 1 || wards[msg.sender] == 1, "SettlementConduit/not-authorized");
        require(status[id] == Status.Plotted, "SettlementConduit/not-plotted");
        Settlement storage s = settlements[id];
        status[id] = Status.Dropped;
        delete lookup[s.ilk][_dir(s.path)][s.ref];
        delete settlements[id];
        emit Drop(id);
    }

    /// @notice Records that an obligation was settled outside this contract, for example by an executive that paid
    ///         it directly, so that its reference stays consumed. No funds move.
    /// @dev Available to wards only, also while stopped. The obligation is named by its key and not by a leg id, so
    ///      a drop or a new plot under the same reference between the scheduling and the cast of the executive
    ///      cannot defeat it: the plotted leg that holds the reference is closed and its instructions are deleted,
    ///      and when no leg holds it a new id is closed under the reference. Legs that depend on the closed id
    ///      become executable. A reference held by an executed or closed leg reverts, because that obligation
    ///      already settled through this contract. The emitted `path` and `wad` are the caller's description of the
    ///      external settlement; the instructions of a plotted leg it closes stay in that leg's `Plot` event.
    /// @param ilk Route key of the counterparty.
    /// @param path Execution path the obligation would have taken; it fixes the direction.
    /// @param wad Amount settled outside this contract, in USDS with 18 decimals.
    /// @param ref Off-chain reference of the obligation.
    /// @return id Id of the closed leg.
    function close(bytes32 ilk, Path path, uint256 wad, bytes32 ref) external auth returns (uint256 id) {
        require(wad > 0, "SettlementConduit/zero-wad");
        Dir dir = _dir(path);
        id = lookup[ilk][dir][ref];
        if (id == 0) {
            // No leg holds the reference, because none was plotted or the plotted one was dropped: consume it under
            // a new id so that the obligation cannot be plotted again.
            id = ++ids;
            lookup[ilk][dir][ref] = id;
        } else {
            require(status[id] == Status.Plotted, "SettlementConduit/not-plotted");
            delete settlements[id];
        }
        status[id] = Status.Closed;
        emit Close(id, ilk, path, wad, ref);
    }

    // --- Execution ---

    /// @notice Executes a plotted settlement leg.
    /// @dev The whole leg completes atomically and its instructions are deleted, or the call reverts and the leg
    ///      stays plotted, for example when the counterparty's debt ceiling has no headroom for a `Draw` or a `Pull`
    ///      buffer is not funded yet.
    ///      Requirements:
    ///      - The caller is an executor, the contract is not stopped and the Vat is live.
    ///      - The leg is plotted, its `eta` has passed and its `prior` leg, if any, is executed or closed.
    ///      - The address of its path is unchanged since plotting.
    ///      - The amount fits in the remaining cap of `(ilk, dir)` for the current cap period.
    /// @param id Id of the leg.
    function exec(uint256 id) external {
        require(may[msg.sender] == 1, "SettlementConduit/not-executor");
        require(stopped == 0, "SettlementConduit/stopped");
        require(vat.live() == 1, "SettlementConduit/vat-not-live");
        require(status[id] == Status.Plotted, "SettlementConduit/not-plotted");

        Settlement memory s = settlements[id];
        require(block.timestamp >= s.eta, "SettlementConduit/premature");
        require(s.prior == 0 || _settled(status[s.prior]), "SettlementConduit/prior-not-settled");
        address target = routes[s.ilk][s.path];
        require(target == s.target, "SettlementConduit/route-changed");

        Dir dir = _dir(s.path);
        Spent storage p = spent[s.ilk][dir];
        // A new cap period starts when this execution falls in a different period than the previous one.
        bool reset = tau != 0 && block.timestamp / tau != p.last / tau;
        uint256 total = (reset ? 0 : p.wad) + s.wad;
        require(total <= cap[s.ilk][dir], "SettlementConduit/cap-exceeded");
        p.wad = total;
        p.last = block.timestamp;

        status[id] = Status.Executed;
        delete settlements[id];

        address to = dir == Dir.In ? _in(s.path, target, s.wad) : _out(target, s.wad);
        emit Exec(id, s.ilk, s.path, s.wad, to);
    }

    // --- Internals ---

    /// @dev Direction of a path. `Send` pays out of Core, everything else pays into it.
    function _dir(Path path) internal pure returns (Dir) {
        return path == Path.Send ? Dir.Out : Dir.In;
    }

    /// @dev Whether a leg counts as settled for the purpose of a `prior` dependency.
    function _settled(Status st) internal pure returns (bool) {
        return st == Status.Executed || st == Status.Closed;
    }

    /// @dev Inflow: pulls `wad` USDS from the buffer of `path` into this contract and joins it into the Vow. On
    ///      `Draw`, the amount is first drawn from the vault `target` into its buffer, increasing the counterparty's
    ///      debt; on `Pull`, `target` is the buffer itself and the call reverts until the counterparty has funded it.
    function _in(Path path, address target, uint256 wad) internal returns (address to) {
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

    /// @dev Outflow: books `wad` as Vow sin, then exits the resulting internal dai as USDS to the recipient `target`.
    function _out(address target, uint256 wad) internal returns (address to) {
        vat.suck(vow, address(this), wad * RAY);
        usdsJoin.exit(target, wad);
        return target;
    }
}
