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

import {ScriptTools} from "dss-test/ScriptTools.sol";

import {SettlementConduit} from "../src/SettlementConduit.sol";
import {SettlementConduitMom} from "../src/SettlementConduitMom.sol";
import {SettlementConduitInstance} from "./SettlementConduitInstance.sol";

/// @notice Deploys the conduit and its Mom and hands both over to `owner`.
library SettlementConduitDeploy {
    /// @param deployer The deploying address, `msg.sender` of the broadcast. It ends up with no permission.
    /// @param owner The only ward of the conduit and owner of the Mom after deployment, expected to be the PauseProxy.
    /// @param usdsJoin The UsdsJoin adapter.
    /// @param vow The Vow.
    function deploy(address deployer, address owner, address usdsJoin, address vow)
        internal
        returns (SettlementConduitInstance memory inst)
    {
        inst.conduit = address(new SettlementConduit(usdsJoin, vow));
        inst.mom = address(new SettlementConduitMom(inst.conduit));

        ScriptTools.switchOwner(inst.conduit, deployer, owner);
        SettlementConduitMom(inst.mom).setOwner(owner);
    }
}
