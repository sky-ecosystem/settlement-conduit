// SPDX-FileCopyrightText: 2026 Dai Foundation <www.daifoundation.org>
// SPDX-License-Identifier: AGPL-3.0-or-later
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

// SettlementConduit.spec

using VatMock as vat;
using UsdsMock as usds;
using UsdsJoinMock as usdsJoin;
using AllocatorVaultMock as vault;

methods {
    // SettlementConduit
    function wards(address) external returns (uint256) envfree;
    function can(address) external returns (uint256) envfree;
    function may(address) external returns (uint256) envfree;
    function routes(bytes32, SettlementConduit.Path) external returns (address) envfree;
    function cap(bytes32, SettlementConduit.Dir) external returns (uint256) envfree;
    function spent(bytes32, SettlementConduit.Dir) external returns (uint256, uint256) envfree;
    function settlements(uint256) external returns (bytes32, SettlementConduit.Path, address, uint256, uint256, uint256, bytes32) envfree;
    function status(uint256) external returns (SettlementConduit.Status) envfree;
    function lookup(bytes32, SettlementConduit.Dir, bytes32) external returns (uint256) envfree;
    function ids() external returns (uint256) envfree;
    function stopped() external returns (uint256) envfree;
    function delay() external returns (uint256) envfree;
    function tau() external returns (uint256) envfree;
    function vow() external returns (address) envfree;
    // Mocks
    function vat.wards(address) external returns (uint256) envfree;
    function vat.can(address, address) external returns (uint256) envfree;
    function vat.dai(address) external returns (uint256) envfree;
    function vat.sin(address) external returns (uint256) envfree;
    function vat.debt() external returns (uint256) envfree;
    function vat.vice() external returns (uint256) envfree;
    function vat.live() external returns (uint256) envfree;
    function usds.wards(address) external returns (uint256) envfree;
    function usds.totalSupply() external returns (uint256) envfree;
    function usds.balanceOf(address) external returns (uint256) envfree;
    function usds.allowance(address, address) external returns (uint256) envfree;
    function vault.wards(address) external returns (uint256) envfree;
    function vault.ilk() external returns (bytes32) envfree;
    function vault.buffer() external returns (address) envfree;
    function vault.drawn() external returns (uint256) envfree;
    // Calls on a `Draw` path's vault address resolve to the vault mock
    function _.ilk() external => DISPATCHER(true);
    function _.buffer() external => DISPATCHER(true);
    function _.draw(uint256) external => DISPATCHER(true);
}

definition RAY() returns mathint = 10^27;

definition b32_stopped() returns bytes32 = to_bytes32(0x73746f7070656400000000000000000000000000000000000000000000000000);
definition b32_delay() returns bytes32 = to_bytes32(0x64656c6179000000000000000000000000000000000000000000000000000000);
definition b32_tau() returns bytes32 = to_bytes32(0x7461750000000000000000000000000000000000000000000000000000000000);
definition b32_draw() returns bytes32 = to_bytes32(0x6472617700000000000000000000000000000000000000000000000000000000);
definition b32_pull() returns bytes32 = to_bytes32(0x70756c6c00000000000000000000000000000000000000000000000000000000);
definition b32_send() returns bytes32 = to_bytes32(0x73656e6400000000000000000000000000000000000000000000000000000000);
definition b32_capIn() returns bytes32 = to_bytes32(0x636170496e000000000000000000000000000000000000000000000000000000);
definition b32_capOut() returns bytes32 = to_bytes32(0x6361704f75740000000000000000000000000000000000000000000000000000);

// Direction of a path: `Send` pays out of Core, the other paths pay into it
definition dirOf(SettlementConduit.Path p) returns SettlementConduit.Dir =
    p == SettlementConduit.Path.Send ? SettlementConduit.Dir.Out : SettlementConduit.Dir.In;

// A leg that counts as settled for a `prior` dependency
definition isSettled(SettlementConduit.Status s) returns bool =
    s == SettlementConduit.Status.Executed || s == SettlementConduit.Status.Closed;

// A leg that owns its `(ilk, dir, ref)` lookup slot
definition holdsRef(SettlementConduit.Status s) returns bool =
    s == SettlementConduit.Status.Plotted || isSettled(s);

// A leg with no instructions in storage
definition isEmpty(uint256 id) returns bool =
    currentContract.settlements[id].ilk == to_bytes32(0) &&
    currentContract.settlements[id].path == SettlementConduit.Path.Draw &&
    currentContract.settlements[id].target == 0 &&
    currentContract.settlements[id].wad == 0 &&
    currentContract.settlements[id].eta == 0 &&
    currentContract.settlements[id].prior == 0 &&
    currentContract.settlements[id].ref == to_bytes32(0);

// --- Invariants ---

// Id 0 is never assigned, so `prior == 0` always means "no dependency"
invariant zeroIdUnused()
    status(0) == SettlementConduit.Status.None;

// Ids above `ids` have never been assigned
invariant idsBounded(uint256 id)
    id > ids() => status(id) == SettlementConduit.Status.None;

// Only a plotted leg keeps instructions in storage; executed, dropped and closed legs are read from the events
invariant onlyPlottedKeepsLeg(uint256 id)
    status(id) != SettlementConduit.Status.Plotted => isEmpty(id)
    {
        preserved {
            requireInvariant idsBounded(id);
        }
    }

// Every plotted leg carries a non-zero amount
invariant legHasAmount(uint256 id)
    status(id) == SettlementConduit.Status.Plotted => currentContract.settlements[id].wad > 0;

// Every plotted leg was bound to a configured path
invariant legHasTarget(uint256 id)
    status(id) == SettlementConduit.Status.Plotted => currentContract.settlements[id].target != 0;

// A plotted leg owns the lookup slot of its `(ilk, dir, ref)`, so the same obligation cannot be plotted twice,
// whichever path of the direction it took
invariant lookupPointsToLeg(uint256 id)
    status(id) == SettlementConduit.Status.Plotted =>
        lookup(
            currentContract.settlements[id].ilk,
            dirOf(currentContract.settlements[id].path),
            currentContract.settlements[id].ref
        ) == id
    {
        preserved {
            requireInvariant zeroIdUnused();
        }
        preserved drop(uint256 other) with (env e) {
            requireInvariant lookupPointsToLeg(other);
        }
    }

