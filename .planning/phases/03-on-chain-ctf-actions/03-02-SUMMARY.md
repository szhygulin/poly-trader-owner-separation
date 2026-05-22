---
phase: 03-on-chain-ctf-actions
plan: 02
subsystem: api
tags: [solidity, foundry, conditional-tokens, ctf, erc1155, erc20, safe-erc20, force-approve, access-control]

# Dependency graph
requires:
  - phase: 01-foundation
    provides: PolymarketVault with the unused onlyTradingKey modifier, paused flag, ERC1155Holder, ReentrancyGuard, SafeERC20
  - phase: 02-market-whitelist
    provides: isConditionWhitelisted query surface and the MarketNotWhitelisted error the CTF entrypoints gate on
  - phase: 03-on-chain-ctf-actions
    provides: IConditionalTokens interface and MockConditionalTokens (Plan 01) the entrypoints call and the suite drives
provides:
  - "PolymarketVault.setConditionalTokens / setCollateral — owner-only integration-address setters with a scoped, self-managed CTF allowance"
  - "PolymarketVault.splitPosition / mergePositions — trading-key-only, whitelist-gated, nonReentrant CTF conversions"
  - "PolymarketVault.redeemPositions — dual-caller (trading key OR owner) resolved-position redemption; trading-key path paused-blocked, owner path not"
  - "_binaryPartition() helper — the [1,2] index-set array for binary markets"
  - "test/unit/VaultCtfActions.t.sol — 17-test CTFA-01..03 + allowance-lifecycle unit suite"
affects: [phase-04 clob-order-validation, phase-05 loss-guardrails, phase-06 factory, phase-07 fork-integration-tests]

# Tech tracking
tech-stack:
  added: []
  patterns:
    - "Scoped self-managed ERC-20 allowance: the vault grants collateral->CTF max allowance only as a side effect of an owner-only setter; no trading-key approve path"
    - "Re-approval ordering: forceApprove(oldCtf, 0) BEFORE forceApprove(newCtf, max) so no stale allowance survives reconfiguration"
    - "Deferred-grant guard: a setter called while the other integration address is still address(0) grants no allowance — the grant fires when both are set"
    - "Dual-caller inline gate: redeemPositions uses an inline msg.sender check (trading key OR owner) instead of onlyTradingKey, which would hard-reject the owner"
    - "Selective pause: paused blocks the trading-key redeem path only; owner redeem succeeds while paused (fund-recovery is never blocked)"
    - "Dynamic-array partition helper: [1,2] built as new uint256[](2) — a fixed-size literal does not convert to uint256[] calldata"

key-files:
  created:
    - test/unit/VaultCtfActions.t.sol
  modified:
    - src/PolymarketVault.sol

key-decisions:
  - "Two separate setters (setConditionalTokens / setCollateral) over one combined setter — mirrors the granular setTradingKey precedent (03-RESEARCH Q1)"
  - "No redeem resolution pre-check — the CTF itself reverts on an unresolved condition; the vault stays thin (03-RESEARCH Q2)"
  - "Added a ZeroAmount guard on split/merge — prevents no-op gas waste and meaningless events (03-RESEARCH Q3, discretionary-recommended)"
  - "Reused the existing MarketNotWhitelisted error for the CTF whitelist gate — semantics identical, keeps the error surface minimal (03-RESEARCH Q4)"
  - "paused blocks the trading-key redeem path only; owner redeem succeeds while paused (03-RESEARCH Q5, consistent with the Phase 1 owner-recovery decision)"

patterns-established:
  - "Owner-only integration config with scoped allowance: addresses are owner-settable, the allowance is a side effect, the trading key has no allowance-granting or address-changing path"
  - "Value-preservation is structural: no CTF entrypoint takes a recipient — the CTF always mints/returns to msg.sender (the vault)"
  - "Checks-then-interactions on every CTF entrypoint: whitelist read on vault storage precedes the external CTF call; nonReentrant frames the ERC-1155 mint hook"

requirements-completed: [CTFA-01, CTFA-02, CTFA-03]

# Metrics
duration: 3min
completed: 2026-05-23
---

# Phase 3 Plan 02: On-Chain CTF Actions Summary

**The trading key's first three real entrypoints — `splitPosition`, `mergePositions`, `redeemPositions` — on `PolymarketVault`, plus owner-only integration-address setters that self-manage a scoped CTF allowance; every CTF action whitelist-gated and value-preserving, proven by a 17-test unit suite.**

## Performance

- **Duration:** 3 min
- **Started:** 2026-05-22T21:42:23Z
- **Completed:** 2026-05-22T21:45:29Z
- **Tasks:** 3
- **Files modified:** 2 (1 created, 1 modified)

## Accomplishments
- `setConditionalTokens` / `setCollateral` — owner-only integration-address setters that grant a max USDC allowance scoped to exactly the configured CTF via `SafeERC20.forceApprove`; reconfiguration zeroes the old CTF's allowance first. The trading key has no allowance-granting or address-changing path (threat T-03-T7 / T-03-T8 mitigated).
- `splitPosition` / `mergePositions` — trading-key-only (`onlyTradingKey`), `nonReentrant`, whitelist-gated, `ZeroAmount`-guarded; merge is the exact inverse of split (a split+merge round-trip leaves balances unchanged). No recipient parameter — value-preservation is structural (threat T-03-T1).
- `redeemPositions` — `nonReentrant` with an inline trading-key-OR-owner gate; `paused` blocks the trading-key path only, the owner redeem succeeds while paused (consistent with the Phase 1 owner fund-recovery decision). Whitelist-gated; the CTF reverts an unresolved-condition redeem.
- `_binaryPartition()` helper builds the `[1,2]` index-set array; `parentCollectionId` is `bytes32(0)` (top-level binary market).
- First application of the Phase 1 `onlyTradingKey` modifier and first consumer of the Phase 2 market whitelist on a trading path.
- `test/unit/VaultCtfActions.t.sol` — 17 tests covering CTFA-01..03 and the allowance lifecycle; full offline `forge test` green (50 tests, no Phase 1/2 regression); `forge build` and `forge fmt --check` clean.

