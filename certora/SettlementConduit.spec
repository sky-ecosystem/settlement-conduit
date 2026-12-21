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
    function approvers(address) external returns (uint256) envfree;
    function operators(address) external returns (uint256) envfree;
    function routes(bytes32, SettlementConduit.Path) external returns (address) envfree;
    function cap(bytes32, SettlementConduit.Leg) external returns (uint256) envfree;
    function spent(bytes32, SettlementConduit.Leg) external returns (uint256, uint256) envfree;
    function settlements(uint256) external returns (bytes32, SettlementConduit.Path, SettlementConduit.Status, uint256, uint256, uint256, bytes32, address) envfree;
    function lookup(bytes32, SettlementConduit.Leg, bytes32) external returns (uint256) envfree;
    function count() external returns (uint256) envfree;
    function stopped() external returns (uint256) envfree;
    function delay() external returns (uint256) envfree;
    function window() external returns (uint256) envfree;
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
definition b32_window() returns bytes32 = to_bytes32(0x77696e646f770000000000000000000000000000000000000000000000000000);
definition b32_draw() returns bytes32 = to_bytes32(0x6472617700000000000000000000000000000000000000000000000000000000);
definition b32_pull() returns bytes32 = to_bytes32(0x70756c6c00000000000000000000000000000000000000000000000000000000);
definition b32_send() returns bytes32 = to_bytes32(0x73656e6400000000000000000000000000000000000000000000000000000000);
definition b32_capPrimeToCore() returns bytes32 = to_bytes32(0x6361705072696d65546f436f7265000000000000000000000000000000000000);
definition b32_capCoreToPrime() returns bytes32 = to_bytes32(0x636170436f7265546f5072696d65000000000000000000000000000000000000);

// Direction of a path: `Send` pays out of Core, the other paths pay into it
definition legOf(SettlementConduit.Path p) returns SettlementConduit.Leg =
    p == SettlementConduit.Path.Send ? SettlementConduit.Leg.CoreToPrime : SettlementConduit.Leg.PrimeToCore;

// A leg that counts as settled for a `prior` dependency
definition isSettled(SettlementConduit.Status s) returns bool =
    s == SettlementConduit.Status.Done || s == SettlementConduit.Status.Closed;

// A leg that owns its `(ilk, leg, ref)` lookup slot
definition holdsRef(SettlementConduit.Status s) returns bool =
    s == SettlementConduit.Status.Pending || isSettled(s);

// --- Invariants ---

// Id 0 is never assigned, so `prior == 0` always means "no dependency"
invariant zeroIdUnused()
    currentContract.settlements[0].status == SettlementConduit.Status.None;

// Ids above `count` have never been approved
invariant idsBounded(uint256 id)
    id > count() => currentContract.settlements[id].status == SettlementConduit.Status.None;

// Every approved leg carries a non-zero amount
invariant legHasAmount(uint256 id)
    currentContract.settlements[id].status != SettlementConduit.Status.None => currentContract.settlements[id].wad > 0;

// Every approved leg was bound to a configured path
invariant legHasTarget(uint256 id)
    currentContract.settlements[id].status != SettlementConduit.Status.None => currentContract.settlements[id].target != 0;

// A pending, done or closed leg owns the lookup slot of its `(ilk, leg, ref)`, so the same obligation cannot be
// approved twice, whichever path of the direction it took
invariant lookupPointsToLeg(uint256 id)
    holdsRef(currentContract.settlements[id].status) =>
        lookup(
            currentContract.settlements[id].ilk,
            legOf(currentContract.settlements[id].path),
            currentContract.settlements[id].ref
        ) == id
    {
        preserved {
            requireInvariant zeroIdUnused();
        }
        preserved cancel(uint256 other) with (env e) {
            requireInvariant lookupPointsToLeg(other);
        }
    }