// A non-zero lookup slot points at a plotted, executed or closed leg, and the instructions of a plotted one carry
// exactly that `(ilk, dir, ref)`
invariant lookupIsBacked(bytes32 ilk, SettlementConduit.Dir dir, bytes32 ref)
    lookup(ilk, dir, ref) != 0 => (
        holdsRef(status(lookup(ilk, dir, ref))) &&
        (status(lookup(ilk, dir, ref)) == SettlementConduit.Status.Plotted => (
            currentContract.settlements[lookup(ilk, dir, ref)].ilk == ilk &&
            dirOf(currentContract.settlements[lookup(ilk, dir, ref)].path) == dir &&
            currentContract.settlements[lookup(ilk, dir, ref)].ref == ref
        ))
    )
    {
        preserved plot(bytes32 ilk_, SettlementConduit.Path path_, uint256 wad_, bytes32 ref_, uint256 prior_) with (env e) {
            requireInvariant idsBounded(lookup(ilk, dir, ref));
        }
        preserved close(bytes32 ilk_, SettlementConduit.Path path_, uint256 wad_, bytes32 ref_) with (env e) {
            requireInvariant idsBounded(lookup(ilk, dir, ref));
        }
    }

// --- Entry points and storage ---

rule entrypoints(method f) {
    assert f.selector == sig:rely(address).selector ||
        f.selector == sig:deny(address).selector ||
        f.selector == sig:hope(address).selector ||
        f.selector == sig:nope(address).selector ||
        f.selector == sig:mate(address).selector ||
        f.selector == sig:hate(address).selector ||
        f.selector == sig:file(bytes32,uint256).selector ||
        f.selector == sig:file(bytes32,bytes32,address).selector ||
        f.selector == sig:file(bytes32,bytes32,uint256).selector ||
        f.selector == sig:plot(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector ||
        f.selector == sig:drop(uint256).selector ||
        f.selector == sig:close(bytes32,SettlementConduit.Path,uint256,bytes32).selector ||
        f.selector == sig:exec(uint256).selector ||
        f.selector == sig:wards(address).selector ||
        f.selector == sig:can(address).selector ||
        f.selector == sig:may(address).selector ||
        f.selector == sig:routes(bytes32,SettlementConduit.Path).selector ||
        f.selector == sig:cap(bytes32,SettlementConduit.Dir).selector ||
        f.selector == sig:spent(bytes32,SettlementConduit.Dir).selector ||
        f.selector == sig:settlements(uint256).selector ||
        f.selector == sig:status(uint256).selector ||
        f.selector == sig:lookup(bytes32,SettlementConduit.Dir,bytes32).selector ||
        f.selector == sig:ids().selector ||
        f.selector == sig:stopped().selector ||
        f.selector == sig:delay().selector ||
        f.selector == sig:tau().selector ||
        f.selector == sig:vat().selector ||
        f.selector == sig:usdsJoin().selector ||
        f.selector == sig:usds().selector ||
        f.selector == sig:vow().selector,
        "Invalid entrypoint";
}

// Verify that each storage variable is only modified in the expected functions
rule storage_affected(method f) {
    env e;

    address anyAddr;
    bytes32 anyIlk;
    SettlementConduit.Path anyPath;
    SettlementConduit.Dir anyDir;
    uint256 anyId;
    bytes32 anyRef;

    mathint wardsBefore = wards(anyAddr);
    mathint canBefore = can(anyAddr);
    mathint mayBefore = may(anyAddr);
    address routeBefore = routes(anyIlk, anyPath);
    mathint capBefore = cap(anyIlk, anyDir);
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(anyIlk, anyDir);
    bytes32 ilkBefore; SettlementConduit.Path pathBefore; address targetBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore;
    ilkBefore, pathBefore, targetBefore, wadBefore, etaBefore, priorBefore, refBefore = settlements(anyId);
    SettlementConduit.Status statusBefore = status(anyId);
    mathint lookupBefore = lookup(anyIlk, anyDir, anyRef);
    mathint idsBefore = ids();
    mathint stoppedBefore = stopped();
    mathint delayBefore = delay();
    mathint tauBefore = tau();

    calldataarg args;
    f(e, args);

    mathint wardsAfter = wards(anyAddr);
    mathint canAfter = can(anyAddr);
    mathint mayAfter = may(anyAddr);
    address routeAfter = routes(anyIlk, anyPath);
    mathint capAfter = cap(anyIlk, anyDir);
    uint256 spentWadAfter; uint256 spentLastAfter;
    spentWadAfter, spentLastAfter = spent(anyIlk, anyDir);
    bytes32 ilkAfter; SettlementConduit.Path pathAfter; address targetAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter;
    ilkAfter, pathAfter, targetAfter, wadAfter, etaAfter, priorAfter, refAfter = settlements(anyId);
    SettlementConduit.Status statusAfter = status(anyId);
    mathint lookupAfter = lookup(anyIlk, anyDir, anyRef);
    mathint idsAfter = ids();
    mathint stoppedAfter = stopped();
    mathint delayAfter = delay();
    mathint tauAfter = tau();

    assert wardsAfter != wardsBefore =>
        f.selector == sig:rely(address).selector || f.selector == sig:deny(address).selector,
        "wards[x] changed in an unexpected function";
    assert canAfter != canBefore =>
        f.selector == sig:hope(address).selector || f.selector == sig:nope(address).selector,
        "can[x] changed in an unexpected function";
    assert mayAfter != mayBefore =>
        f.selector == sig:mate(address).selector || f.selector == sig:hate(address).selector,
        "may[x] changed in an unexpected function";
    assert routeAfter != routeBefore =>
        f.selector == sig:file(bytes32,bytes32,address).selector,
        "routes[x][y] changed in an unexpected function";
    assert capAfter != capBefore =>
        f.selector == sig:file(bytes32,bytes32,uint256).selector,
        "cap[x][y] changed in an unexpected function";
    assert spentWadAfter != spentWadBefore || spentLastAfter != spentLastBefore =>
        f.selector == sig:exec(uint256).selector,
        "spent[x][y] changed in an unexpected function";
    assert statusAfter != statusBefore =>
        f.selector == sig:plot(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector ||
        f.selector == sig:drop(uint256).selector ||
        f.selector == sig:close(bytes32,SettlementConduit.Path,uint256,bytes32).selector ||
        f.selector == sig:exec(uint256).selector,
        "status[x] changed in an unexpected function";
    assert ilkAfter != ilkBefore || pathAfter != pathBefore || targetAfter != targetBefore || wadAfter != wadBefore ||
        etaAfter != etaBefore || priorAfter != priorBefore || refAfter != refBefore =>
        f.selector == sig:plot(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector ||
        f.selector == sig:drop(uint256).selector ||
        f.selector == sig:close(bytes32,SettlementConduit.Path,uint256,bytes32).selector ||
        f.selector == sig:exec(uint256).selector,
        "settlements[x] changed in an unexpected function";
    assert lookupAfter != lookupBefore =>
        f.selector == sig:plot(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector ||
        f.selector == sig:drop(uint256).selector ||
        f.selector == sig:close(bytes32,SettlementConduit.Path,uint256,bytes32).selector,
        "lookup[x][y][z] changed in an unexpected function";
    assert idsAfter != idsBefore =>
        f.selector == sig:plot(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector ||
        f.selector == sig:close(bytes32,SettlementConduit.Path,uint256,bytes32).selector,
        "ids changed in an unexpected function";
    assert stoppedAfter != stoppedBefore || delayAfter != delayBefore || tauAfter != tauBefore =>
        f.selector == sig:file(bytes32,uint256).selector,
        "stopped, delay or tau changed in an unexpected function";
}

// --- Administration ---

rule rely(address usr) {
    env e;

    address other;
    require other != usr;

    mathint wardsOtherBefore = wards(other);

    rely(e, usr);

    assert wards(usr) == 1, "rely did not set wards[usr]";
    assert wards(other) == wardsOtherBefore, "rely unexpectedly changed other wards[x]";
}

rule rely_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    rely@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "rely revert rules failed";
}

rule deny(address usr) {
    env e;

    address other;
    require other != usr;

    mathint wardsOtherBefore = wards(other);

    deny(e, usr);

    assert wards(usr) == 0, "deny did not set wards[usr]";
    assert wards(other) == wardsOtherBefore, "deny unexpectedly changed other wards[x]";
}

rule deny_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    deny@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "deny revert rules failed";
}

rule hope(address usr) {
    env e;

    address other;
    require other != usr;

    mathint canOtherBefore = can(other);

    hope(e, usr);

    assert can(usr) == 1, "hope did not set can[usr]";
    assert can(other) == canOtherBefore, "hope unexpectedly changed other can[x]";
}

rule hope_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    hope@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "hope revert rules failed";
}

rule nope(address usr) {
    env e;

    address other;
    require other != usr;

    mathint canOtherBefore = can(other);

    nope(e, usr);

    assert can(usr) == 0, "nope did not set can[usr]";
    assert can(other) == canOtherBefore, "nope unexpectedly changed other can[x]";
}

rule nope_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    nope@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "nope revert rules failed";
}

rule mate(address usr) {
    env e;

    address other;
    require other != usr;

    mathint mayOtherBefore = may(other);

    mate(e, usr);

    assert may(usr) == 1, "mate did not set may[usr]";
    assert may(other) == mayOtherBefore, "mate unexpectedly changed other may[x]";
}

rule mate_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    mate@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "mate revert rules failed";
}

