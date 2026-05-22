// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title IConditionalTokens
/// @notice Thin typed interface to the Gnosis Conditional Tokens Framework (CTF):
///         https://github.com/gnosis/conditional-tokens-contracts. The vault
///         calls split / merge / redeem through this surface; the two payout
///         views let the redeem path optionally pre-check resolution state.
/// @dev    Signatures copied verbatim from the cloned Polymarket reference
///         (ctf-exchange `IConditionalTokens.sol`). Limited to the five
///         functions the vault uses — `prepareCondition` / `reportPayouts` and
///         the position-id derivation helpers are intentionally omitted (the
///         vault never reports payouts, and on-chain position-id derivation is
///         a deferred Phase 4 hardening).
interface IConditionalTokens {
    /// @dev Splits `amount` of collateral (or parent-position stake) into a
    ///      complete set of outcome positions for `conditionId`. When splitting
    ///      from collateral the CTF pulls `amount` collateral from the caller.
    function splitPosition(
        IERC20 collateralToken,
        bytes32 parentCollectionId,
        bytes32 conditionId,
        uint256[] calldata partition,
        uint256 amount
    ) external;

    /// @dev Merges a complete set of CTF outcome tokens back into the underlying
    ///      collateral, the exact inverse of `splitPosition`.
    function mergePositions(
        IERC20 collateralToken,
        bytes32 parentCollectionId,
        bytes32 conditionId,
        uint256[] calldata partition,
        uint256 amount
    ) external;

    /// @dev Redeems the caller's resolved outcome positions for `conditionId`
    ///      back into collateral. Burns the caller's entire balance of each
    ///      index set; reverts if the condition is not yet resolved.
    function redeemPositions(
        IERC20 collateralToken,
        bytes32 parentCollectionId,
        bytes32 conditionId,
        uint256[] calldata indexSets
    ) external;

    /// @dev Per-outcome-slot payout numerator for a resolved condition.
    function payoutNumerators(bytes32 conditionId, uint256 index) external view returns (uint256);

    /// @dev Payout denominator for a condition; zero until the oracle reports.
    function payoutDenominator(bytes32 conditionId) external view returns (uint256);
}