// A non-zero lookup slot points at a pending, done or closed leg with exactly that `(ilk, leg, ref)`
invariant lookupIsBacked(bytes32 ilk, SettlementConduit.Leg leg, bytes32 ref)
    lookup(ilk, leg, ref) != 0 => (
        holdsRef(currentContract.settlements[lookup(ilk, leg, ref)].status) &&
        currentContract.settlements[lookup(ilk, leg, ref)].ilk == ilk &&
        legOf(currentContract.settlements[lookup(ilk, leg, ref)].path) == leg &&
        currentContract.settlements[lookup(ilk, leg, ref)].ref == ref
    )
    {
        preserved approve(bytes32 ilk_, SettlementConduit.Path path_, uint256 wad_, bytes32 ref_, uint256 prior_) with (env e) {
            requireInvariant idsBounded(lookup(ilk, leg, ref));
        }
    }

// --- Entry points and storage ---

rule entrypoints(method f) {
    assert f.selector == sig:rely(address).selector ||
        f.selector == sig:deny(address).selector ||
        f.selector == sig:addApprover(address).selector ||
        f.selector == sig:removeApprover(address).selector ||
        f.selector == sig:addOperator(address).selector ||
        f.selector == sig:removeOperator(address).selector ||
        f.selector == sig:file(bytes32,uint256).selector ||
        f.selector == sig:file(bytes32,bytes32,address).selector ||
        f.selector == sig:file(bytes32,bytes32,uint256).selector ||
        f.selector == sig:approve(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector ||
        f.selector == sig:cancel(uint256).selector ||
        f.selector == sig:close(uint256).selector ||
        f.selector == sig:exec(uint256).selector ||
        f.selector == sig:wards(address).selector ||
        f.selector == sig:approvers(address).selector ||
        f.selector == sig:operators(address).selector ||
        f.selector == sig:routes(bytes32,SettlementConduit.Path).selector ||
        f.selector == sig:cap(bytes32,SettlementConduit.Leg).selector ||
        f.selector == sig:spent(bytes32,SettlementConduit.Leg).selector ||
        f.selector == sig:settlements(uint256).selector ||
        f.selector == sig:lookup(bytes32,SettlementConduit.Leg,bytes32).selector ||
        f.selector == sig:count().selector ||
        f.selector == sig:stopped().selector ||
        f.selector == sig:delay().selector ||
        f.selector == sig:window().selector ||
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
    SettlementConduit.Leg anyLeg;
    uint256 anyId;
    bytes32 anyRef;

    mathint wardsBefore = wards(anyAddr);
    mathint approversBefore = approvers(anyAddr);
    mathint operatorsBefore = operators(anyAddr);
    address routeBefore = routes(anyIlk, anyPath);
    mathint capBefore = cap(anyIlk, anyLeg);
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(anyIlk, anyLeg);
    bytes32 ilkBefore; SettlementConduit.Path pathBefore; SettlementConduit.Status statusBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore; address targetBefore;
    ilkBefore, pathBefore, statusBefore, wadBefore, etaBefore, priorBefore, refBefore, targetBefore = settlements(anyId);
    mathint lookupBefore = lookup(anyIlk, anyLeg, anyRef);
    mathint countBefore = count();
    mathint stoppedBefore = stopped();
    mathint delayBefore = delay();
    mathint windowBefore = window();

    calldataarg args;
    f(e, args);

    mathint wardsAfter = wards(anyAddr);
    mathint approversAfter = approvers(anyAddr);
    mathint operatorsAfter = operators(anyAddr);
    address routeAfter = routes(anyIlk, anyPath);
    mathint capAfter = cap(anyIlk, anyLeg);
    uint256 spentWadAfter; uint256 spentLastAfter;
    spentWadAfter, spentLastAfter = spent(anyIlk, anyLeg);
    bytes32 ilkAfter; SettlementConduit.Path pathAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; address targetAfter;
    ilkAfter, pathAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, targetAfter = settlements(anyId);
    mathint lookupAfter = lookup(anyIlk, anyLeg, anyRef);
    mathint countAfter = count();
    mathint stoppedAfter = stopped();
    mathint delayAfter = delay();
    mathint windowAfter = window();

    assert wardsAfter != wardsBefore =>
        f.selector == sig:rely(address).selector || f.selector == sig:deny(address).selector,
        "wards[x] changed in an unexpected function";
    assert approversAfter != approversBefore =>
        f.selector == sig:addApprover(address).selector || f.selector == sig:removeApprover(address).selector,
        "approvers[x] changed in an unexpected function";
    assert operatorsAfter != operatorsBefore =>
        f.selector == sig:addOperator(address).selector || f.selector == sig:removeOperator(address).selector,
        "operators[x] changed in an unexpected function";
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
        f.selector == sig:approve(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector ||
        f.selector == sig:cancel(uint256).selector ||
        f.selector == sig:close(uint256).selector ||
        f.selector == sig:exec(uint256).selector,
        "settlements[x].status changed in an unexpected function";
    assert ilkAfter != ilkBefore || pathAfter != pathBefore || wadAfter != wadBefore || etaAfter != etaBefore ||
        priorAfter != priorBefore || refAfter != refBefore || targetAfter != targetBefore =>
        f.selector == sig:approve(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector,
        "settlements[x] changed in an unexpected function";
    assert lookupAfter != lookupBefore =>
        f.selector == sig:approve(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector ||
        f.selector == sig:cancel(uint256).selector,
        "lookup[x][y][z] changed in an unexpected function";
    assert countAfter != countBefore =>
        f.selector == sig:approve(bytes32,SettlementConduit.Path,uint256,bytes32,uint256).selector,
        "count changed in an unexpected function";
    assert stoppedAfter != stoppedBefore || delayAfter != delayBefore || windowAfter != windowBefore =>
        f.selector == sig:file(bytes32,uint256).selector,
        "stopped, delay or window changed in an unexpected function";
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

rule addApprover(address usr) {
    env e;

    address other;
    require other != usr;

    mathint approversOtherBefore = approvers(other);

    addApprover(e, usr);

    assert approvers(usr) == 1, "addApprover did not set approvers[usr]";
    assert approvers(other) == approversOtherBefore, "addApprover unexpectedly changed other approvers[x]";
}

rule addApprover_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    addApprover@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "addApprover revert rules failed";
}

rule removeApprover(address usr) {
    env e;

    address other;
    require other != usr;

    mathint approversOtherBefore = approvers(other);

    removeApprover(e, usr);

    assert approvers(usr) == 0, "removeApprover did not set approvers[usr]";
    assert approvers(other) == approversOtherBefore, "removeApprover unexpectedly changed other approvers[x]";
}

rule removeApprover_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    removeApprover@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "removeApprover revert rules failed";
}

rule addOperator(address usr) {
    env e;

    address other;
    require other != usr;

    mathint operatorsOtherBefore = operators(other);

    addOperator(e, usr);

    assert operators(usr) == 1, "addOperator did not set operators[usr]";
    assert operators(other) == operatorsOtherBefore, "addOperator unexpectedly changed other operators[x]";
}

rule addOperator_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    addOperator@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "addOperator revert rules failed";
}

rule removeOperator(address usr) {
    env e;

    address other;
    require other != usr;

    mathint operatorsOtherBefore = operators(other);

    removeOperator(e, usr);

    assert operators(usr) == 0, "removeOperator did not set operators[usr]";
    assert operators(other) == operatorsOtherBefore, "removeOperator unexpectedly changed other operators[x]";
}

rule removeOperator_revert(address usr) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    removeOperator@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;

    assert lastReverted <=> revert1 || revert2, "removeOperator revert rules failed";
}

rule file_uint(bytes32 what, uint256 data) {
    env e;

    mathint stoppedBefore = stopped();
    mathint delayBefore = delay();
    mathint windowBefore = window();

    file(e, what, data);

    assert what == b32_stopped() => stopped() == data && delay() == delayBefore && window() == windowBefore,
        "file did not set stopped alone";
    assert what == b32_delay() => delay() == data && stopped() == stoppedBefore && window() == windowBefore,
        "file did not set delay alone";
    assert what == b32_window() => window() == data && stopped() == stoppedBefore && delay() == delayBefore,
        "file did not set window alone";
}

rule file_uint_revert(bytes32 what, uint256 data) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    file@withrevert(e, what, data);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;
    bool revert3 = what != b32_stopped() && what != b32_delay() && what != b32_window();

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

    mathint capPrimeToCoreBefore = cap(ilk, SettlementConduit.Leg.PrimeToCore);
    mathint capCoreToPrimeBefore = cap(ilk, SettlementConduit.Leg.CoreToPrime);
    mathint otherCapPrimeToCoreBefore = cap(otherIlk, SettlementConduit.Leg.PrimeToCore);
    mathint otherCapCoreToPrimeBefore = cap(otherIlk, SettlementConduit.Leg.CoreToPrime);

    file(e, ilk, what, data);

    assert what == b32_capPrimeToCore() =>
        cap(ilk, SettlementConduit.Leg.PrimeToCore) == data &&
        cap(ilk, SettlementConduit.Leg.CoreToPrime) == capCoreToPrimeBefore,
        "file did not set capPrimeToCore alone";
    assert what == b32_capCoreToPrime() =>
        cap(ilk, SettlementConduit.Leg.CoreToPrime) == data &&
        cap(ilk, SettlementConduit.Leg.PrimeToCore) == capPrimeToCoreBefore,
        "file did not set capCoreToPrime alone";
    assert cap(otherIlk, SettlementConduit.Leg.PrimeToCore) == otherCapPrimeToCoreBefore &&
        cap(otherIlk, SettlementConduit.Leg.CoreToPrime) == otherCapCoreToPrimeBefore,
        "file unexpectedly changed another cap";
}

