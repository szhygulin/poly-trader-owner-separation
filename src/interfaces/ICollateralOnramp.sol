// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title ICollateralOnramp
/// @notice Narrow typed interface to the Polymarket V2 `CollateralOnramp`
///         (https://github.com/Polymarket/ctf-exchange-v2). The vault calls
///         only `wrap` to convert an underlying asset (USDC.e on Polygon) into
///         the V2 trading collateral, PMCT (`CollateralToken`). Permissionless
///         on V2 — anyone holding the underlying may call.
/// @dev    Source: `/tmp/poly-research/ctf-exchange-v2/src/collateral/CollateralOnramp.sol`
///         line 50. The function pulls `_amount` of `_asset` from `msg.sender`
///         via `safeTransferFrom`, then mints the equivalent PMCT to `_to`.
///         The vault calls with `_to = address(this)` so PMCT lands back in
///         the vault. The onramp checks an `onlyUnpaused(_asset)` modifier;
///         a paused asset reverts. No return value.
interface ICollateralOnramp {
    /// @dev Wraps `_amount` of `_asset` into PMCT, sending the PMCT to `_to`.
    ///      Caller must have granted the onramp at least `_amount` allowance
    ///      on `_asset` beforehand.
    function wrap(address _asset, address _to, uint256 _amount) external;
}