rule hate(address usr) {
    env e;

    address other;
    require other != usr;

    mathint mayOtherBefore = may(other);

    hate(e, usr);

    assert may(usr) == 0, "hate did not set may[usr]";
    assert may(other) == mayOtherBefore, "hate unexpectedly changed other may[x]";
}

rule hate_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    hate@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "hate revert rules failed";
}

rule file_uint(bytes32 what, uint256 data) {
    env e;

    mathint stoppedBefore = stopped();
    mathint delayBefore = delay();
    mathint tauBefore = tau();

    file(e, what, data);

    assert what == b32_stopped() => stopped() == data && delay() == delayBefore && tau() == tauBefore,
        "file did not set stopped alone";
    assert what == b32_delay() => delay() == data && stopped() == stoppedBefore && tau() == tauBefore,
        "file did not set delay alone";
    assert what == b32_tau() => tau() == data && stopped() == stoppedBefore && delay() == delayBefore,
        "file did not set tau alone";
}

rule file_uint_revert(bytes32 what, uint256 data) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    file@withrevert(e, what, data);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;
    bool revert3 = what != b32_stopped() && what != b32_delay() && what != b32_tau();

    assert lastReverted <=> revert1 || revert2 || revert3, "file revert rules failed";
}

rule file_ilk_address(bytes32 ilk, bytes32 what, address data) {
    env e;

    bytes32 otherIlk;
    SettlementConduit.Path otherPath;
    require otherIlk != ilk;

    address drawBefore = routes(ilk, SettlementConduit.Path.Draw);
    address pullBefore = routes(ilk, SettlementConduit.Path.Pull);
    address sendBefore = routes(ilk, SettlementConduit.Path.Send);
    address otherBefore = routes(otherIlk, otherPath);

    file(e, ilk, what, data);

    address drawAfter = routes(ilk, SettlementConduit.Path.Draw);
    address pullAfter = routes(ilk, SettlementConduit.Path.Pull);
    address sendAfter = routes(ilk, SettlementConduit.Path.Send);

    assert what == b32_draw() => drawAfter == data && pullAfter == pullBefore && sendAfter == sendBefore,
        "file did not set the draw path alone";
    assert what == b32_pull() => pullAfter == data && drawAfter == drawBefore && sendAfter == sendBefore,
        "file did not set the pull path alone";
    assert what == b32_send() => sendAfter == data && drawAfter == drawBefore && pullAfter == pullBefore,
        "file did not set the send path alone";
    assert routes(otherIlk, otherPath) == otherBefore, "file unexpectedly changed another ilk's path";
}

