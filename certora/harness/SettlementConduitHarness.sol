// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity 0.8.24;

import {SettlementConduit} from "../../src/SettlementConduit.sol";

/// @dev Exposes the two hashes the conduit computes internally so that the spec can reason about them.
contract SettlementConduitHarness is SettlementConduit {
    constructor(address usdsJoin_, address vow_) SettlementConduit(usdsJoin_, vow_) {}

    function routeHash(bytes32 ilk) external view returns (bytes32) {
        return _route(ilk);
    }

    function lookupKey(bytes32 ilk, Leg leg, bytes32 ref) external pure returns (bytes32) {
        return keccak256(abi.encode(ilk, leg, ref));
    }
}
