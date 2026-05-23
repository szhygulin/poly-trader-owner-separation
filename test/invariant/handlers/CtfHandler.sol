// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { PolymarketVault } from "../../../src/PolymarketVault.sol";
import { MockCtfCollateralAdapter } from "../../unit/mocks/MockCtfCollateralAdapter.sol";
import { MockERC20 } from "../../unit/mocks/MockERC20.sol";

/// @title CtfHandler
/// @notice Bounded actor surface for the `CtfValueConservationInvariant` fuzzer.
///         The handler is the ONLY contract registered via `targetContract` —
///         the fuzzer drives the vault exclusively through these two
///         trading-key actions, never directly.
///
///         V2 RETROFIT (WAVE B): the handler now operates on PMCT (the V2
///         trading collateral) and against the `MockCtfCollateralAdapter`
///         (the V2 adapter mock). The bound-and-prank pattern is unchanged.
///
/// @dev    Every action pranks the active trading key and exercises a real
///         CTF entrypoint (`splitPosition` / `mergePositions`) through the
///         configured `MockCtfCollateralAdapter`. Mirrors the structure of
///         `VaultHandler` / `WhitelistHandler`: bounded inputs, `vm`
///         pranking, a single seeded `conditionId`.
///
///         The handler bounds `amountSeed` so a split never exceeds the
///         vault's live PMCT balance and a merge never exceeds the vault's
///         live complete-set balance (for a binary market a complete set is
///         `min(YES, NO)` — built only by `split`, since both legs mint in
///         equal amounts). Keeping the fuzz sequence inside the reachable
///         state space means `fail_on_revert = false` does not mask a real
///         revert behind an unreachable input: a bounded split/merge here
///         only ever reverts on a genuine vault bug, not on an out-of-range
///         amount.
contract CtfHandler is Test {
    PolymarketVault internal immutable vault;
    MockERC20 internal immutable pmct;
    MockCtfCollateralAdapter internal immutable adapter;

    /// @notice The active trading key. Every handler action pranks this
    ///         address — the value-conservation property is proven against
    ///         the role that actually drives split/merge.
    address internal immutable tradingKey;

    /// @notice The single whitelisted binary-market condition the handler
    ///         splits and merges. Seeded by the invariant test's `setUp`.
    bytes32 internal immutable conditionId;

    /// @notice The mock's deterministic ERC-1155 position ids for the
    ///         binary market's two index sets (1 = YES, 2 = NO).
    uint256 internal immutable yesPositionId;
    uint256 internal immutable noPositionId;

    constructor(
        PolymarketVault vault_,
        MockERC20 pmct_,
        MockCtfCollateralAdapter adapter_,
        address tradingKey_,
        bytes32 conditionId_
    ) {
        vault = vault_;
        pmct = pmct_;
        adapter = adapter_;
        tradingKey = tradingKey_;
        conditionId = conditionId_;
        // Mirror MockCtfCollateralAdapter._positionId — keccak256(abi.encode(
        // conditionId, indexSet)); indexSet 1 = YES, 2 = NO.
        yesPositionId = uint256(keccak256(abi.encode(conditionId_, uint256(1))));
        noPositionId = uint256(keccak256(abi.encode(conditionId_, uint256(2))));
    }

    /// @notice The vault's current count of complete binary outcome-token
    ///         sets. A complete set is one YES + one NO. Because
    ///         `splitPosition` mints both legs in equal amounts and
    ///         `mergePositions` burns both in equal amounts, the two
    ///         balances stay equal — `min` is exact, not a lower bound.
    function _completeSets() internal view returns (uint256) {
        uint256 yes = adapter.balanceOf(address(vault), yesPositionId);
        uint256 no = adapter.balanceOf(address(vault), noPositionId);
        return yes < no ? yes : no;
    }

    /// @notice Trading-key `splitPosition` — converts PMCT into a complete
    ///         binary outcome-token set. Bounded so the split amount never
    ///         exceeds the vault's live PMCT balance; a zero bound returns
    ///         early (the entrypoint rejects a zero `amount` with
    ///         `ZeroAmount`).
    function split(uint256 amountSeed) external {
        uint256 vaultPmct = pmct.balanceOf(address(vault));
        if (vaultPmct == 0) return;
        uint256 amount = bound(amountSeed, 1, vaultPmct);
        vm.prank(tradingKey);
        vault.splitPosition(conditionId, amount);
    }

    /// @notice Trading-key `mergePositions` — converts a complete binary
    ///         outcome-token set back into PMCT, the exact inverse of
    ///         `split`. Bounded so the merge amount never exceeds the
    ///         vault's live complete-set balance; a zero bound returns early.
    function merge(uint256 amountSeed) external {
        uint256 sets = _completeSets();
        if (sets == 0) return;
        uint256 amount = bound(amountSeed, 1, sets);
        vm.prank(tradingKey);
        vault.mergePositions(conditionId, amount);
    }
}
