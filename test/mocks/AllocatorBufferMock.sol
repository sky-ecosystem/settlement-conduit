// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

interface GemLike {
    function approve(address spender, uint256 value) external returns (bool);
}

/// @dev Same logic as the production AllocatorBuffer.
contract AllocatorBufferMock {
    mapping(address => uint256) public wards;

    modifier auth() {
        require(wards[msg.sender] == 1, "AllocatorBuffer/not-authorized");
        _;
    }

    constructor() {
        wards[msg.sender] = 1;
    }

    function approve(address asset, address spender, uint256 amount) external auth {
        GemLike(asset).approve(spender, amount);
    }
}