rule file_ilk_uint_revert(bytes32 ilk, bytes32 what, uint256 data) {
    env e;

    mathint wardsSender = wards(e.msg.sender);

    file@withrevert(e, ilk, what, data);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;
    bool revert3 = what != b32_capPrimeToCore() && what != b32_capCoreToPrime();

    assert lastReverted <=> revert1 || revert2 || revert3, "file revert rules failed";
}

// --- Approval ---

rule approve(bytes32 ilk, SettlementConduit.Path path, uint256 wad, bytes32 ref, uint256 prior) {
    env e;

    mathint countBefore = count();
    mathint delayBefore = delay();
    address targetBefore = routes(ilk, path);
    SettlementConduit.Leg leg = legOf(path);

    uint256 otherId;
    require otherId != countBefore + 1;
    bytes32 otherIlk; SettlementConduit.Leg otherLeg; bytes32 otherRef;
    require otherIlk != ilk || otherLeg != leg || otherRef != ref;
    mathint lookupOtherBefore = lookup(otherIlk, otherLeg, otherRef);
    bytes32 otherIlkBefore; SettlementConduit.Path otherPathBefore; SettlementConduit.Status otherStatusBefore;
    uint256 otherWadBefore; uint256 otherEtaBefore; uint256 otherPriorBefore; bytes32 otherRefBefore; address otherTargetBefore;
    otherIlkBefore, otherPathBefore, otherStatusBefore, otherWadBefore, otherEtaBefore, otherPriorBefore, otherRefBefore, otherTargetBefore = settlements(otherId);

    uint256 id = approve(e, ilk, path, wad, ref, prior);

    bytes32 ilkAfter; SettlementConduit.Path pathAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; address targetAfter;
    ilkAfter, pathAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, targetAfter = settlements(id);
    bytes32 otherIlkAfter; SettlementConduit.Path otherPathAfter; SettlementConduit.Status otherStatusAfter;
    uint256 otherWadAfter; uint256 otherEtaAfter; uint256 otherPriorAfter; bytes32 otherRefAfter; address otherTargetAfter;
    otherIlkAfter, otherPathAfter, otherStatusAfter, otherWadAfter, otherEtaAfter, otherPriorAfter, otherRefAfter, otherTargetAfter = settlements(otherId);

    assert id == countBefore + 1, "approve did not return the next id";
    assert count() == countBefore + 1, "approve did not increment count";
    assert lookup(ilk, leg, ref) == id, "approve did not register the reference";
    assert lookup(otherIlk, otherLeg, otherRef) == lookupOtherBefore, "approve unexpectedly changed another reference";
    assert ilkAfter == ilk, "approve did not store ilk";
    assert pathAfter == path, "approve did not store path";
    assert statusAfter == SettlementConduit.Status.Pending, "approve did not set the leg pending";
    assert wadAfter == wad, "approve did not store wad";
    assert etaAfter == e.block.timestamp + delayBefore, "approve did not set eta to now plus delay";
    assert priorAfter == prior, "approve did not store prior";
    assert refAfter == ref, "approve did not store ref";
    assert targetAfter == targetBefore, "approve did not bind the path's current address";
    assert otherIlkAfter == otherIlkBefore && otherPathAfter == otherPathBefore && otherStatusAfter == otherStatusBefore &&
        otherWadAfter == otherWadBefore && otherEtaAfter == otherEtaBefore && otherPriorAfter == otherPriorBefore &&
        otherRefAfter == otherRefBefore && otherTargetAfter == otherTargetBefore,
        "approve unexpectedly changed another leg";
}

