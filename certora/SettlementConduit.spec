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
// Verified against SettlementConduitHarness, which only adds the two view helpers `routeHash` and `lookupKey`.

using VatMock as vat;
using UsdsMock as usds;
using UsdsJoinMock as usdsJoin;
using AllocatorVaultMock as vault;

methods {
    // SettlementConduit
    function wards(address) external returns (uint256) envfree;
    function approvers(address) external returns (uint256) envfree;
    function operators(address) external returns (uint256) envfree;
    function routes(bytes32) external returns (address, address, address) envfree;
    function cap(bytes32, SettlementConduit.Leg) external returns (uint256) envfree;
    function spent(bytes32, SettlementConduit.Leg) external returns (uint256, uint256) envfree;
    function settlements(uint256) external returns (bytes32, SettlementConduit.Leg, SettlementConduit.Status, uint256, uint256, uint256, bytes32, bytes32) envfree;
    function lookup(bytes32) external returns (uint256) envfree;
    function count() external returns (uint256) envfree;
    function stopped() external returns (uint256) envfree;
    function delay() external returns (uint256) envfree;
    function window() external returns (uint256) envfree;
    function vow() external returns (address) envfree;
    // Harness helpers
    function routeHash(bytes32) external returns (bytes32) envfree;
    function lookupKey(bytes32, SettlementConduit.Leg, bytes32) external returns (bytes32) envfree;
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
    // Calls on a route's vault address resolve to the vault mock
    function _.ilk() external => DISPATCHER(true);
    function _.buffer() external => DISPATCHER(true);
    function _.draw(uint256) external => DISPATCHER(true);
}

definition RAY() returns mathint = 10^27;

definition b32_stopped() returns bytes32 = to_bytes32(0x73746f7070656400000000000000000000000000000000000000000000000000);
definition b32_delay() returns bytes32 = to_bytes32(0x64656c6179000000000000000000000000000000000000000000000000000000);
definition b32_window() returns bytes32 = to_bytes32(0x77696e646f770000000000000000000000000000000000000000000000000000);
definition b32_vault() returns bytes32 = to_bytes32(0x7661756c74000000000000000000000000000000000000000000000000000000);
definition b32_buffer() returns bytes32 = to_bytes32(0x6275666665720000000000000000000000000000000000000000000000000000);
definition b32_recipient() returns bytes32 = to_bytes32(0x726563697069656e740000000000000000000000000000000000000000000000);
definition b32_capPrimeToCore() returns bytes32 = to_bytes32(0x6361705072696d65546f436f7265000000000000000000000000000000000000);
definition b32_capCoreToPrime() returns bytes32 = to_bytes32(0x636170436f7265546f5072696d65000000000000000000000000000000000000);

definition isPendingOrDone(SettlementConduit.Status s) returns bool =
    s == SettlementConduit.Status.Pending || s == SettlementConduit.Status.Done;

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

// A pending or done leg owns the lookup slot of its `(ilk, leg, ref)`, so the same obligation cannot be approved twice
invariant lookupPointsToLeg(uint256 id)
    isPendingOrDone(currentContract.settlements[id].status) =>
        lookup(lookupKey(
            currentContract.settlements[id].ilk,
            currentContract.settlements[id].leg,
            currentContract.settlements[id].ref
        )) == id
    {
        preserved {
            requireInvariant zeroIdUnused();
        }
        preserved cancel(uint256 other) with (env e) {
            requireInvariant lookupPointsToLeg(other);
        }
    }

// A non-zero lookup slot points at a pending or done leg with exactly that `(ilk, leg, ref)`
invariant lookupIsBacked(bytes32 ilk, SettlementConduit.Leg leg, bytes32 ref)
    lookup(lookupKey(ilk, leg, ref)) != 0 => (
        isPendingOrDone(currentContract.settlements[lookup(lookupKey(ilk, leg, ref))].status) &&
        currentContract.settlements[lookup(lookupKey(ilk, leg, ref))].ilk == ilk &&
        currentContract.settlements[lookup(lookupKey(ilk, leg, ref))].leg == leg &&
        currentContract.settlements[lookup(lookupKey(ilk, leg, ref))].ref == ref
    )
    {
        preserved approve(bytes32 ilk_, SettlementConduit.Leg leg_, uint256 wad_, bytes32 ref_, uint256 prior_) with (env e) {
            requireInvariant idsBounded(lookup(lookupKey(ilk, leg, ref)));
        }
    }

