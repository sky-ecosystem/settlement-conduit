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

import {DssInstance} from "dss-test/MCD.sol";

import {SettlementConduitInstance} from "./SettlementConduitInstance.sol";

interface SettlementConduitLike {
    function vat() external view returns (address);
    function usdsJoin() external view returns (address);
    function usds() external view returns (address);
    function vow() external view returns (address);
    function wards(address usr) external view returns (uint256);
    function rely(address usr) external;
    function addApprover(address usr) external;
    function addOperator(address usr) external;
    function file(bytes32 what, uint256 data) external;
    function file(bytes32 ilk, bytes32 what, address data) external;
    function file(bytes32 ilk, bytes32 what, uint256 data) external;
}

interface SettlementConduitMomLike {
    function conduit() external view returns (address);
    function owner() external view returns (address);
    function setAuthority(address authority) external;
}

interface AllocatorVaultLike {
    function ilk() external view returns (bytes32);
    function buffer() external view returns (address);
}

interface AllocatorRegistryLike {
    function buffers(bytes32 ilk) external view returns (address);
}

/// @notice System-wide parameters set once by the onboarding executive.
struct SettlementConduitConfig {
    bytes32 conduitKey; // Chainlog key of the conduit, for example "SETTLEMENT_CONDUIT"
    bytes32 momKey; // Chainlog key of the Mom, for example "SETTLEMENT_CONDUIT_MOM"
    uint256 delay; // Seconds between the approval and the earliest execution of a leg
    uint256 window; // Cap window in seconds, 0 for lifetime caps
    address[] approvers; // Addresses allowed to approve and cancel legs
    address[] operators; // Addresses allowed to execute legs
}

/// @notice One settlement route and its caps, set by an executive per counterparty.
/// @dev Exactly one shape applies: a vault (buffer read from it), a Prime-funded buffer without a vault, or neither
///      for a recipient that is only ever paid. `recipient` can be combined with any of them.
struct SettlementConduitRouteConfig {
    bytes32 ilk; // Route key: the allocator ilk, or a label for a counterparty without a vault
    address vault; // AllocatorVault the conduit draws from, or zero
    address buffer; // Prime-funded buffer the conduit pulls from when there is no vault, or zero
    address recipient; // Destination of Core-to-Prime legs, or zero
    uint256 capPrimeToCore; // Max Prime-to-Core amount per window, 18 decimals
    uint256 capCoreToPrime; // Max Core-to-Prime amount per window, 18 decimals
}

/// @notice Core-side initialization, executed by the PauseProxy through an executive.
library SettlementConduitInit {
    /// @notice Wires the conduit into Core: Vat authority, Mom, parameters, roles and chainlog entries.
    function init(DssInstance memory dss, SettlementConduitInstance memory inst, SettlementConduitConfig memory cfg)
        internal
    {
        SettlementConduitLike conduit = SettlementConduitLike(inst.conduit);
        SettlementConduitMomLike mom = SettlementConduitMomLike(inst.mom);
        address pauseProxy = dss.chainlog.getAddress("MCD_PAUSE_PROXY");

        require(conduit.vat() == address(dss.vat), "SettlementConduitInit/vat-mismatch");
        require(conduit.usdsJoin() == dss.chainlog.getAddress("USDS_JOIN"), "SettlementConduitInit/usds-join-mismatch");
        require(conduit.usds() == dss.chainlog.getAddress("USDS"), "SettlementConduitInit/usds-mismatch");
        require(conduit.vow() == address(dss.vow), "SettlementConduitInit/vow-mismatch");
        require(conduit.wards(pauseProxy) == 1, "SettlementConduitInit/pause-proxy-not-ward");
        require(mom.conduit() == inst.conduit, "SettlementConduitInit/mom-conduit-mismatch");
        require(mom.owner() == pauseProxy, "SettlementConduitInit/mom-owner-mismatch");

        // Core-to-Prime legs need `Vat.suck`
        dss.vat.rely(inst.conduit);
        // The Mom stops the conduit on behalf of the Chief hat
        conduit.rely(inst.mom);
        mom.setAuthority(dss.chainlog.getAddress("MCD_ADM"));

        conduit.file("delay", cfg.delay);
        conduit.file("window", cfg.window);
        for (uint256 i = 0; i < cfg.approvers.length; i++) {
            conduit.addApprover(cfg.approvers[i]);
        }
        for (uint256 i = 0; i < cfg.operators.length; i++) {
            conduit.addOperator(cfg.operators[i]);
        }

        dss.chainlog.setAddress(cfg.conduitKey, inst.conduit);
        dss.chainlog.setAddress(cfg.momKey, inst.mom);
    }

    /// @notice Sets or replaces the route of one counterparty together with its caps.
    /// @dev A vault route is checked against the Vat and the AllocatorRegistry so that a typo in `ilk` or a stale
    ///      vault address fails the executive instead of silently filing an unusable route.
    function initRoute(
        DssInstance memory dss,
        SettlementConduitInstance memory inst,
        SettlementConduitRouteConfig memory cfg
    ) internal {
        SettlementConduitLike conduit = SettlementConduitLike(inst.conduit);
        require(
            cfg.vault != address(0) || cfg.buffer != address(0) || cfg.recipient != address(0),
            "SettlementConduitInit/empty-route"
        );

        if (cfg.vault != address(0)) {
            require(cfg.buffer == address(0), "SettlementConduitInit/buffer-with-vault");
            require(AllocatorVaultLike(cfg.vault).ilk() == cfg.ilk, "SettlementConduitInit/ilk-mismatch");
            (, uint256 rate,,,) = dss.vat.ilks(cfg.ilk);
            require(rate > 0, "SettlementConduitInit/ilk-not-init");
            address registry = dss.chainlog.getAddress("ALLOCATOR_REGISTRY");
            require(
                AllocatorRegistryLike(registry).buffers(cfg.ilk) == AllocatorVaultLike(cfg.vault).buffer(),
                "SettlementConduitInit/buffer-not-registered"
            );
            conduit.file(cfg.ilk, "vault", cfg.vault);
        } else {
            // Clearing the vault also clears the buffer it had set, so a Prime-funded buffer can be filed next
            conduit.file(cfg.ilk, "vault", address(0));
            conduit.file(cfg.ilk, "buffer", cfg.buffer);
        }
        conduit.file(cfg.ilk, "recipient", cfg.recipient);
        conduit.file(cfg.ilk, "capPrimeToCore", cfg.capPrimeToCore);
        conduit.file(cfg.ilk, "capCoreToPrime", cfg.capCoreToPrime);
    }
}