rule approve_revert(bytes32 ilk, SettlementConduit.Path path, uint256 wad, bytes32 ref, uint256 prior) {
    env e;

    mathint approversSender = approvers(e.msg.sender);
    mathint stoppedBefore = stopped();
    address targetBefore = routes(ilk, path);
    SettlementConduit.Status priorStatus = currentContract.settlements[prior].status;
    mathint lookupBefore = lookup(ilk, legOf(path), ref);
    mathint countBefore = count();
    mathint delayBefore = delay();

    approve@withrevert(e, ilk, path, wad, ref, prior);

    bool revert1 = e.msg.value > 0;
    bool revert2 = approversSender != 1;
    bool revert3 = stoppedBefore != 0;
    bool revert4 = wad == 0;
    bool revert5 = targetBefore == 0;
    bool revert6 = prior != 0 && !holdsRef(priorStatus);
    bool revert7 = lookupBefore != 0;
    bool revert8 = countBefore == max_uint256;
    bool revert9 = e.block.timestamp + delayBefore > max_uint256;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9, "approve revert rules failed";
}

// --- Cancellation ---

rule cancel(uint256 id) {
    env e;

    bytes32 ilkBefore; SettlementConduit.Path pathBefore; SettlementConduit.Status statusBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore; address targetBefore;
    ilkBefore, pathBefore, statusBefore, wadBefore, etaBefore, priorBefore, refBefore, targetBefore = settlements(id);
    SettlementConduit.Leg leg = legOf(pathBefore);

    uint256 otherId;
    require otherId != id;
    bytes32 otherIlk; SettlementConduit.Leg otherLeg; bytes32 otherRef;
    require otherIlk != ilkBefore || otherLeg != leg || otherRef != refBefore;
    SettlementConduit.Status otherStatusBefore = currentContract.settlements[otherId].status;
    mathint lookupOtherBefore = lookup(otherIlk, otherLeg, otherRef);
    mathint countBefore = count();

    cancel(e, id);

    bytes32 ilkAfter; SettlementConduit.Path pathAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; address targetAfter;
    ilkAfter, pathAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, targetAfter = settlements(id);

    assert statusAfter == SettlementConduit.Status.Cancelled, "cancel did not set the leg cancelled";
    assert ilkAfter == ilkBefore && pathAfter == pathBefore && wadAfter == wadBefore && etaAfter == etaBefore &&
        priorAfter == priorBefore && refAfter == refBefore && targetAfter == targetBefore,
        "cancel unexpectedly changed the rest of the leg";
    assert lookup(ilkBefore, leg, refBefore) == 0, "cancel did not free the reference";
    assert lookup(otherIlk, otherLeg, otherRef) == lookupOtherBefore, "cancel unexpectedly changed another reference";
    assert currentContract.settlements[otherId].status == otherStatusBefore, "cancel unexpectedly changed another leg";
    assert count() == countBefore, "cancel unexpectedly changed count";
}

