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

interface ChainlogLike {
    function getAddress(bytes32 key) external view returns (address);
}

interface SettlementConduitLike {
    // Mirrors `SettlementConduit.Path`; enums are `uint8` in the ABI, so the layout is all that must match
    enum Path {
        Draw,
        Pull,
        Send
    }

    function usds() external view returns (address);
    function routes(bytes32 ilk, Path path) external view returns (address);
}

interface AllocatorRolesLike {
    function setRoleAction(bytes32 ilk, uint8 role, address target, bytes4 sig, bool enabled) external;
    function setUserRole(bytes32 ilk, address who, uint8 role, bool enabled) external;
}

interface AllocatorVaultLike {
    function ilk() external view returns (bytes32);
    function roles() external view returns (address);
    function buffer() external view returns (address);
    function draw(uint256 wad) external;
}

interface AllocatorBufferLike {
    function approve(address asset, address spender, uint256 amount) external;
}

/// @notice Permissions that a counterparty's Allocator system gives the conduit for inflows.
/// @dev The conduit is looked up in the chainlog and its path for `ilk` must already name `vault` (`Draw`) or
///      `buffer` (`Pull`), so the Core executive that files the route runs before this. `role` must be a role of
///      `ilk` that nothing else uses: `AllocatorRoles` cannot enumerate members or actions, so an existing role
///      would hand its members `draw` access and give the conduit whatever the role already allows.
struct SettlementConduitAllocatorConfig {
    bytes32 ilk; // The counterparty's allocator ilk
    address chainlog; // The Chainlog
    bytes32 conduitKey; // Chainlog key of the conduit, for example "SETTLEMENT_CONDUIT"
    address conduit; // The SettlementConduit; it must match the chainlog entry
    address vault; // AllocatorVault the conduit may draw from, or zero on a pre-funded route
    address buffer; // AllocatorBuffer the conduit pulls USDS from; the vault's buffer when a vault is set
    uint8 role; // AllocatorRoles role reserved for the conduit's draw-only access
    uint256 allowance; // USDS allowance the buffer grants the conduit
}

/// @notice Allocator-side initialization, executed by the counterparty's SubProxy as ilk admin and buffer ward.
/// @dev With a vault the conduit receives a role limited to `draw(uint256)`, never vault ward access. Without one the
///      counterparty only grants the buffer allowance and funds the buffer itself before each execution.
library SettlementConduitAllocatorInit {
    /// @notice Grants the conduit what the configured path needs: the draw role with a vault, and the buffer
    ///         allowance in both cases.
    function init(SettlementConduitAllocatorConfig memory cfg) internal {
        require(
            cfg.conduit == ChainlogLike(cfg.chainlog).getAddress(cfg.conduitKey),
            "SettlementConduitAllocatorInit/conduit-mismatch"
        );
        SettlementConduitLike conduit = SettlementConduitLike(cfg.conduit);

        if (cfg.vault != address(0)) {
            AllocatorVaultLike vault = AllocatorVaultLike(cfg.vault);
            require(vault.ilk() == cfg.ilk, "SettlementConduitAllocatorInit/ilk-mismatch");
            require(vault.buffer() == cfg.buffer, "SettlementConduitAllocatorInit/buffer-mismatch");
            require(
                conduit.routes(cfg.ilk, SettlementConduitLike.Path.Draw) == cfg.vault,
                "SettlementConduitAllocatorInit/draw-route-mismatch"
            );
            AllocatorRolesLike roles = AllocatorRolesLike(vault.roles());
            roles.setRoleAction(cfg.ilk, cfg.role, cfg.vault, AllocatorVaultLike.draw.selector, true);
            roles.setUserRole(cfg.ilk, cfg.conduit, cfg.role, true);
        } else {
            require(
                conduit.routes(cfg.ilk, SettlementConduitLike.Path.Pull) == cfg.buffer,
                "SettlementConduitAllocatorInit/pull-route-mismatch"
            );
        }
        AllocatorBufferLike(cfg.buffer).approve(conduit.usds(), cfg.conduit, cfg.allowance);
    }

    /// @notice Revokes what `init` granted: the draw role, when a vault is set, and the buffer allowance.
    /// @dev For offboarding, or before moving the counterparty to another path. A move from `Draw` to `Pull` is
    ///      `revoke` with the old configuration followed by `init` with the new one, which grants the allowance again.
    function revoke(SettlementConduitAllocatorConfig memory cfg) internal {
        if (cfg.vault != address(0)) {
            AllocatorRolesLike roles = AllocatorRolesLike(AllocatorVaultLike(cfg.vault).roles());
            roles.setUserRole(cfg.ilk, cfg.conduit, cfg.role, false);
            roles.setRoleAction(cfg.ilk, cfg.role, cfg.vault, AllocatorVaultLike.draw.selector, false);
        }
        AllocatorBufferLike(cfg.buffer).approve(SettlementConduitLike(cfg.conduit).usds(), cfg.conduit, 0);
    }
}