// A route with a vault pulls from the vault's own buffer, so a drawn amount is always pulled from where it was minted
invariant bufferFollowsVault(bytes32 ilk)
    currentContract.routes[ilk].vault != 0 => currentContract.routes[ilk].buffer == vault.buffer();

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
        f.selector == sig:approve(bytes32,SettlementConduit.Leg,uint256,bytes32,uint256).selector ||
        f.selector == sig:cancel(uint256).selector ||
        f.selector == sig:exec(uint256).selector ||
        f.selector == sig:wards(address).selector ||
        f.selector == sig:approvers(address).selector ||
        f.selector == sig:operators(address).selector ||
        f.selector == sig:routes(bytes32).selector ||
        f.selector == sig:cap(bytes32,SettlementConduit.Leg).selector ||
        f.selector == sig:spent(bytes32,SettlementConduit.Leg).selector ||
        f.selector == sig:settlements(uint256).selector ||
        f.selector == sig:lookup(bytes32).selector ||
        f.selector == sig:count().selector ||
        f.selector == sig:stopped().selector ||
        f.selector == sig:delay().selector ||
        f.selector == sig:window().selector ||
        f.selector == sig:vat().selector ||
        f.selector == sig:usdsJoin().selector ||
        f.selector == sig:usds().selector ||
        f.selector == sig:vow().selector ||
        f.selector == sig:routeHash(bytes32).selector ||
        f.selector == sig:lookupKey(bytes32,SettlementConduit.Leg,bytes32).selector,
        "Invalid entrypoint";
}

