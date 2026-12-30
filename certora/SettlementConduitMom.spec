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

// SettlementConduitMom.spec

using SettlementConduit as conduit;
using AuthorityMock as authorityMock;

methods {
    function owner() external returns (address) envfree;
    function authority() external returns (address) envfree;
    function conduit.wards(address) external returns (uint256) envfree;
    function conduit.stopped() external returns (uint256) envfree;
    function authorityMock.canCall(address, address, bytes4) external returns (bool) envfree;
    // Calls on the authority address resolve to the authority mock
    function _.canCall(address, address, bytes4) external => DISPATCHER(true);
}

// bytes4(keccak256("stop()"))
definition sig_stop() returns bytes4 = to_bytes4(0x07da68f5);

rule entrypoints(method f) {
    assert f.selector == sig:setOwner(address).selector ||
        f.selector == sig:setAuthority(address).selector ||
        f.selector == sig:stop().selector ||
        f.selector == sig:owner().selector ||
        f.selector == sig:authority().selector ||
        f.selector == sig:conduit().selector,
        "Invalid entrypoint";
}

// Verify that each storage variable is only modified in the expected functions
rule storage_affected(method f) {
    env e;

    address ownerBefore = owner();
    address authorityBefore = authority();
    mathint stoppedBefore = conduit.stopped();

    calldataarg args;
    f(e, args);

    address ownerAfter = owner();
    address authorityAfter = authority();
    mathint stoppedAfter = conduit.stopped();

    assert ownerAfter != ownerBefore => f.selector == sig:setOwner(address).selector,
        "owner changed in an unexpected function";
    assert authorityAfter != authorityBefore => f.selector == sig:setAuthority(address).selector,
        "authority changed in an unexpected function";
    assert stoppedAfter != stoppedBefore => f.selector == sig:stop().selector,
        "conduit.stopped changed in an unexpected function";
}

rule setOwner(address usr) {
    env e;

    setOwner(e, usr);

    assert owner() == usr, "setOwner did not set owner";
}

rule setOwner_revert(address usr) {
    env e;

    address ownerBefore = owner();

    setOwner@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = e.msg.sender != ownerBefore;

    assert lastReverted <=> revert1 || revert2, "setOwner revert rules failed";
}

rule setAuthority(address usr) {
    env e;

    setAuthority(e, usr);

    assert authority() == usr, "setAuthority did not set authority";
}

rule setAuthority_revert(address usr) {
    env e;

    address ownerBefore = owner();

    setAuthority@withrevert(e, usr);

    bool revert1 = e.msg.value > 0;
    bool revert2 = e.msg.sender != ownerBefore;

    assert lastReverted <=> revert1 || revert2, "setAuthority revert rules failed";
}

rule stop() {
    env e;

    stop(e);

    assert conduit.stopped() == 1, "stop did not stop the conduit";
}

// The Mom is a ward of the conduit, so check that its one action touches nothing but `stopped`
rule stop_boundaries() {
    env e;

    address anyAddr;
    bytes32 anyIlk;
    SettlementConduit.Path anyPath;
    SettlementConduit.Dir anyDir;
    uint256 anyId;
    bytes32 anyRef;

    mathint wardsBefore = conduit.wards[anyAddr];
    mathint canBefore = conduit.can[anyAddr];
    mathint mayBefore = conduit.may[anyAddr];
    address routeBefore = conduit.routes[anyIlk][anyPath];
    mathint capBefore = conduit.cap[anyIlk][anyDir];
    mathint spentWadBefore = conduit.spent[anyIlk][anyDir].wad;
    mathint spentLastBefore = conduit.spent[anyIlk][anyDir].last;
    SettlementConduit.Status statusBefore = conduit.status[anyId];
    mathint wadBefore = conduit.settlements[anyId].wad;
    mathint lookupBefore = conduit.lookup[anyIlk][anyDir][anyRef];
    mathint idsBefore = conduit.ids;
    mathint delayBefore = conduit.delay;
    mathint tauBefore = conduit.tau;

    stop(e);

    assert conduit.wards[anyAddr] == wardsBefore, "stop changed wards";
    assert conduit.can[anyAddr] == canBefore, "stop changed can";
    assert conduit.may[anyAddr] == mayBefore, "stop changed may";
    assert conduit.routes[anyIlk][anyPath] == routeBefore, "stop changed routes";
    assert conduit.cap[anyIlk][anyDir] == capBefore, "stop changed cap";
    assert conduit.spent[anyIlk][anyDir].wad == spentWadBefore && conduit.spent[anyIlk][anyDir].last == spentLastBefore,
        "stop changed spent";
    assert conduit.status[anyId] == statusBefore && conduit.settlements[anyId].wad == wadBefore,
        "stop changed a settlement";
    assert conduit.lookup[anyIlk][anyDir][anyRef] == lookupBefore, "stop changed lookup";
    assert conduit.ids == idsBefore, "stop changed ids";
    assert conduit.delay == delayBefore, "stop changed delay";
    assert conduit.tau == tauBefore, "stop changed tau";
}

rule stop_revert() {
    env e;

    address ownerBefore = owner();
    address authorityBefore = authority();
    bool canCall = authorityMock.canCall(e.msg.sender, currentContract, sig_stop());
    mathint conduitWardsMom = conduit.wards(currentContract);

    stop@withrevert(e);

    bool authorized = e.msg.sender == currentContract ||
        e.msg.sender == ownerBefore ||
        (authorityBefore != 0 && canCall);

    bool revert1 = e.msg.value > 0;
    bool revert2 = !authorized;
    bool revert3 = conduitWardsMom != 1;

    assert lastReverted <=> revert1 || revert2 || revert3, "stop revert rules failed";
}