rule file_ilk_address_revert(bytes32 ilk, bytes32 what, address data) {
    env e;

    mathint wardsSender = wards(e.msg.sender);
    bytes32 vaultIlk = vault.ilk();

    file@withrevert(e, ilk, what, data);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;
    bool revert3 = what == b32_draw() && data != 0 && vaultIlk != ilk;
    bool revert4 = what != b32_draw() && what != b32_pull() && what != b32_send();

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4, "file revert rules failed";
}

rule file_ilk_uint(bytes32 ilk, bytes32 what, uint256 data) {
    env e;

    bytes32 otherIlk;
    require otherIlk != ilk;

    mathint capInBefore = cap(ilk, SettlementConduit.Dir.In);
    mathint capOutBefore = cap(ilk, SettlementConduit.Dir.Out);
    mathint otherCapInBefore = cap(otherIlk, SettlementConduit.Dir.In);
    mathint otherCapOutBefore = cap(otherIlk, SettlementConduit.Dir.Out);

    file(e, ilk, what, data);

    assert what == b32_capIn() =>
        cap(ilk, SettlementConduit.Dir.In) == data &&
        cap(ilk, SettlementConduit.Dir.Out) == capOutBefore,
        "file did not set capIn alone";
    assert what == b32_capOut() =>
        cap(ilk, SettlementConduit.Dir.Out) == data &&
        cap(ilk, SettlementConduit.Dir.In) == capInBefore,
        "file did not set capOut alone";
    assert cap(otherIlk, SettlementConduit.Dir.In) == otherCapInBefore &&
        cap(otherIlk, SettlementConduit.Dir.Out) == otherCapOutBefore,
        "file unexpectedly changed another cap";
}

rule file_ilk_uint_revert(bytes32 ilk, bytes32 what, uint256 data) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    file@withrevert(e, ilk, what, data);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;
    bool revert3 = what != b32_capIn() && what != b32_capOut();

    assert lastReverted <=> revert1 || revert2 || revert3, "file revert rules failed";
}

// --- Plotting ---

rule plot(bytes32 ilk, SettlementConduit.Path path, uint256 wad, bytes32 ref, uint256 prior) {
    env e;

    mathint idsBefore = ids();
    mathint delayBefore = delay();
    address targetBefore = routes(ilk, path);
    SettlementConduit.Dir dir = dirOf(path);

    uint256 otherId;
    require otherId != idsBefore + 1;
    bytes32 otherIlk; SettlementConduit.Dir otherDir; bytes32 otherRef;
    require otherIlk != ilk || otherDir != dir || otherRef != ref;
    mathint lookupOtherBefore = lookup(otherIlk, otherDir, otherRef);
    bytes32 otherIlkBefore; SettlementConduit.Path otherPathBefore; address otherTargetBefore;
    uint256 otherWadBefore; uint256 otherEtaBefore; uint256 otherPriorBefore; bytes32 otherRefBefore;
    otherIlkBefore, otherPathBefore, otherTargetBefore, otherWadBefore, otherEtaBefore, otherPriorBefore, otherRefBefore = settlements(otherId);
    SettlementConduit.Status otherStatusBefore = status(otherId);

    uint256 id = plot(e, ilk, path, wad, ref, prior);

    bytes32 ilkAfter; SettlementConduit.Path pathAfter; address targetAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter;
    ilkAfter, pathAfter, targetAfter, wadAfter, etaAfter, priorAfter, refAfter = settlements(id);
    bytes32 otherIlkAfter; SettlementConduit.Path otherPathAfter; address otherTargetAfter;
    uint256 otherWadAfter; uint256 otherEtaAfter; uint256 otherPriorAfter; bytes32 otherRefAfter;
    otherIlkAfter, otherPathAfter, otherTargetAfter, otherWadAfter, otherEtaAfter, otherPriorAfter, otherRefAfter = settlements(otherId);

    assert id == idsBefore + 1, "plot did not return the next id";
    assert ids() == idsBefore + 1, "plot did not increment ids";
    assert lookup(ilk, dir, ref) == id, "plot did not register the reference";
    assert lookup(otherIlk, otherDir, otherRef) == lookupOtherBefore, "plot unexpectedly changed another reference";
    assert status(id) == SettlementConduit.Status.Plotted, "plot did not set the leg plotted";
    assert ilkAfter == ilk, "plot did not store ilk";
    assert pathAfter == path, "plot did not store path";
    assert targetAfter == targetBefore, "plot did not bind the path's current address";
    assert wadAfter == wad, "plot did not store wad";
    assert etaAfter == e.block.timestamp + delayBefore, "plot did not set eta to now plus delay";
    assert priorAfter == prior, "plot did not store prior";
    assert refAfter == ref, "plot did not store ref";
    assert status(otherId) == otherStatusBefore &&
        otherIlkAfter == otherIlkBefore && otherPathAfter == otherPathBefore && otherTargetAfter == otherTargetBefore &&
        otherWadAfter == otherWadBefore && otherEtaAfter == otherEtaBefore && otherPriorAfter == otherPriorBefore &&
        otherRefAfter == otherRefBefore,
        "plot unexpectedly changed another leg";
}

rule plot_revert(bytes32 ilk, SettlementConduit.Path path, uint256 wad, bytes32 ref, uint256 prior) {
    env e;

    mathint canSender = can(e.msg.sender);
    mathint stoppedBefore = stopped();
    address targetBefore = routes(ilk, path);
    SettlementConduit.Status priorStatus = status(prior);
    mathint lookupBefore = lookup(ilk, dirOf(path), ref);
    mathint idsBefore = ids();
    mathint delayBefore = delay();

    plot@withrevert(e, ilk, path, wad, ref, prior);

    bool revert1 = e.msg.value > 0;
    bool revert2 = canSender != 1;
    bool revert3 = stoppedBefore != 0;
    bool revert4 = wad == 0;
    bool revert5 = targetBefore == 0;
    bool revert6 = prior != 0 && !holdsRef(priorStatus);
    bool revert7 = lookupBefore != 0;
    bool revert8 = idsBefore == max_uint256;
    bool revert9 = e.block.timestamp + delayBefore > max_uint256;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9, "plot revert rules failed";
}

// --- Dropping ---