rule cancel_revert(uint256 id) {
    env e;

    mathint approversSender = approvers(e.msg.sender);
    mathint wardsSender = wards(e.msg.sender);
    // Read through the getter, which rules out storage holding an out-of-range enum that the contract's own read
    // would panic on
    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status statusBefore;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, statusBefore, wad, eta, prior, ref, target = settlements(id);

    cancel@withrevert(e, id);

    bool revert1 = e.msg.value > 0;
    bool revert2 = approversSender != 1 && wardsSender != 1;
    bool revert3 = statusBefore != SettlementConduit.Status.Pending;

    assert lastReverted <=> revert1 || revert2 || revert3, "cancel revert rules failed";
}

// --- Closure ---

rule close(uint256 id) {
    env e;

    bytes32 ilkBefore; SettlementConduit.Path pathBefore; SettlementConduit.Status statusBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore; address targetBefore;
    ilkBefore, pathBefore, statusBefore, wadBefore, etaBefore, priorBefore, refBefore, targetBefore = settlements(id);

    uint256 otherId;
    require otherId != id;
    bytes32 anyIlk; SettlementConduit.Leg anyLeg; bytes32 anyRef;
    SettlementConduit.Status otherStatusBefore = currentContract.settlements[otherId].status;
    mathint lookupBefore = lookup(anyIlk, anyLeg, anyRef);
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(anyIlk, anyLeg);
    mathint countBefore = count();
    mathint daiVowBefore = vat.dai(vow());
    mathint sinVowBefore = vat.sin(vow());
    mathint supplyBefore = usds.totalSupply();
    mathint drawnBefore = vault.drawn();

    close(e, id);

    bytes32 ilkAfter; SettlementConduit.Path pathAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; address targetAfter;
    ilkAfter, pathAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, targetAfter = settlements(id);
    uint256 spentWadAfter; uint256 spentLastAfter;
    spentWadAfter, spentLastAfter = spent(anyIlk, anyLeg);

    assert statusAfter == SettlementConduit.Status.Closed, "close did not set the leg closed";
    assert ilkAfter == ilkBefore && pathAfter == pathBefore && wadAfter == wadBefore && etaAfter == etaBefore &&
        priorAfter == priorBefore && refAfter == refBefore && targetAfter == targetBefore,
        "close unexpectedly changed the rest of the leg";
    assert lookup(anyIlk, anyLeg, anyRef) == lookupBefore, "close changed a reference; it must stay consumed";
    assert spentWadAfter == spentWadBefore && spentLastAfter == spentLastBefore, "close unexpectedly changed spent";
    assert currentContract.settlements[otherId].status == otherStatusBefore, "close unexpectedly changed another leg";
    assert count() == countBefore, "close unexpectedly changed count";
    assert vat.dai(vow()) == daiVowBefore && vat.sin(vow()) == sinVowBefore && usds.totalSupply() == supplyBefore &&
        vault.drawn() == drawnBefore, "close moved funds";
}