// Verify that each storage variable is only modified in the expected functions
rule storage_affected(method f) {
    env e;

    address anyAddr;
    bytes32 anyIlk;
    SettlementConduit.Leg anyLeg;
    uint256 anyId;
    bytes32 anyKey;

    mathint wardsBefore = wards(anyAddr);
    mathint approversBefore = approvers(anyAddr);
    mathint operatorsBefore = operators(anyAddr);
    address vaultBefore; address bufferBefore; address recipientBefore;
    vaultBefore, bufferBefore, recipientBefore = routes(anyIlk);
    mathint capBefore = cap(anyIlk, anyLeg);
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(anyIlk, anyLeg);
    bytes32 ilkBefore; SettlementConduit.Leg legBefore; SettlementConduit.Status statusBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore; bytes32 routeBefore;
    ilkBefore, legBefore, statusBefore, wadBefore, etaBefore, priorBefore, refBefore, routeBefore = settlements(anyId);
    mathint lookupBefore = lookup(anyKey);
    mathint countBefore = count();
    mathint stoppedBefore = stopped();
    mathint delayBefore = delay();
    mathint windowBefore = window();

    calldataarg args;
    f(e, args);

    mathint wardsAfter = wards(anyAddr);
    mathint approversAfter = approvers(anyAddr);
    mathint operatorsAfter = operators(anyAddr);
    address vaultAfter; address bufferAfter; address recipientAfter;
    vaultAfter, bufferAfter, recipientAfter = routes(anyIlk);
    mathint capAfter = cap(anyIlk, anyLeg);
    uint256 spentWadAfter; uint256 spentLastAfter;
    spentWadAfter, spentLastAfter = spent(anyIlk, anyLeg);
    bytes32 ilkAfter; SettlementConduit.Leg legAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; bytes32 routeAfter;
    ilkAfter, legAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, routeAfter = settlements(anyId);
    mathint lookupAfter = lookup(anyKey);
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
    assert vaultAfter != vaultBefore || bufferAfter != bufferBefore || recipientAfter != recipientBefore =>
        f.selector == sig:file(bytes32,bytes32,address).selector,
        "routes[x] changed in an unexpected function";
    assert capAfter != capBefore =>
        f.selector == sig:file(bytes32,bytes32,uint256).selector,
        "cap[x][y] changed in an unexpected function";
    assert spentWadAfter != spentWadBefore || spentLastAfter != spentLastBefore =>
        f.selector == sig:exec(uint256).selector,
        "spent[x][y] changed in an unexpected function";
    assert statusAfter != statusBefore =>
        f.selector == sig:approve(bytes32,SettlementConduit.Leg,uint256,bytes32,uint256).selector ||
        f.selector == sig:cancel(uint256).selector ||
        f.selector == sig:exec(uint256).selector,
        "settlements[x].status changed in an unexpected function";
    assert ilkAfter != ilkBefore || legAfter != legBefore || wadAfter != wadBefore || etaAfter != etaBefore ||
        priorAfter != priorBefore || refAfter != refBefore || routeAfter != routeBefore =>
        f.selector == sig:approve(bytes32,SettlementConduit.Leg,uint256,bytes32,uint256).selector,
        "settlements[x] changed in an unexpected function";
    assert lookupAfter != lookupBefore =>
        f.selector == sig:approve(bytes32,SettlementConduit.Leg,uint256,bytes32,uint256).selector ||
        f.selector == sig:cancel(uint256).selector,
        "lookup[x] changed in an unexpected function";
    assert countAfter != countBefore =>
        f.selector == sig:approve(bytes32,SettlementConduit.Leg,uint256,bytes32,uint256).selector,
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
    require otherIlk != ilk;

    address vaultBefore; address bufferBefore; address recipientBefore;
    vaultBefore, bufferBefore, recipientBefore = routes(ilk);
    address otherVaultBefore; address otherBufferBefore; address otherRecipientBefore;
    otherVaultBefore, otherBufferBefore, otherRecipientBefore = routes(otherIlk);
    address mockBuffer = vault.buffer();

    file(e, ilk, what, data);

    address vaultAfter; address bufferAfter; address recipientAfter;
    vaultAfter, bufferAfter, recipientAfter = routes(ilk);
    address otherVaultAfter; address otherBufferAfter; address otherRecipientAfter;
    otherVaultAfter, otherBufferAfter, otherRecipientAfter = routes(otherIlk);

    assert what == b32_vault() => vaultAfter == data && recipientAfter == recipientBefore,
        "file did not set vault alone";
    assert what == b32_vault() && data != 0 => bufferAfter == mockBuffer,
        "file did not read the buffer from the vault";
    assert what == b32_vault() && data == 0 => bufferAfter == 0,
        "file did not clear the buffer with the vault";
    assert what == b32_buffer() => bufferAfter == data && vaultAfter == vaultBefore && recipientAfter == recipientBefore,
        "file did not set buffer alone";
    assert what == b32_recipient() => recipientAfter == data && vaultAfter == vaultBefore && bufferAfter == bufferBefore,
        "file did not set recipient alone";
    assert otherVaultAfter == otherVaultBefore && otherBufferAfter == otherBufferBefore && otherRecipientAfter == otherRecipientBefore,
        "file unexpectedly changed another route";
}

