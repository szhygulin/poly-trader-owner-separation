// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { ICollateralOnramp } from "../../../src/interfaces/ICollateralOnramp.sol";

/// @title MockOnramp
/// @notice Call-recording stand-in for the V2 `CollateralOnramp` used in
///         offline unit tests. Records every `wrap` call (input asset,
///         recipient, amount, `msg.sender`) so vault unit tests can assert
///         the vault is the caller and the parameters were forwarded exactly
///         as the V2 onramp expects.
/// @dev    Test fixture only — does NOT perform any ERC20 movement, mint any
///         PMCT, or check allowances. The vault unit tests assert the call
///         shape, not the post-call balance arithmetic. The real wrap path
///         is exercised by the orchestrator's Polygon-fork integration suite.
contract MockOnramp is ICollateralOnramp {
    /// @notice The asset passed to each `wrap` call, in arrival order.
    address[] public wrapAssets;
    /// @notice The recipient passed to each `wrap` call, in arrival order.
    address[] public wrapRecipients;
    /// @notice The amount passed to each `wrap` call, in arrival order.
    uint256[] public wrapAmounts;
    /// @notice `msg.sender` of each `wrap` call, in arrival order.
    address[] public wrapSenders;

    /// @notice Total number of `wrap` calls received.
    uint256 public wrapCount;

    /// @inheritdoc ICollateralOnramp
    function wrap(address _asset, address _to, uint256 _amount) external {
        wrapAssets.push(_asset);
        wrapRecipients.push(_to);
        wrapAmounts.push(_amount);
        wrapSenders.push(msg.sender);
        wrapCount += 1;
    }

    /// @notice Number of recorded `wrapAssets` entries (read helper).
    function wrapAssetsLength() external view returns (uint256) {
        return wrapAssets.length;
    }
}