rule close_revert(uint256 id) {
    env e;

    mathint wardsSender = wards(e.msg.sender);
    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status statusBefore;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, statusBefore, wad, eta, prior, ref, target = settlements(id);

    close@withrevert(e, id);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;
    bool revert3 = statusBefore != SettlementConduit.Status.Pending;

    assert lastReverted <=> revert1 || revert2 || revert3, "close revert rules failed";
}

// --- Execution ---

// Bookkeeping common to every path
rule exec(uint256 id) {
    env e;

    bytes32 ilkBefore; SettlementConduit.Path pathBefore; SettlementConduit.Status statusBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore; address targetBefore;
    ilkBefore, pathBefore, statusBefore, wadBefore, etaBefore, priorBefore, refBefore, targetBefore = settlements(id);
    // The vault mock is the only vault in the scene
    require pathBefore != SettlementConduit.Path.Draw || targetBefore == vault;
    SettlementConduit.Leg leg = legOf(pathBefore);

    mathint windowBefore = window();
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(ilkBefore, leg);
    bool newPeriod = windowBefore != 0 && e.block.timestamp / windowBefore != spentLastBefore / windowBefore;

    bytes32 otherIlk; SettlementConduit.Leg otherLeg;
    require otherIlk != ilkBefore || otherLeg != leg;
    uint256 spentWadOtherBefore; uint256 spentLastOtherBefore;
    spentWadOtherBefore, spentLastOtherBefore = spent(otherIlk, otherLeg);
    uint256 otherId;
    require otherId != id;
    SettlementConduit.Status otherStatusBefore = currentContract.settlements[otherId].status;
    mathint lookupBefore = lookup(ilkBefore, leg, refBefore);
    mathint countBefore = count();

    exec(e, id);

    bytes32 ilkAfter; SettlementConduit.Path pathAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; address targetAfter;
    ilkAfter, pathAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, targetAfter = settlements(id);

    assert statusAfter == SettlementConduit.Status.Done, "exec did not set the leg done";
    assert ilkAfter == ilkBefore && pathAfter == pathBefore && wadAfter == wadBefore && etaAfter == etaBefore &&
        priorAfter == priorBefore && refAfter == refBefore && targetAfter == targetBefore,
        "exec unexpectedly changed the rest of the leg";
    uint256 spentWadAfter; uint256 spentLastAfter;
    spentWadAfter, spentLastAfter = spent(ilkBefore, leg);
    assert spentWadAfter == (newPeriod ? 0 : spentWadBefore) + wadBefore,
        "exec did not add the amount to the period's spent";
    assert spentLastAfter == e.block.timestamp, "exec did not record its timestamp";
    uint256 spentWadOtherAfter; uint256 spentLastOtherAfter;
    spentWadOtherAfter, spentLastOtherAfter = spent(otherIlk, otherLeg);
    assert spentWadOtherAfter == spentWadOtherBefore && spentLastOtherAfter == spentLastOtherBefore,
        "exec unexpectedly changed another spent";
    assert currentContract.settlements[otherId].status == otherStatusBefore, "exec unexpectedly changed another leg";
    assert lookup(ilkBefore, leg, refBefore) == lookupBefore, "exec unexpectedly changed the reference";
    assert count() == countBefore, "exec unexpectedly changed count";
}