## Task Commits

Each task was committed atomically (TDD: test scaffold → feat → feat):

1. **Task 1: Failing CTF unit suite scaffold (RED)** - `8484cce` (test)
2. **Task 2: Owner-only integration-address setters with scoped allowance** - `9d77b88` (feat)
3. **Task 3: split / merge / redeem entrypoints + full CTFA unit suite** - `b3a38e4` (feat)

**Plan metadata:** committed separately with STATE.md / ROADMAP.md / REQUIREMENTS.md.

## Files Created/Modified
- `src/PolymarketVault.sol` - Extended (442 lines): `conditionalTokens` / `collateral` storage; `ConditionalTokensSet` / `CollateralSet` / `PositionsSplit` / `PositionsMerged` / `PositionsRedeemed` events; `NotTradingKeyOrOwner` / `ZeroAmount` errors; `setConditionalTokens` / `setCollateral` owner-only setters; `splitPosition` / `mergePositions` / `redeemPositions` entrypoints; `_binaryPartition` helper.
- `test/unit/VaultCtfActions.t.sol` - New (399 lines): `VaultCtfActionsTest` — split/merge/redeem and integration-config/allowance unit suite covering every row of 03-VALIDATION.md's verification map (CTFA-01..03 plus three `test_Config_*` and a `test_Split_ZeroAmountReverts`).

## Decisions Made
- **Two separate setters** (`setConditionalTokens` / `setCollateral`) over one combined setter — mirrors the granular `setTradingKey` precedent; 03-RESEARCH Q1 explicitly allowed either.
- **No redeem resolution pre-check** — the CTF itself reverts (`require(payoutDenominator > 0)`) on an unresolved condition; a vault-side pre-check would only buy a cosmetic error message (03-RESEARCH Q2). The mock mirrors the canonical Gnosis revert string `"result for condition not received yet"`, asserted by `test_Redeem_UnresolvedReverts`.
- **Added a `ZeroAmount` guard** on `splitPosition` / `mergePositions` (03-RESEARCH Q3) — discretionary-but-recommended; prevents a no-op gas-wasting call that would emit a meaningless event. Covered by `test_Split_ZeroAmountReverts`.
- **Reused the existing `MarketNotWhitelisted` error** for the CTF whitelist gate (03-RESEARCH Q4) — semantics identical to its Phase 2 use, keeps the error surface minimal.
- **`paused` blocks the trading-key redeem path only** (03-RESEARCH Q5) — the inline gate checks `paused` only when `msg.sender == tradingKey`; an owner redeem succeeds while paused, consistent with the Phase 1 decision that pause never locks the owner out of fund recovery.

## Deviations from Plan

None - plan executed exactly as written.

The plan's Task 2 verify gate (`forge test --mt test_Config_`) requires the Task 1 RED test file to compile, and that file references `splitPosition` (a Task 3 surface). Because the RED scaffold deliberately spans Tasks 2 and 3, the Task 2 setters were committed as a self-contained atomic commit (`9d77b88`, contract compiles standalone — verified with `forge build src/PolymarketVault.sol`), and the `test_Config_*` tests pass at the end of Task 3 alongside the full suite. This is the intended TDD interleaving described in the plan's Task 1 action ("EXPECTED TO FAIL TO COMPILE ... until Task 2 and Task 3 land"), not a deviation.

## Issues Encountered
- `forge fmt` collapsed two `assertEq` calls onto single lines (under the 120-char limit) — applied the formatter's expected layout before each commit; `forge fmt --check` clean on both files.

## User Setup Required
None - no external service configuration required. All dependencies are pre-vendored `lib/` submodules; no `forge install` or network command was run.

## Next Phase Readiness
- The Phase 3 MVP slice is complete: the trading key can convert USDC into a binary outcome-token set, merge it back, and redeem resolved positions — all whitelist-gated, all value structurally confined to the vault.
- Phase 4 (CLOB order validation) can rely on the integration-address config surface (`conditionalTokens` / `collateral` setters) introduced here; Phase 6 / DEPL-02 completes integration config with the Exchange addresses.
- Optional follow-ups from 03-VALIDATION.md not in this plan's scope: extending `VaultAccessControl.t.sol`'s enumeration table + `test_NoTradingKeyEntrypoint`, and the optional `CtfValueConservation` invariant — these were not in Plan 02's `<tasks>` and remain available for a later plan or the phase verifier.
- No blockers.

## Threat Flags

None — no security-relevant surface was introduced beyond the plan's `<threat_model>`. All seven threat-register rows (T-03-T1/T2/T7/T8/T9/T5/SC) are mitigated as specified and covered by the unit suite.

## Self-Check: PASSED

- `test/unit/VaultCtfActions.t.sol` — FOUND
- `src/PolymarketVault.sol` — FOUND
- `.planning/phases/03-on-chain-ctf-actions/03-02-SUMMARY.md` — FOUND
- Commit `8484cce` (Task 1) — FOUND
- Commit `9d77b88` (Task 2) — FOUND
- Commit `b3a38e4` (Task 3) — FOUND

---
*Phase: 03-on-chain-ctf-actions*
*Completed: 2026-05-23*
