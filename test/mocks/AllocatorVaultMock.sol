// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

interface VatLike {
    function hope(address usr) external;
    function suck(address u, address v, uint256 rad) external;
}

interface UsdsJoinLike {
    function vat() external view returns (address);
    function exit(address usr, uint256 wad) external;
}

/// @dev Minimal AllocatorVault: `draw` is auth'ed by wards instead of AllocatorRoles, and the urn debt is modelled
///      as internal dai sucked against the vault's own sin instead of a `frob`.
contract AllocatorVaultMock {
    mapping(address => uint256) public wards;
    VatLike public immutable vat;
    UsdsJoinLike public immutable usdsJoin;
    bytes32 public immutable ilk;
    address public immutable buffer;
    uint256 public drawn;

    uint256 constant RAY = 10 ** 27;

    modifier auth() {
        require(wards[msg.sender] == 1, "AllocatorVault/not-authorized");
        _;
    }

    constructor(address usdsJoin_, bytes32 ilk_, address buffer_) {
        usdsJoin = UsdsJoinLike(usdsJoin_);
        vat = VatLike(usdsJoin.vat());
        ilk = ilk_;
        buffer = buffer_;
        vat.hope(usdsJoin_);
        wards[msg.sender] = 1;
    }

    function rely(address usr) external auth {
        wards[usr] = 1;
    }

    function draw(uint256 wad) external auth {
        vat.suck(address(this), address(this), wad * RAY);
        drawn += wad;
        usdsJoin.exit(buffer, wad);
    }
}