// Draw: the amount is drawn from the vault and joined into the Vow; Core's surplus rises, no USDS stays anywhere.
// The vault's own accounting is the AllocatorVault's and is covered by the fork tests, not by the mock.
rule exec_draw(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, status, wad, eta, prior, ref, target = settlements(id);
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

// Pull: the Prime's own USDS is pulled from the pre-funded buffer and burned into Core's surplus, no debt changes
rule exec_pull(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, status, wad, eta, prior, ref, target = settlements(id);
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
    assert usds.totalSupply() == supplyBefore - wad, "exec did not burn the Prime's USDS";
    assert usds.balanceOf(bufferAddr) == balBufferBefore - wad, "exec did not pull the amount from the buffer";
    assert usds.balanceOf(currentContract) == balConduitBefore, "exec left USDS in the conduit";
}

// Send: the Vow's sin rises by the amount and the recipient receives it as USDS
rule exec_send(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, status, wad, eta, prior, ref, target = settlements(id);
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

// Changing the address of a leg's path after approval makes the leg non-executable, independently of how the
// contract stores the binding
rule pathChangeInvalidatesApproval(bytes32 ilk, SettlementConduit.Path path, uint256 wad, bytes32 ref, uint256 prior, bytes32 what, address data) {
    env eApprover;
    env eWard;
    env eOperator;

    uint256 id = approve(eApprover, ilk, path, wad, ref, prior);
    address targetBefore = routes(ilk, path);

    file(eWard, ilk, what, data);
    require routes(ilk, path) != targetBefore;

    exec@withrevert(eOperator, id);

    assert lastReverted, "exec succeeded after the leg's path changed";
}

// Revert conditions shared by every path, read before the call
function execCommonReverts(env e, uint256 id) returns bool {
    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, status, wad, eta, prior, ref, target = settlements(id);
    SettlementConduit.Leg leg = legOf(path);
    mathint windowBefore = window();
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(ilk, leg);
    bool newPeriod = windowBefore != 0 && e.block.timestamp / windowBefore != spentLastBefore / windowBefore;
    mathint spentBefore = newPeriod ? 0 : spentWadBefore;
    SettlementConduit.Status priorStatus = currentContract.settlements[prior].status;

    return e.msg.value > 0 ||
        operators(e.msg.sender) != 1 ||
        stopped() != 0 ||
        vat.live() != 1 ||
        status != SettlementConduit.Status.Pending ||
        e.block.timestamp < eta ||
        (prior != 0 && !isSettled(priorStatus)) ||
        routes(ilk, path) != target ||
        spentBefore + wad > cap(ilk, leg);
}

rule exec_draw_revert(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, status, wad, eta, prior, ref, target = settlements(id);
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

    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, status, wad, eta, prior, ref, target = settlements(id);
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

    bytes32 ilk; SettlementConduit.Path path; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; address target;
    ilk, path, status, wad, eta, prior, ref, target = settlements(id);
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
