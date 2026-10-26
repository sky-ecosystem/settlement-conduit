// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

/// @dev Minimal USDS: `mint` is auth'ed; `burn` and `transferFrom` follow the token's allowance rules.
contract UsdsMock {
    mapping(address => uint256) public wards;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    modifier auth() {
        require(wards[msg.sender] == 1, "Usds/not-authorized");
        _;
    }

    constructor() {
        wards[msg.sender] = 1;
    }

    function rely(address usr) external auth {
        wards[usr] = 1;
    }

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        return true;
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        _spendAllowance(from, value);
        require(balanceOf[from] >= value, "Usds/insufficient-balance");
        balanceOf[from] -= value;
        balanceOf[to] += value;
        return true;
    }

    function mint(address to, uint256 value) external auth {
        balanceOf[to] += value;
        totalSupply += value;
    }

    function burn(address from, uint256 value) external {
        _spendAllowance(from, value);
        require(balanceOf[from] >= value, "Usds/insufficient-balance");
        balanceOf[from] -= value;
        totalSupply -= value;
    }

    function _spendAllowance(address from, uint256 value) internal {
        if (from != msg.sender) {
            uint256 allowed = allowance[from][msg.sender];
            if (allowed != type(uint256).max) {
                require(allowed >= value, "Usds/insufficient-allowance");
                allowance[from][msg.sender] = allowed - value;
            }
        }
    }
}
