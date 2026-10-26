// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

/// @dev Minimal Vat: wards, delegation (`hope`/`move`), `suck` and `live`. Balances are in rad.
contract VatMock {
    mapping(address => uint256) public wards;
    mapping(address => mapping(address => uint256)) public can;
    mapping(address => uint256) public dai;
    mapping(address => uint256) public sin;
    uint256 public debt;
    uint256 public vice;
    uint256 public live = 1;

    modifier auth() {
        require(wards[msg.sender] == 1, "Vat/not-authorized");
        _;
    }

    constructor() {
        wards[msg.sender] = 1;
    }

    function rely(address usr) external auth {
        wards[usr] = 1;
    }

    function cage() external auth {
        live = 0;
    }

    function hope(address usr) external {
        can[msg.sender][usr] = 1;
    }

    function wish(address bit, address usr) internal view returns (bool) {
        return bit == usr || can[bit][usr] == 1;
    }

    function move(address src, address dst, uint256 rad) external {
        require(wish(src, msg.sender), "Vat/not-allowed");
        dai[src] -= rad;
        dai[dst] += rad;
    }

    function suck(address u, address v, uint256 rad) external auth {
        sin[u] += rad;
        dai[v] += rad;
        vice += rad;
        debt += rad;
    }
}