rule drop(uint256 id) {
    env e;

    bytes32 ilkBefore; SettlementConduit.Path pathBefore; address targetBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore;
    ilkBefore, pathBefore, targetBefore, wadBefore, etaBefore, priorBefore, refBefore = settlements(id);
    SettlementConduit.Dir dir = dirOf(pathBefore);

    uint256 otherId;
    require otherId != id;
    bytes32 otherIlk; SettlementConduit.Dir otherDir; bytes32 otherRef;
    require otherIlk != ilkBefore || otherDir != dir || otherRef != refBefore;
    bytes32 otherIlkBefore; SettlementConduit.Path otherPathBefore; address otherTargetBefore;
    uint256 otherWadBefore; uint256 otherEtaBefore; uint256 otherPriorBefore; bytes32 otherRefBefore;
    otherIlkBefore, otherPathBefore, otherTargetBefore, otherWadBefore, otherEtaBefore, otherPriorBefore, otherRefBefore = settlements(otherId);
    SettlementConduit.Status otherStatusBefore = status(otherId);
    mathint lookupOtherBefore = lookup(otherIlk, otherDir, otherRef);
    mathint idsBefore = ids();

    drop(e, id);

    bytes32 otherIlkAfter; SettlementConduit.Path otherPathAfter; address otherTargetAfter;
    uint256 otherWadAfter; uint256 otherEtaAfter; uint256 otherPriorAfter; bytes32 otherRefAfter;
    otherIlkAfter, otherPathAfter, otherTargetAfter, otherWadAfter, otherEtaAfter, otherPriorAfter, otherRefAfter = settlements(otherId);

    assert status(id) == SettlementConduit.Status.Dropped, "drop did not set the leg dropped";
    assert isEmpty(id), "drop did not delete the leg's instructions";
    assert lookup(ilkBefore, dir, refBefore) == 0, "drop did not free the reference";
    assert lookup(otherIlk, otherDir, otherRef) == lookupOtherBefore, "drop unexpectedly changed another reference";
    assert status(otherId) == otherStatusBefore &&
        otherIlkAfter == otherIlkBefore && otherPathAfter == otherPathBefore && otherTargetAfter == otherTargetBefore &&
        otherWadAfter == otherWadBefore && otherEtaAfter == otherEtaBefore && otherPriorAfter == otherPriorBefore &&
        otherRefAfter == otherRefBefore,
        "drop unexpectedly changed another leg";
    assert ids() == idsBefore, "drop unexpectedly changed ids";
}

rule drop_revert(uint256 id) {
    env e;

    mathint canSender = can(e.msg.sender);
    mathint wardsSender = wards(e.msg.sender);
    // Read through the getters, which rules out storage holding an out-of-range enum that the contract's own read
    // would panic on
    SettlementConduit.Status statusBefore = status(id);
    bytes32 ilk; SettlementConduit.Path path; address target;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref;
    ilk, path, target, wad, eta, prior, ref = settlements(id);

    drop@withrevert(e, id);

    bool revert1 = e.msg.value > 0;
    bool revert2 = canSender != 1 && wardsSender != 1;
    bool revert3 = statusBefore != SettlementConduit.Status.Plotted;

    assert lastReverted <=> revert1 || revert2 || revert3, "drop revert rules failed";
}

// --- Closure ---

rule close(bytes32 ilk, SettlementConduit.Path path, uint256 wad, bytes32 ref) {
    env e;

    SettlementConduit.Dir dir = dirOf(path);
    mathint idsBefore = ids();
    uint256 holderBefore = lookup(ilk, dir, ref);

    uint256 otherId;
    require otherId != holderBefore && otherId != idsBefore + 1;
    bytes32 otherIlk; SettlementConduit.Dir otherDir; bytes32 otherRef;
    require otherIlk != ilk || otherDir != dir || otherRef != ref;
    bytes32 otherIlkBefore; SettlementConduit.Path otherPathBefore; address otherTargetBefore;
    uint256 otherWadBefore; uint256 otherEtaBefore; uint256 otherPriorBefore; bytes32 otherRefBefore;
    otherIlkBefore, otherPathBefore, otherTargetBefore, otherWadBefore, otherEtaBefore, otherPriorBefore, otherRefBefore = settlements(otherId);
    SettlementConduit.Status otherStatusBefore = status(otherId);
    mathint lookupOtherBefore = lookup(otherIlk, otherDir, otherRef);
    bytes32 anyIlk; SettlementConduit.Dir anyDir;
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(anyIlk, anyDir);
    // An arbitrary id: when it turns out to be the one `close` assigns, the invariants say what it held before, so
    // the instructions under the closed id can be checked whichever branch ran
    uint256 probeId;
    requireInvariant idsBounded(probeId);
    requireInvariant onlyPlottedKeepsLeg(probeId);
    mathint daiVowBefore = vat.dai(vow());
    mathint sinVowBefore = vat.sin(vow());
    mathint supplyBefore = usds.totalSupply();
    mathint drawnBefore = vault.drawn();

    uint256 id = close(e, ilk, path, wad, ref);

    bytes32 otherIlkAfter; SettlementConduit.Path otherPathAfter; address otherTargetAfter;
    uint256 otherWadAfter; uint256 otherEtaAfter; uint256 otherPriorAfter; bytes32 otherRefAfter;
    otherIlkAfter, otherPathAfter, otherTargetAfter, otherWadAfter, otherEtaAfter, otherPriorAfter, otherRefAfter = settlements(otherId);
    uint256 spentWadAfter; uint256 spentLastAfter;
    spentWadAfter, spentLastAfter = spent(anyIlk, anyDir);

    assert status(id) == SettlementConduit.Status.Closed, "close did not set the leg closed";
    assert lookup(ilk, dir, ref) == id, "close left the reference free";
    assert holderBefore != 0 => id == holderBefore && ids() == idsBefore,
        "close did not close the leg that held the reference";
    assert holderBefore == 0 => id == idsBefore + 1 && ids() == idsBefore + 1,
        "close did not consume the reference under a new id";
    assert probeId == id => isEmpty(id), "close left instructions under the closed id";
    assert lookup(otherIlk, otherDir, otherRef) == lookupOtherBefore, "close changed another reference";
    assert status(otherId) == otherStatusBefore &&
        otherIlkAfter == otherIlkBefore && otherPathAfter == otherPathBefore && otherTargetAfter == otherTargetBefore &&
        otherWadAfter == otherWadBefore && otherEtaAfter == otherEtaBefore && otherPriorAfter == otherPriorBefore &&
        otherRefAfter == otherRefBefore,
        "close unexpectedly changed another leg";
    assert spentWadAfter == spentWadBefore && spentLastAfter == spentLastBefore, "close unexpectedly changed spent";
    assert vat.dai(vow()) == daiVowBefore && vat.sin(vow()) == sinVowBefore && usds.totalSupply() == supplyBefore &&
        vault.drawn() == drawnBefore, "close moved funds";
}

