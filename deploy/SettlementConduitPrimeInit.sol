// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Dai Foundation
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

pragma solidity >=0.8.0;

interface AllocatorRolesLike {
    function ilkAdmins(bytes32 ilk) external view returns (address);
    function setRoleAction(bytes32 ilk, uint8 role, address target, bytes4 sig, bool enabled) external;
    function setUserRole(bytes32 ilk, address who, uint8 role, bool enabled) external;
}

interface AllocatorVaultLike {
    function ilk() external view returns (bytes32);
    function buffer() external view returns (address);
    function draw(uint256 wad) external;
}

interface AllocatorBufferLike {
    function approve(address asset, address spender, uint256 amount) external;
}

/// @notice Grants a Prime's allocation system gives the conduit for Prime-to-Core legs.
struct SettlementConduitPrimeConfig {
    bytes32 ilk; // The Prime's allocator ilk
    address roles; // AllocatorRoles
    address vault; // AllocatorVault the conduit may draw from, or zero on a Prime-funded route
    address buffer; // AllocatorBuffer the conduit pulls USDS from
    address usds; // The USDS token
    address conduit; // The SettlementConduit
    uint8 role; // AllocatorRoles role reserved for the conduit's draw-only access
    uint256 allowance; // USDS allowance the buffer grants the conduit
}

/// @notice Prime-side initialization, executed by the Prime's SubProxy as ilk admin and buffer ward.
/// @dev With a vault the conduit receives a role limited to `draw(uint256)`, never vault ward access. Without one the
///      Prime only grants the buffer allowance and funds the buffer itself before each execution.
library SettlementConduitPrimeInit {
    function init(SettlementConduitPrimeConfig memory cfg) internal {
        if (cfg.vault != address(0)) {
            require(AllocatorVaultLike(cfg.vault).ilk() == cfg.ilk, "SettlementConduitPrimeInit/ilk-mismatch");
            require(AllocatorVaultLike(cfg.vault).buffer() == cfg.buffer, "SettlementConduitPrimeInit/buffer-mismatch");
            AllocatorRolesLike(cfg.roles)
                .setRoleAction(cfg.ilk, cfg.role, cfg.vault, AllocatorVaultLike.draw.selector, true);
            AllocatorRolesLike(cfg.roles).setUserRole(cfg.ilk, cfg.conduit, cfg.role, true);
        }
        AllocatorBufferLike(cfg.buffer).approve(cfg.usds, cfg.conduit, cfg.allowance);
    }
}
