// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

/// @dev Minimal Chief-like authority: only the hat can call.
contract AuthorityMock {
    address public hat;

    function lift(address usr) external {
        hat = usr;
    }

    function canCall(address src, address, bytes4) external view returns (bool) {
        return src == hat;
    }
}