rule close_revert(bytes32 ilk, SettlementConduit.Path path, uint256 wad, bytes32 ref) {
    env e;

    mathint wardsSender = wards(e.msg.sender);
    uint256 holder = lookup(ilk, dirOf(path), ref);
    // Read through the getter, which rules out storage holding an out-of-range enum that the contract's own read
    // would panic on
    SettlementConduit.Status holderStatus = status(holder);
    mathint idsBefore = ids();

    close@withrevert(e, ilk, path, wad, ref);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;
    bool revert3 = wad == 0;
    bool revert4 = holder != 0 && holderStatus != SettlementConduit.Status.Plotted;
    bool revert5 = holder == 0 && idsBefore == max_uint256;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5, "close revert rules failed";
}

// --- Execution ---

// Bookkeeping common to every path
rule exec(uint256 id) {
    env e;

    bytes32 ilkBefore; SettlementConduit.Path pathBefore; address targetBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore;
    ilkBefore, pathBefore, targetBefore, wadBefore, etaBefore, priorBefore, refBefore = settlements(id);
    // The vault mock is the only vault in the scene
    require pathBefore != SettlementConduit.Path.Draw || targetBefore == vault;
    SettlementConduit.Dir dir = dirOf(pathBefore);

    mathint tauBefore = tau();
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(ilkBefore, dir);
    bool newPeriod = tauBefore != 0 && e.block.timestamp / tauBefore != spentLastBefore / tauBefore;

    bytes32 otherIlk; SettlementConduit.Dir otherDir;
    require otherIlk != ilkBefore || otherDir != dir;
    uint256 spentWadOtherBefore; uint256 spentLastOtherBefore;
    spentWadOtherBefore, spentLastOtherBefore = spent(otherIlk, otherDir);
    uint256 otherId;
    require otherId != id;
    bytes32 otherIlkBefore; SettlementConduit.Path otherPathBefore; address otherTargetBefore;
    uint256 otherWadBefore; uint256 otherEtaBefore; uint256 otherPriorBefore; bytes32 otherRefBefore;
    otherIlkBefore, otherPathBefore, otherTargetBefore, otherWadBefore, otherEtaBefore, otherPriorBefore, otherRefBefore = settlements(otherId);
    SettlementConduit.Status otherStatusBefore = status(otherId);
    mathint lookupBefore = lookup(ilkBefore, dir, refBefore);
    mathint idsBefore = ids();

    exec(e, id);

    bytes32 otherIlkAfter; SettlementConduit.Path otherPathAfter; address otherTargetAfter;
    uint256 otherWadAfter; uint256 otherEtaAfter; uint256 otherPriorAfter; bytes32 otherRefAfter;
    otherIlkAfter, otherPathAfter, otherTargetAfter, otherWadAfter, otherEtaAfter, otherPriorAfter, otherRefAfter = settlements(otherId);

    assert status(id) == SettlementConduit.Status.Executed, "exec did not set the leg executed";
    assert isEmpty(id), "exec did not delete the leg's instructions";
    uint256 spentWadAfter; uint256 spentLastAfter;
    spentWadAfter, spentLastAfter = spent(ilkBefore, dir);
    assert spentWadAfter == (newPeriod ? 0 : spentWadBefore) + wadBefore,
        "exec did not add the amount to the period's spent";
    assert spentLastAfter == e.block.timestamp, "exec did not record its timestamp";
    uint256 spentWadOtherAfter; uint256 spentLastOtherAfter;
    spentWadOtherAfter, spentLastOtherAfter = spent(otherIlk, otherDir);
    assert spentWadOtherAfter == spentWadOtherBefore && spentLastOtherAfter == spentLastOtherBefore,
        "exec unexpectedly changed another spent";
    assert status(otherId) == otherStatusBefore &&
        otherIlkAfter == otherIlkBefore && otherPathAfter == otherPathBefore && otherTargetAfter == otherTargetBefore &&
        otherWadAfter == otherWadBefore && otherEtaAfter == otherEtaBefore && otherPriorAfter == otherPriorBefore &&
        otherRefAfter == otherRefBefore,
        "exec unexpectedly changed another leg";
    assert lookup(ilkBefore, dir, refBefore) == lookupBefore, "exec unexpectedly changed the reference";
    assert ids() == idsBefore, "exec unexpectedly changed ids";
}

// Draw: the amount is drawn from the vault and joined into the Vow; Core's surplus rises, no USDS stays anywhere.
// The vault's own accounting is the AllocatorVault's and is covered by the fork tests, not by the mock.
rule exec_draw(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; address target;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref;
    ilk, path, target, wad, eta, prior, ref = settlements(id);
    require path == SettlementConduit.Path.Draw;
    require target == vault;
    address bufferAddr = vault.buffer();
    address vowAddr = vow();
    require vowAddr != usdsJoin && vowAddr != currentContract && vowAddr != vault;
    require bufferAddr != currentContract;

    mathint rad = wad * RAY();
    mathint daiVowBefore = vat.dai(vowAddr);
    mathint sinVowBefore = vat.sin(vowAddr);
    mathint daiJoinBefore = vat.dai(usdsJoin);
    mathint daiConduitBefore = vat.dai(currentContract);
    mathint drawnBefore = vault.drawn();
    mathint supplyBefore = usds.totalSupply();
    mathint balBufferBefore = usds.balanceOf(bufferAddr);
    mathint balConduitBefore = usds.balanceOf(currentContract);

    exec(e, id);

    assert vat.dai(vowAddr) == daiVowBefore + rad, "exec did not credit Core's surplus";
    assert vat.sin(vowAddr) == sinVowBefore, "exec unexpectedly changed the Vow's sin";
    assert vat.dai(usdsJoin) == daiJoinBefore, "exec left internal dai at the join";
    assert vat.dai(currentContract) == daiConduitBefore, "exec left internal dai at the conduit";
    assert vault.drawn() == drawnBefore + wad, "exec did not draw the amount";
    assert usds.totalSupply() == supplyBefore, "exec did not burn what it minted";
    assert usds.balanceOf(bufferAddr) == balBufferBefore, "exec left USDS in the buffer";
    assert usds.balanceOf(currentContract) == balConduitBefore, "exec left USDS in the conduit";
}

