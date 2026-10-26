// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

interface VatLike {
    function move(address src, address dst, uint256 rad) external;
}

interface UsdsLike {
    function mint(address to, uint256 wad) external;
    function burn(address from, uint256 wad) external;
}

/// @dev Same logic as the production UsdsJoin.
contract UsdsJoinMock {
    VatLike public immutable vat;
    UsdsLike public immutable usds;

    uint256 constant RAY = 10 ** 27;

    constructor(address vat_, address usds_) {
        vat = VatLike(vat_);
        usds = UsdsLike(usds_);
    }

    function join(address usr, uint256 wad) external {
        vat.move(address(this), usr, RAY * wad);
        usds.burn(msg.sender, wad);
    }

    function exit(address usr, uint256 wad) external {
        vat.move(msg.sender, address(this), RAY * wad);
        usds.mint(usr, wad);
    }
}
