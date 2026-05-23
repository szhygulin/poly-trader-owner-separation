// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { ICollateralOfframp } from "../../../src/interfaces/ICollateralOfframp.sol";

/// @title MockOfframp
/// @notice Call-recording stand-in for the V2 `CollateralOfframp` used in
///         offline unit tests. Symmetric counterpart to `MockOnramp`.
/// @dev    Test fixture only — does NOT perform any ERC20 movement, burn any
///         PMCT, or check allowances. The vault unit tests assert the call
///         shape, not the post-call balance arithmetic.
contract MockOfframp is ICollateralOfframp {
    /// @notice The asset passed to each `unwrap` call, in arrival order.
    address[] public unwrapAssets;
    /// @notice The recipient passed to each `unwrap` call, in arrival order.
    address[] public unwrapRecipients;
    /// @notice The amount passed to each `unwrap` call, in arrival order.
    uint256[] public unwrapAmounts;
    /// @notice `msg.sender` of each `unwrap` call, in arrival order.
    address[] public unwrapSenders;

    /// @notice Total number of `unwrap` calls received.
    uint256 public unwrapCount;

    /// @inheritdoc ICollateralOfframp
    function unwrap(address _asset, address _to, uint256 _amount) external {
        unwrapAssets.push(_asset);
        unwrapRecipients.push(_to);
        unwrapAmounts.push(_amount);
        unwrapSenders.push(msg.sender);
        unwrapCount += 1;
    }

    /// @notice Number of recorded `unwrapAssets` entries (read helper).
    function unwrapAssetsLength() external view returns (uint256) {
        return unwrapAssets.length;
    }
}
