// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title ICtfCollateralAdapter
/// @notice Narrow typed interface to the Polymarket V2 `CtfCollateralAdapter`
///         (https://github.com/Polymarket/ctf-exchange-v2). The adapter bridges
///         the V2 trading collateral (PMCT, `CollateralToken`) and the legacy
///         Gnosis Conditional Tokens Framework (CTF) so a holder of PMCT can
///         still split / merge / redeem standard Gnosis CTF outcome tokens
///         under V2.
///
///         The vault holds PMCT (Wave A retrofit) but the legacy Gnosis CTF
///         binary markets are still denominated in USDC.e. The adapter pulls
///         PMCT from the caller, unwraps to USDC.e internally, then calls the
///         legacy CTF's split / merge / redeem. On split the legacy CTF mints
///         standard Gnosis CTF ERC-1155 outcome tokens back to the caller; on
///         merge / redeem the adapter pulls those outcome tokens from the
///         caller, calls the legacy CTF, then re-wraps the resulting USDC.e
///         into PMCT and sends the PMCT back to the caller.
///
/// @dev    Source: `/tmp/poly-research/ctf-exchange-v2/src/adapters/CtfCollateralAdapter.sol`
///         lines 61-139. The vault only consumes the three trading-key
///         entrypoints below — the `ADMIN_ROLE` mutators (`addAdmin`,
///         `removeAdmin`) and the inherited `Pausable` / `ERC1155TokenReceiver`
///         surfaces are intentionally omitted from this thin interface; the
///         vault never administers the adapter.
///
///         The first two `(address, bytes32)` parameters on every function are
///         retained from the upstream `IConditionalTokens` shape for
///         interface compatibility only — the adapter ignores them and uses
///         its own immutable `USDCE` storage as the underlying collateral
///         and `bytes32(0)` as the parent collection id internally
///         (verified at CtfCollateralAdapter.sol:169-176 — `_splitPosition`
///         hard-codes `collateralToken: USDCE` and `parentCollectionId:
///         bytes32(0)`). Callers are expected to pass `address(0)` and
///         `bytes32(0)`.
///
///         The `partition` parameter on `splitPosition` / `mergePositions` is
///         likewise ignored — the adapter derives a fixed binary partition
///         `[1, 2]` internally via `CTFHelpers.partition()`
///         (CtfCollateralAdapter.sol:173, 186). Callers should pass an empty
///         `uint256[]` array. The vault's `_binaryPartition()` helper is no
///         longer load-bearing for the adapter path.
///
///         The `redeemPositions` entrypoint takes no `amount` — the adapter
///         derives the amount from the caller's outcome-token balances at
///         call time (CtfCollateralAdapter.sol:121-122). This matches the
///         Phase 3 `redeemPositions` semantic of "redeem the vault's entire
///         resolved balance".
interface ICtfCollateralAdapter {
    /// @dev Splits `_amount` of PMCT into a complete binary outcome-token set
    ///      for `_conditionId`. Pulls PMCT from `msg.sender` (the vault),
    ///      unwraps internally to USDC.e, splits on the legacy Gnosis CTF,
    ///      and `safeBatchTransferFrom`s the two outcome tokens back to
    ///      `msg.sender`. The first two and the fourth parameters are
    ///      interface-compatibility shims — the adapter uses USDCE /
    ///      bytes32(0) / [1,2] internally.
    ///      Source: CtfCollateralAdapter.sol:61.
    function splitPosition(
        address, /* unused — adapter uses USDCE internally */
        bytes32, /* unused — adapter uses bytes32(0) internally */
        bytes32 _conditionId,
        uint256[] calldata, /* unused — adapter uses [1,2] internally */
        uint256 _amount
    ) external;

    /// @dev Merges a complete binary outcome-token set back into PMCT for
    ///      `_conditionId`. Pulls the two outcome tokens from `msg.sender`
    ///      via `safeBatchTransferFrom`, merges on the legacy Gnosis CTF,
    ///      re-wraps the USDC.e proceeds into PMCT, and sends the PMCT back
    ///      to `msg.sender`. Inverse of `splitPosition`.
    ///      Source: CtfCollateralAdapter.sol:89.
    function mergePositions(
        address, /* unused */
        bytes32, /* unused */
        bytes32 _conditionId,
        uint256[] calldata, /* unused */
        uint256 _amount
    ) external;

    /// @dev Redeems the caller's entire resolved outcome-token balances for
    ///      `_conditionId` back into PMCT. Pulls the caller's outcome tokens,
    ///      redeems on the legacy Gnosis CTF, re-wraps the USDC.e payout to
    ///      PMCT, and sends the PMCT to `msg.sender`. Takes no `amount` —
    ///      the adapter reads the caller's outcome-token balance at call
    ///      time. Reverts inside the legacy CTF if the condition is not yet
    ///      resolved.
    ///      Source: CtfCollateralAdapter.sol:117.
    function redeemPositions(
        address, /* unused */
        bytes32, /* unused */
        bytes32 _conditionId,
        uint256[] calldata /* unused */
    ) external;
}