// Pull: the counterparty's own USDS is pulled from the pre-funded buffer and burned into Core's surplus, no debt changes
rule exec_pull(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; address target;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref;
    ilk, path, target, wad, eta, prior, ref = settlements(id);
    require path == SettlementConduit.Path.Pull;
    address bufferAddr = target;
    address vowAddr = vow();
    require vowAddr != usdsJoin && vowAddr != currentContract;
    require bufferAddr != currentContract;

    mathint rad = wad * RAY();
    mathint daiVowBefore = vat.dai(vowAddr);
    mathint sinVowBefore = vat.sin(vowAddr);
    mathint daiJoinBefore = vat.dai(usdsJoin);
    mathint daiConduitBefore = vat.dai(currentContract);
    mathint viceBefore = vat.vice();
    mathint debtBefore = vat.debt();
    mathint drawnBefore = vault.drawn();
    mathint supplyBefore = usds.totalSupply();
    mathint balBufferBefore = usds.balanceOf(bufferAddr);
    mathint balConduitBefore = usds.balanceOf(currentContract);

    exec(e, id);

    assert vat.dai(vowAddr) == daiVowBefore + rad, "exec did not credit Core's surplus";
    assert vat.sin(vowAddr) == sinVowBefore, "exec unexpectedly changed the Vow's sin";
    assert vat.dai(usdsJoin) == daiJoinBefore - rad, "exec did not take the backing dai from the join";
    assert vat.dai(currentContract) == daiConduitBefore, "exec left internal dai at the conduit";
    assert vat.vice() == viceBefore && vat.debt() == debtBefore, "exec unexpectedly changed system debt";
    assert vault.drawn() == drawnBefore, "exec drew from a vault on a pull";
    assert usds.totalSupply() == supplyBefore - wad, "exec did not burn the counterparty's USDS";
    assert usds.balanceOf(bufferAddr) == balBufferBefore - wad, "exec did not pull the amount from the buffer";
    assert usds.balanceOf(currentContract) == balConduitBefore, "exec left USDS in the conduit";
}

// Send: the Vow's sin rises by the amount and the recipient receives it as USDS
rule exec_send(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; address target;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref;
    ilk, path, target, wad, eta, prior, ref = settlements(id);
    require path == SettlementConduit.Path.Send;
    address recipientAddr = target;
    address vowAddr = vow();
    require vowAddr != usdsJoin;

    mathint rad = wad * RAY();
    mathint sinVowBefore = vat.sin(vowAddr);
    mathint daiVowBefore = vat.dai(vowAddr);
    mathint daiConduitBefore = vat.dai(currentContract);
    mathint daiJoinBefore = vat.dai(usdsJoin);
    mathint viceBefore = vat.vice();
    mathint debtBefore = vat.debt();
    mathint drawnBefore = vault.drawn();
    mathint supplyBefore = usds.totalSupply();
    mathint balRecipientBefore = usds.balanceOf(recipientAddr);

    exec(e, id);

    assert vat.sin(vowAddr) == sinVowBefore + rad, "exec did not book the payment as Vow sin";
    assert vat.dai(vowAddr) == daiVowBefore, "exec unexpectedly changed the Vow's dai";
    assert vat.dai(currentContract) == daiConduitBefore, "exec left internal dai at the conduit";
    assert vat.dai(usdsJoin) == daiJoinBefore + rad, "exec did not back the minted USDS at the join";
    assert vat.vice() == viceBefore + rad && vat.debt() == debtBefore + rad, "exec did not book the new debt";
    assert vault.drawn() == drawnBefore, "exec drew from a vault on a send";
    assert usds.totalSupply() == supplyBefore + wad, "exec did not mint the payment";
    assert usds.balanceOf(recipientAddr) == balRecipientBefore + wad, "exec did not pay the recipient";
}

// Changing the address of a leg's path after plotting makes the leg non-executable, independently of how the
// contract stores the binding
rule pathChangeInvalidatesApproval(bytes32 ilk, SettlementConduit.Path path, uint256 wad, bytes32 ref, uint256 prior, bytes32 what, address data) {
    env eApprover;
    env eWard;
    env eOperator;

    uint256 id = plot(eApprover, ilk, path, wad, ref, prior);
    address targetBefore = routes(ilk, path);

    file(eWard, ilk, what, data);
    require routes(ilk, path) != targetBefore;

    exec@withrevert(eOperator, id);

    assert lastReverted, "exec succeeded after the leg's path changed";
}

// Revert conditions shared by every path, read before the call
function execCommonReverts(env e, uint256 id) returns bool {
    bytes32 ilk; SettlementConduit.Path path; address target;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref;
    ilk, path, target, wad, eta, prior, ref = settlements(id);
    SettlementConduit.Dir dir = dirOf(path);
    mathint tauBefore = tau();
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(ilk, dir);
    bool newPeriod = tauBefore != 0 && e.block.timestamp / tauBefore != spentLastBefore / tauBefore;
    mathint spentBefore = newPeriod ? 0 : spentWadBefore;
    // Read through the getters, which rules out storage holding an out-of-range enum that the contract's own read
    // would panic on
    SettlementConduit.Status legStatus = status(id);
    SettlementConduit.Status priorStatus = status(prior);

    return e.msg.value > 0 ||
        may(e.msg.sender) != 1 ||
        stopped() != 0 ||
        vat.live() != 1 ||
        legStatus != SettlementConduit.Status.Plotted ||
        e.block.timestamp < eta ||
        (prior != 0 && !isSettled(priorStatus)) ||
        routes(ilk, path) != target ||
        spentBefore + wad > cap(ilk, dir);
}

