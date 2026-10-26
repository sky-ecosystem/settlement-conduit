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

pragma solidity ^0.8.24;

interface MscSettlementLike {
    function file(bytes32 what, uint256 data) external;
}

interface AuthorityLike {
    function canCall(address src, address dst, bytes4 sig) external view returns (bool);
}

/// @title MscSettlementMom
/// @notice Stops `MscSettlement` without waiting for the governance delay.
/// @dev `owner` is expected to be the PauseProxy and `authority` the Chief, so that the hat can call `stop()`
///      directly. Restarting is a regular executive action: `MscSettlement.file("stopped", 0)`.
contract MscSettlementMom {
    /// @notice The owner, expected to be the PauseProxy.
    address public owner;
    /// @notice The authority consulted for callers other than the owner, expected to be the Chief.
    address public authority;
    /// @notice The settlement module controlled by this Mom.
    MscSettlementLike public immutable msc;

    /// @notice The owner was set.
    /// @param _owner The new owner.
    event SetOwner(address indexed _owner);
    /// @notice The authority was set.
    /// @param _authority The new authority.
    event SetAuthority(address indexed _authority);
    /// @notice The settlement module was stopped.
    event Stop();

    modifier onlyOwner() {
        require(msg.sender == owner, "MscSettlementMom/only-owner");
        _;
    }

    modifier auth() {
        require(isAuthorized(msg.sender, msg.sig), "MscSettlementMom/not-authorized");
        _;
    }

    /// @param msc_ The settlement module to control.
    constructor(address msc_) {
        msc = MscSettlementLike(msc_);

        owner = msg.sender;
        emit SetOwner(msg.sender);
    }

    function isAuthorized(address src, bytes4 sig) internal view returns (bool) {
        if (src == address(this)) {
            return true;
        } else if (src == owner) {
            return true;
        } else if (authority == address(0)) {
            return false;
        } else {
            return AuthorityLike(authority).canCall(src, address(this), sig);
        }
    }

    // --- Governance actions with delay ---

    /// @notice Sets the owner.
    /// @param _owner The new owner.
    function setOwner(address _owner) external onlyOwner {
        owner = _owner;
        emit SetOwner(_owner);
    }

    /// @notice Sets the authority.
    /// @param _authority The new authority.
    function setAuthority(address _authority) external onlyOwner {
        authority = _authority;
        emit SetAuthority(_authority);
    }

    // --- Governance action without delay ---

    /// @notice Halts approvals and executions on the settlement module.
    function stop() external auth {
        msc.file("stopped", 1);
        emit Stop();
    }
}
