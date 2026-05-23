// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title ICollateralOfframp
/// @notice Narrow typed interface to the Polymarket V2 `CollateralOfframp`
///         (https://github.com/Polymarket/ctf-exchange-v2). The vault calls
///         only `unwrap` to convert the V2 trading collateral, PMCT
///         (`CollateralToken`), back into an underlying asset (USDC.e on
///         Polygon). Permissionless on V2 — anyone holding PMCT may call.
/// @dev    Source: `/tmp/poly-research/ctf-exchange-v2/src/collateral/CollateralOfframp.sol`
///         line 50. The function pulls `_amount` PMCT from `msg.sender` and
///         transfers the equivalent `_asset` to `_to`. The vault calls with
///         `_to = address(this)` so the underlying lands back in the vault.
///         The offramp checks an `onlyUnpaused(_asset)` modifier; a paused
///         asset reverts. No return value.
interface ICollateralOfframp {
    /// @dev Unwraps `_amount` of PMCT into `_asset`, sending the `_asset` to
    ///      `_to`. Caller must have granted the offramp at least `_amount`
    ///      allowance on PMCT beforehand.
    function unwrap(address _asset, address _to, uint256 _amount) external;
}
