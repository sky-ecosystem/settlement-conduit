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

pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {ScriptTools} from "dss-test/ScriptTools.sol";
import {ChainlogAbstract} from "dss-interfaces/dss/ChainlogAbstract.sol";

import {SettlementConduitDeploy} from "../deploy/SettlementConduitDeploy.sol";
import {SettlementConduitInstance} from "../deploy/SettlementConduitInstance.sol";

/// @notice Deploys the conduit and its Mom owned by the PauseProxy, reading Core addresses from the chainlog.
/// @dev Exports the addresses to `script/output/<FOUNDRY_ROOT_CHAINID>/settlement-conduit-deploy-<timestamp>.json`.
contract SettlementConduitDeployScript is Script {
    string constant NAME = "settlement-conduit-deploy";
    address constant CHAINLOG = 0xdA0Ab1e0017DEbCd72Be8599041a2aa3bA7e740F;

    function run() external {
        address deployer = msg.sender;
        // forge-std's DEFAULT_SENDER is what `msg.sender` is when `--sender` was not given
        require(deployer != DEFAULT_SENDER, "SettlementConduitDeployScript/sender-not-set");

        // Read the three addresses directly: `getAddress` reverts on a missing key, where the `DssInstance` loader
        // would return zero
        ChainlogAbstract chainlog = ChainlogAbstract(CHAINLOG);
        address pauseProxy = chainlog.getAddress("MCD_PAUSE_PROXY");
        address usdsJoin = chainlog.getAddress("USDS_JOIN");
        address vow = chainlog.getAddress("MCD_VOW");

        console.log("Deployer:        %s", deployer);
        console.log("MCD_PAUSE_PROXY: %s", pauseProxy);
        console.log("USDS_JOIN:       %s", usdsJoin);
        console.log("MCD_VOW:         %s", vow);

        vm.startBroadcast(deployer);
        SettlementConduitInstance memory inst = SettlementConduitDeploy.deploy(deployer, pauseProxy, usdsJoin, vow);
        vm.stopBroadcast();

        console.log("SettlementConduit:    %s", inst.conduit);
        console.log("SettlementConduitMom: %s", inst.mom);

        ScriptTools.exportContract(NAME, "conduit", inst.conduit);
        ScriptTools.exportContract(NAME, "mom", inst.mom);
    }
}