rule exec_draw_revert(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; address target;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref;
    ilk, path, target, wad, eta, prior, ref = settlements(id);
    require path == SettlementConduit.Path.Draw;
    require target == vault;
    address bufferAddr = vault.buffer();
    address vowAddr = vow();
    require vowAddr != usdsJoin && vowAddr != currentContract && vowAddr != vault;
    require bufferAddr != currentContract;

    bool common = execCommonReverts(e, id);
    mathint rad = wad * RAY();
    mathint vaultWardsConduit = vault.wards(currentContract);
    mathint vatWardsVault = vat.wards(vault);
    mathint sinVaultBefore = vat.sin(vault);
    mathint daiVaultBefore = vat.dai(vault);
    mathint viceBefore = vat.vice();
    mathint debtBefore = vat.debt();
    mathint drawnBefore = vault.drawn();
    mathint canVaultJoin = vat.can(vault, usdsJoin);
    mathint daiJoinBefore = vat.dai(usdsJoin);
    mathint usdsWardsJoin = usds.wards(usdsJoin);
    mathint balBufferBefore = usds.balanceOf(bufferAddr);
    mathint supplyBefore = usds.totalSupply();
    mathint allowanceBufferConduit = usds.allowance(bufferAddr, currentContract);
    mathint balConduitBefore = usds.balanceOf(currentContract);
    mathint daiVowBefore = vat.dai(vowAddr);
    mathint allowanceConduitJoin = usds.allowance(currentContract, usdsJoin);

    exec@withrevert(e, id);

    bool revert1 = common;
    bool revert2 = vaultWardsConduit != 1;
    bool revert3 = rad > max_uint256;
    bool revert4 = vatWardsVault != 1;
    bool revert5 = sinVaultBefore + rad > max_uint256;
    bool revert6 = daiVaultBefore + rad > max_uint256;
    bool revert7 = viceBefore + rad > max_uint256;
    bool revert8 = debtBefore + rad > max_uint256;
    bool revert9 = drawnBefore + wad > max_uint256;
    bool revert10 = canVaultJoin != 1;
    bool revert11 = daiJoinBefore + rad > max_uint256;
    bool revert12 = usdsWardsJoin != 1;
    bool revert13 = balBufferBefore + wad > max_uint256;
    bool revert14 = supplyBefore + wad > max_uint256;
    bool revert15 = allowanceBufferConduit != max_uint256 && allowanceBufferConduit < wad;
    bool revert16 = balConduitBefore + wad > max_uint256;
    bool revert17 = daiVowBefore + rad > max_uint256;
    bool revert18 = allowanceConduitJoin != max_uint256 && allowanceConduitJoin < wad;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9 || revert10 ||
                            revert11 || revert12 || revert13 || revert14 || revert15 ||
                            revert16 || revert17 || revert18, "exec revert rules failed";
}

rule exec_pull_revert(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; address target;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref;
    ilk, path, target, wad, eta, prior, ref = settlements(id);
    require path == SettlementConduit.Path.Pull;
    address bufferAddr = target;
    address vowAddr = vow();
    require vowAddr != usdsJoin && vowAddr != currentContract;
    require bufferAddr != currentContract;

    bool common = execCommonReverts(e, id);
    mathint rad = wad * RAY();
    mathint allowanceBufferConduit = usds.allowance(bufferAddr, currentContract);
    mathint balBufferBefore = usds.balanceOf(bufferAddr);
    mathint balConduitBefore = usds.balanceOf(currentContract);
    mathint daiJoinBefore = vat.dai(usdsJoin);
    mathint daiVowBefore = vat.dai(vowAddr);
    mathint allowanceConduitJoin = usds.allowance(currentContract, usdsJoin);
    mathint supplyBefore = usds.totalSupply();

    exec@withrevert(e, id);

    bool revert1 = common;
    bool revert2 = allowanceBufferConduit != max_uint256 && allowanceBufferConduit < wad;
    bool revert3 = balBufferBefore < wad;
    bool revert4 = balConduitBefore + wad > max_uint256;
    bool revert5 = rad > max_uint256;
    bool revert6 = daiJoinBefore < rad;
    bool revert7 = daiVowBefore + rad > max_uint256;
    bool revert8 = allowanceConduitJoin != max_uint256 && allowanceConduitJoin < wad;
    bool revert9 = supplyBefore < wad;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9, "exec revert rules failed";
}

rule exec_send_revert(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; address target;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref;
    ilk, path, target, wad, eta, prior, ref = settlements(id);
    require path == SettlementConduit.Path.Send;
    address recipientAddr = target;
    address vowAddr = vow();
    require vowAddr != usdsJoin;

    bool common = execCommonReverts(e, id);
    mathint rad = wad * RAY();
    mathint vatWardsConduit = vat.wards(currentContract);
    mathint sinVowBefore = vat.sin(vowAddr);
    mathint daiConduitBefore = vat.dai(currentContract);
    mathint viceBefore = vat.vice();
    mathint debtBefore = vat.debt();
    mathint canConduitJoin = vat.can(currentContract, usdsJoin);
    mathint daiJoinBefore = vat.dai(usdsJoin);
    mathint usdsWardsJoin = usds.wards(usdsJoin);
    mathint balRecipientBefore = usds.balanceOf(recipientAddr);
    mathint supplyBefore = usds.totalSupply();

    exec@withrevert(e, id);

    bool revert1 = common;
    bool revert2 = vatWardsConduit != 1;
    bool revert3 = rad > max_uint256;
    bool revert4 = sinVowBefore + rad > max_uint256;
    bool revert5 = daiConduitBefore + rad > max_uint256;
    bool revert6 = viceBefore + rad > max_uint256;
    bool revert7 = debtBefore + rad > max_uint256;
    bool revert8 = canConduitJoin != 1;
    bool revert9 = daiJoinBefore + rad > max_uint256;
    bool revert10 = usdsWardsJoin != 1;
    bool revert11 = balRecipientBefore + wad > max_uint256;
    bool revert12 = supplyBefore + wad > max_uint256;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9 || revert10 ||
                            revert11 || revert12, "exec revert rules failed";
}