rule file_ilk_address_revert(bytes32 ilk, bytes32 what, address data) {
    env e;

    mathint wardsSender = wards(e.msg.sender);
    address vaultBefore; address bufferBefore; address recipientBefore;
    vaultBefore, bufferBefore, recipientBefore = routes(ilk);
    bytes32 mockIlk = vault.ilk();

    file@withrevert(e, ilk, what, data);

    bool revert1 = e.msg.value > 0;
    bool revert2 = wardsSender != 1;
    bool revert3 = what == b32_vault() && data != 0 && mockIlk != ilk;
    bool revert4 = what == b32_buffer() && vaultBefore != 0;
    bool revert5 = what != b32_vault() && what != b32_buffer() && what != b32_recipient();

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5, "file revert rules failed";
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

rule approve(bytes32 ilk, SettlementConduit.Leg leg, uint256 wad, bytes32 ref, uint256 prior) {
    env e;

    mathint countBefore = count();
    mathint delayBefore = delay();
    bytes32 routeBefore = routeHash(ilk);
    bytes32 key = lookupKey(ilk, leg, ref);

    uint256 otherId;
    require otherId != countBefore + 1;
    bytes32 otherKey;
    require otherKey != key;
    mathint lookupOtherBefore = lookup(otherKey);
    bytes32 otherIlkBefore; SettlementConduit.Leg otherLegBefore; SettlementConduit.Status otherStatusBefore;
    uint256 otherWadBefore; uint256 otherEtaBefore; uint256 otherPriorBefore; bytes32 otherRefBefore; bytes32 otherRouteBefore;
    otherIlkBefore, otherLegBefore, otherStatusBefore, otherWadBefore, otherEtaBefore, otherPriorBefore, otherRefBefore, otherRouteBefore = settlements(otherId);

    uint256 id = approve(e, ilk, leg, wad, ref, prior);

    bytes32 ilkAfter; SettlementConduit.Leg legAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; bytes32 routeAfter;
    ilkAfter, legAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, routeAfter = settlements(id);
    bytes32 otherIlkAfter; SettlementConduit.Leg otherLegAfter; SettlementConduit.Status otherStatusAfter;
    uint256 otherWadAfter; uint256 otherEtaAfter; uint256 otherPriorAfter; bytes32 otherRefAfter; bytes32 otherRouteAfter;
    otherIlkAfter, otherLegAfter, otherStatusAfter, otherWadAfter, otherEtaAfter, otherPriorAfter, otherRefAfter, otherRouteAfter = settlements(otherId);

    assert id == countBefore + 1, "approve did not return the next id";
    assert count() == countBefore + 1, "approve did not increment count";
    assert lookup(key) == id, "approve did not register the lookup key";
    assert lookup(otherKey) == lookupOtherBefore, "approve unexpectedly changed another lookup key";
    assert ilkAfter == ilk, "approve did not store ilk";
    assert legAfter == leg, "approve did not store leg";
    assert statusAfter == SettlementConduit.Status.Pending, "approve did not set the leg pending";
    assert wadAfter == wad, "approve did not store wad";
    assert etaAfter == e.block.timestamp + delayBefore, "approve did not set eta to now plus delay";
    assert priorAfter == prior, "approve did not store prior";
    assert refAfter == ref, "approve did not store ref";
    assert routeAfter == routeBefore, "approve did not bind the current route";
    assert otherIlkAfter == otherIlkBefore && otherLegAfter == otherLegBefore && otherStatusAfter == otherStatusBefore &&
        otherWadAfter == otherWadBefore && otherEtaAfter == otherEtaBefore && otherPriorAfter == otherPriorBefore &&
        otherRefAfter == otherRefBefore && otherRouteAfter == otherRouteBefore,
        "approve unexpectedly changed another leg";
}

rule approve_revert(bytes32 ilk, SettlementConduit.Leg leg, uint256 wad, bytes32 ref, uint256 prior) {
    env e;

    mathint approversSender = approvers(e.msg.sender);
    mathint stoppedBefore = stopped();
    address vaultBefore; address bufferBefore; address recipientBefore;
    vaultBefore, bufferBefore, recipientBefore = routes(ilk);
    SettlementConduit.Status priorStatus = currentContract.settlements[prior].status;
    mathint lookupBefore = lookup(lookupKey(ilk, leg, ref));
    mathint countBefore = count();
    mathint delayBefore = delay();

    approve@withrevert(e, ilk, leg, wad, ref, prior);

    bool revert1 = e.msg.value > 0;
    bool revert2 = approversSender != 1;
    bool revert3 = stoppedBefore != 0;
    bool revert4 = wad == 0;
    bool revert5 = leg == SettlementConduit.Leg.PrimeToCore ? bufferBefore == 0 : recipientBefore == 0;
    bool revert6 = prior != 0 && !isPendingOrDone(priorStatus);
    bool revert7 = lookupBefore != 0;
    bool revert8 = countBefore == max_uint256;
    bool revert9 = e.block.timestamp + delayBefore > max_uint256;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9, "approve revert rules failed";
}

// --- Cancellation ---

rule cancel(uint256 id) {
    env e;

    bytes32 ilkBefore; SettlementConduit.Leg legBefore; SettlementConduit.Status statusBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore; bytes32 routeBefore;
    ilkBefore, legBefore, statusBefore, wadBefore, etaBefore, priorBefore, refBefore, routeBefore = settlements(id);
    bytes32 key = lookupKey(ilkBefore, legBefore, refBefore);

    uint256 otherId;
    require otherId != id;
    bytes32 otherKey;
    require otherKey != key;
    SettlementConduit.Status otherStatusBefore = currentContract.settlements[otherId].status;
    mathint lookupOtherBefore = lookup(otherKey);
    mathint countBefore = count();

    cancel(e, id);

    bytes32 ilkAfter; SettlementConduit.Leg legAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; bytes32 routeAfter;
    ilkAfter, legAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, routeAfter = settlements(id);

    assert statusAfter == SettlementConduit.Status.Cancelled, "cancel did not set the leg cancelled";
    assert ilkAfter == ilkBefore && legAfter == legBefore && wadAfter == wadBefore && etaAfter == etaBefore &&
        priorAfter == priorBefore && refAfter == refBefore && routeAfter == routeBefore,
        "cancel unexpectedly changed the rest of the leg";
    assert lookup(key) == 0, "cancel did not free the lookup key";
    assert lookup(otherKey) == lookupOtherBefore, "cancel unexpectedly changed another lookup key";
    assert currentContract.settlements[otherId].status == otherStatusBefore, "cancel unexpectedly changed another leg";
    assert count() == countBefore, "cancel unexpectedly changed count";
}

rule cancel_revert(uint256 id) {
    env e;

    mathint approversSender = approvers(e.msg.sender);
    mathint wardsSender = wards(e.msg.sender);
    // Read through the getter, which rules out storage holding an out-of-range enum that the contract's own read
    // would panic on
    bytes32 ilk; SettlementConduit.Leg leg; SettlementConduit.Status statusBefore;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; bytes32 route;
    ilk, leg, statusBefore, wad, eta, prior, ref, route = settlements(id);

    cancel@withrevert(e, id);

    bool revert1 = e.msg.value > 0;
    bool revert2 = approversSender != 1 && wardsSender != 1;
    bool revert3 = statusBefore != SettlementConduit.Status.Pending;

    assert lastReverted <=> revert1 || revert2 || revert3, "cancel revert rules failed";
}

// --- Execution ---

// Bookkeeping common to both legs
rule exec(uint256 id) {
    env e;

    bytes32 ilkBefore; SettlementConduit.Leg legBefore; SettlementConduit.Status statusBefore;
    uint256 wadBefore; uint256 etaBefore; uint256 priorBefore; bytes32 refBefore; bytes32 routeBefore;
    ilkBefore, legBefore, statusBefore, wadBefore, etaBefore, priorBefore, refBefore, routeBefore = settlements(id);
    address vaultAddr; address bufferAddr; address recipientAddr;
    vaultAddr, bufferAddr, recipientAddr = routes(ilkBefore);
    require vaultAddr == 0 || vaultAddr == vault;

    mathint windowBefore = window();
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(ilkBefore, legBefore);
    bool newPeriod = windowBefore != 0 && e.block.timestamp / windowBefore != spentLastBefore / windowBefore;

    bytes32 otherIlk; SettlementConduit.Leg otherLeg;
    require otherIlk != ilkBefore || otherLeg != legBefore;
    uint256 spentWadOtherBefore; uint256 spentLastOtherBefore;
    spentWadOtherBefore, spentLastOtherBefore = spent(otherIlk, otherLeg);
    uint256 otherId;
    require otherId != id;
    SettlementConduit.Status otherStatusBefore = currentContract.settlements[otherId].status;
    bytes32 key = lookupKey(ilkBefore, legBefore, refBefore);
    mathint lookupBefore = lookup(key);
    mathint countBefore = count();

    exec(e, id);

    bytes32 ilkAfter; SettlementConduit.Leg legAfter; SettlementConduit.Status statusAfter;
    uint256 wadAfter; uint256 etaAfter; uint256 priorAfter; bytes32 refAfter; bytes32 routeAfter;
    ilkAfter, legAfter, statusAfter, wadAfter, etaAfter, priorAfter, refAfter, routeAfter = settlements(id);

    assert statusAfter == SettlementConduit.Status.Done, "exec did not set the leg done";
    assert ilkAfter == ilkBefore && legAfter == legBefore && wadAfter == wadBefore && etaAfter == etaBefore &&
        priorAfter == priorBefore && refAfter == refBefore && routeAfter == routeBefore,
        "exec unexpectedly changed the rest of the leg";
    uint256 spentWadAfter; uint256 spentLastAfter;
    spentWadAfter, spentLastAfter = spent(ilkBefore, legBefore);
    assert spentWadAfter == (newPeriod ? 0 : spentWadBefore) + wadBefore,
        "exec did not add the amount to the period's spent";
    assert spentLastAfter == e.block.timestamp, "exec did not record its timestamp";
    uint256 spentWadOtherAfter; uint256 spentLastOtherAfter;
    spentWadOtherAfter, spentLastOtherAfter = spent(otherIlk, otherLeg);
    assert spentWadOtherAfter == spentWadOtherBefore && spentLastOtherAfter == spentLastOtherBefore,
        "exec unexpectedly changed another spent";
    assert currentContract.settlements[otherId].status == otherStatusBefore, "exec unexpectedly changed another leg";
    assert lookup(key) == lookupBefore, "exec unexpectedly changed the lookup key";
    assert count() == countBefore, "exec unexpectedly changed count";
}

// Prime-to-Core through a vault: the Prime's debt and Core's surplus both rise by the amount, no USDS stays anywhere
rule exec_primeToCore_vault(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Leg leg; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; bytes32 route;
    ilk, leg, status, wad, eta, prior, ref, route = settlements(id);
    require leg == SettlementConduit.Leg.PrimeToCore;
    address vaultAddr; address bufferAddr; address recipientAddr;
    vaultAddr, bufferAddr, recipientAddr = routes(ilk);
    require vaultAddr == vault;
    requireInvariant bufferFollowsVault(ilk);
    address vowAddr = vow();
    require vowAddr != usdsJoin && vowAddr != currentContract && vowAddr != vault;
    require bufferAddr != currentContract;

    mathint rad = wad * RAY();
    mathint daiVowBefore = vat.dai(vowAddr);
    mathint sinVowBefore = vat.sin(vowAddr);
    mathint sinVaultBefore = vat.sin(vault);
    mathint daiVaultBefore = vat.dai(vault);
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
    assert vat.sin(vault) == sinVaultBefore + rad, "exec did not increase the Prime's debt";
    assert vat.dai(vault) == daiVaultBefore, "exec left internal dai at the vault";
    assert vat.dai(usdsJoin) == daiJoinBefore, "exec left internal dai at the join";
    assert vat.dai(currentContract) == daiConduitBefore, "exec left internal dai at the conduit";
    assert vat.vice() == viceBefore + rad && vat.debt() == debtBefore + rad, "exec did not book the new debt";
    assert vault.drawn() == drawnBefore + wad, "exec did not draw the amount";
    assert usds.totalSupply() == supplyBefore, "exec did not burn what it minted";
    assert usds.balanceOf(bufferAddr) == balBufferBefore, "exec left USDS in the buffer";
    assert usds.balanceOf(currentContract) == balConduitBefore, "exec left USDS in the conduit";
}

// Prime-to-Core from a Prime-funded buffer: the Prime's own USDS is burned into Core's surplus, no debt changes
rule exec_primeToCore_buffer(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Leg leg; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; bytes32 route;
    ilk, leg, status, wad, eta, prior, ref, route = settlements(id);
    require leg == SettlementConduit.Leg.PrimeToCore;
    address vaultAddr; address bufferAddr; address recipientAddr;
    vaultAddr, bufferAddr, recipientAddr = routes(ilk);
    require vaultAddr == 0;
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
    assert vault.drawn() == drawnBefore, "exec drew from a vault on a Prime-funded route";
    assert usds.totalSupply() == supplyBefore - wad, "exec did not burn the Prime's USDS";
    assert usds.balanceOf(bufferAddr) == balBufferBefore - wad, "exec did not pull the amount from the buffer";
    assert usds.balanceOf(currentContract) == balConduitBefore, "exec left USDS in the conduit";
}

// Core-to-Prime: the Vow's sin rises by the amount and the recipient receives it as USDS
rule exec_coreToPrime(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Leg leg; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; bytes32 route;
    ilk, leg, status, wad, eta, prior, ref, route = settlements(id);
    require leg == SettlementConduit.Leg.CoreToPrime;
    address vaultAddr; address bufferAddr; address recipientAddr;
    vaultAddr, bufferAddr, recipientAddr = routes(ilk);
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
    assert vault.drawn() == drawnBefore, "exec drew from a vault on a Core-to-Prime leg";
    assert usds.totalSupply() == supplyBefore + wad, "exec did not mint the payment";
    assert usds.balanceOf(recipientAddr) == balRecipientBefore + wad, "exec did not pay the recipient";
}

rule exec_primeToCore_vault_revert(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Leg leg; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; bytes32 route;
    ilk, leg, status, wad, eta, prior, ref, route = settlements(id);
    require leg == SettlementConduit.Leg.PrimeToCore;
    address vaultAddr; address bufferAddr; address recipientAddr;
    vaultAddr, bufferAddr, recipientAddr = routes(ilk);
    require vaultAddr == vault;
    requireInvariant bufferFollowsVault(ilk);
    address vowAddr = vow();
    require vowAddr != usdsJoin && vowAddr != currentContract && vowAddr != vault;
    require bufferAddr != currentContract;

    mathint operatorsSender = operators(e.msg.sender);
    mathint stoppedBefore = stopped();
    mathint liveBefore = vat.live();
    SettlementConduit.Status priorStatus = currentContract.settlements[prior].status;
    bytes32 routeNow = routeHash(ilk);
    mathint windowBefore = window();
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(ilk, leg);
    bool newPeriod = windowBefore != 0 && e.block.timestamp / windowBefore != spentLastBefore / windowBefore;
    mathint spentBefore = newPeriod ? 0 : spentWadBefore;
    mathint capBefore = cap(ilk, leg);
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

    bool revert1 = e.msg.value > 0;
    bool revert2 = operatorsSender != 1;
    bool revert3 = stoppedBefore != 0;
    bool revert4 = liveBefore != 1;
    bool revert5 = status != SettlementConduit.Status.Pending;
    bool revert6 = e.block.timestamp < eta;
    bool revert7 = prior != 0 && priorStatus != SettlementConduit.Status.Done;
    bool revert8 = route != routeNow;
    bool revert9 = spentBefore + wad > capBefore;
    bool revert10 = vaultWardsConduit != 1;
    bool revert11 = rad > max_uint256;
    bool revert12 = vatWardsVault != 1;
    bool revert13 = sinVaultBefore + rad > max_uint256;
    bool revert14 = daiVaultBefore + rad > max_uint256;
    bool revert15 = viceBefore + rad > max_uint256;
    bool revert16 = debtBefore + rad > max_uint256;
    bool revert17 = drawnBefore + wad > max_uint256;
    bool revert18 = canVaultJoin != 1;
    bool revert19 = daiJoinBefore + rad > max_uint256;
    bool revert20 = usdsWardsJoin != 1;
    bool revert21 = balBufferBefore + wad > max_uint256;
    bool revert22 = supplyBefore + wad > max_uint256;
    bool revert23 = allowanceBufferConduit != max_uint256 && allowanceBufferConduit < wad;
    bool revert24 = balConduitBefore + wad > max_uint256;
    bool revert25 = daiVowBefore + rad > max_uint256;
    bool revert26 = allowanceConduitJoin != max_uint256 && allowanceConduitJoin < wad;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9 || revert10 ||
                            revert11 || revert12 || revert13 || revert14 || revert15 ||
                            revert16 || revert17 || revert18 || revert19 || revert20 ||
                            revert21 || revert22 || revert23 || revert24 || revert25 ||
                            revert26, "exec revert rules failed";
}

rule exec_primeToCore_buffer_revert(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Leg leg; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; bytes32 route;
    ilk, leg, status, wad, eta, prior, ref, route = settlements(id);
    require leg == SettlementConduit.Leg.PrimeToCore;
    address vaultAddr; address bufferAddr; address recipientAddr;
    vaultAddr, bufferAddr, recipientAddr = routes(ilk);
    require vaultAddr == 0;
    address vowAddr = vow();
    require vowAddr != usdsJoin && vowAddr != currentContract;
    require bufferAddr != currentContract;

    mathint operatorsSender = operators(e.msg.sender);
    mathint stoppedBefore = stopped();
    mathint liveBefore = vat.live();
    SettlementConduit.Status priorStatus = currentContract.settlements[prior].status;
    bytes32 routeNow = routeHash(ilk);
    mathint windowBefore = window();
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(ilk, leg);
    bool newPeriod = windowBefore != 0 && e.block.timestamp / windowBefore != spentLastBefore / windowBefore;
    mathint spentBefore = newPeriod ? 0 : spentWadBefore;
    mathint capBefore = cap(ilk, leg);
    mathint rad = wad * RAY();
    mathint allowanceBufferConduit = usds.allowance(bufferAddr, currentContract);
    mathint balBufferBefore = usds.balanceOf(bufferAddr);
    mathint balConduitBefore = usds.balanceOf(currentContract);
    mathint daiJoinBefore = vat.dai(usdsJoin);
    mathint daiVowBefore = vat.dai(vowAddr);
    mathint allowanceConduitJoin = usds.allowance(currentContract, usdsJoin);
    mathint supplyBefore = usds.totalSupply();

    exec@withrevert(e, id);

    bool revert1 = e.msg.value > 0;
    bool revert2 = operatorsSender != 1;
    bool revert3 = stoppedBefore != 0;
    bool revert4 = liveBefore != 1;
    bool revert5 = status != SettlementConduit.Status.Pending;
    bool revert6 = e.block.timestamp < eta;
    bool revert7 = prior != 0 && priorStatus != SettlementConduit.Status.Done;
    bool revert8 = route != routeNow;
    bool revert9 = spentBefore + wad > capBefore;
    bool revert10 = allowanceBufferConduit != max_uint256 && allowanceBufferConduit < wad;
    bool revert11 = balBufferBefore < wad;
    bool revert12 = balConduitBefore + wad > max_uint256;
    bool revert13 = rad > max_uint256;
    bool revert14 = daiJoinBefore < rad;
    bool revert15 = daiVowBefore + rad > max_uint256;
    bool revert16 = allowanceConduitJoin != max_uint256 && allowanceConduitJoin < wad;
    bool revert17 = supplyBefore < wad;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9 || revert10 ||
                            revert11 || revert12 || revert13 || revert14 || revert15 ||
                            revert16 || revert17, "exec revert rules failed";
}

rule exec_coreToPrime_revert(uint256 id) {
    env e;

    bytes32 ilk; SettlementConduit.Leg leg; SettlementConduit.Status status;
    uint256 wad; uint256 eta; uint256 prior; bytes32 ref; bytes32 route;
    ilk, leg, status, wad, eta, prior, ref, route = settlements(id);
    require leg == SettlementConduit.Leg.CoreToPrime;
    address vaultAddr; address bufferAddr; address recipientAddr;
    vaultAddr, bufferAddr, recipientAddr = routes(ilk);
    address vowAddr = vow();
    require vowAddr != usdsJoin;

    mathint operatorsSender = operators(e.msg.sender);
    mathint stoppedBefore = stopped();
    mathint liveBefore = vat.live();
    SettlementConduit.Status priorStatus = currentContract.settlements[prior].status;
    bytes32 routeNow = routeHash(ilk);
    mathint windowBefore = window();
    uint256 spentWadBefore; uint256 spentLastBefore;
    spentWadBefore, spentLastBefore = spent(ilk, leg);
    bool newPeriod = windowBefore != 0 && e.block.timestamp / windowBefore != spentLastBefore / windowBefore;
    mathint spentBefore = newPeriod ? 0 : spentWadBefore;
    mathint capBefore = cap(ilk, leg);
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

    bool revert1 = e.msg.value > 0;
    bool revert2 = operatorsSender != 1;
    bool revert3 = stoppedBefore != 0;
    bool revert4 = liveBefore != 1;
    bool revert5 = status != SettlementConduit.Status.Pending;
    bool revert6 = e.block.timestamp < eta;
    bool revert7 = prior != 0 && priorStatus != SettlementConduit.Status.Done;
    bool revert8 = route != routeNow;
    bool revert9 = spentBefore + wad > capBefore;
    bool revert10 = vatWardsConduit != 1;
    bool revert11 = rad > max_uint256;
    bool revert12 = sinVowBefore + rad > max_uint256;
    bool revert13 = daiConduitBefore + rad > max_uint256;
    bool revert14 = viceBefore + rad > max_uint256;
    bool revert15 = debtBefore + rad > max_uint256;
    bool revert16 = canConduitJoin != 1;
    bool revert17 = daiJoinBefore + rad > max_uint256;
    bool revert18 = usdsWardsJoin != 1;
    bool revert19 = balRecipientBefore + wad > max_uint256;
    bool revert20 = supplyBefore + wad > max_uint256;

    assert lastReverted <=> revert1 || revert2 || revert3 || revert4 || revert5 ||
                            revert6 || revert7 || revert8 || revert9 || revert10 ||
                            revert11 || revert12 || revert13 || revert14 || revert15 ||
                            revert16 || revert17 || revert18 || revert19 || revert20,
                            "exec revert rules failed";
}
