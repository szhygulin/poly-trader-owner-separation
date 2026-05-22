---
phase: 03-on-chain-ctf-actions
plan: 01
subsystem: testing
tags: [solidity, foundry, conditional-tokens, ctf, erc1155, erc20, mock, interface]

# Dependency graph
requires:
  - phase: 01-foundation
    provides: PolymarketVault with ERC1155Holder receiver hooks the mock's mint fires against
  - phase: 02-market-whitelist
    provides: isConditionWhitelisted query surface the CTF entrypoints (Plan 02) gate on
provides:
  - "src/interfaces/IConditionalTokens.sol — typed CTF interface (split/merge/redeem + payout views)"
  - "test/unit/mocks/MockConditionalTokens.sol — offline ERC-1155 + ERC-20 CTF mock with a resolve() test helper"
affects: [03-02 vault CTF entrypoints, 03-03 CTF unit suite, phase-07 fork integration tests]

# Tech tracking
tech-stack:
  added: []
  patterns:
    - "Project interface mirrors a cloned external contract: signatures copied verbatim, pragma + import path adapted to the project"
    - "Test-double mock extends the real ERC-1155 base so the consumer's receiver hooks are exercised offline"
    - "Deterministic mock position id: uint256(keccak256(abi.encode(conditionId, indexSet)))"

key-files:
  created:
    - src/interfaces/IConditionalTokens.sol
    - test/unit/mocks/MockConditionalTokens.sol
  modified: []

key-decisions:
  - "IConditionalTokens limited to 5 functions (split/merge/redeem + payoutNumerators/payoutDenominator); prepareCondition/reportPayouts and position-id derivation helpers omitted — not used by the vault, narrows attack surface"
  - "MockConditionalTokens extends OZ ERC1155 so split's mint fires the vault's inherited ERC1155Holder receiver hooks offline"
  - "Mock splitPosition pulls collateral via transferFrom — required so a vault allowance-bug regression cannot pass silently (threat T-03-01)"
  - "Mock redeemPositions mirrors the canonical Gnosis revert string 'result for condition not received yet' so the unresolved-redeem test can assert on it"

patterns-established:
  - "Cloned-interface adaptation: copy signatures verbatim, swap pragma to 0.8.24 and import path to the @openzeppelin project remapping"
  - "Offline CTF test double: ERC-1155 mint/burn paired with ERC-20 transfers, resolution state set by a test-only resolve() helper not in the interface"

requirements-completed: [CTFA-01, CTFA-02, CTFA-03]

# Metrics
duration: 4min
completed: 2026-05-23
---

# Phase 3 Plan 01: CTF Infrastructure (Interface + Mock) Summary

**Typed `IConditionalTokens` interface and an offline `MockConditionalTokens` (ERC-1155 + ERC-20 bookkeeping with a `resolve()` helper) — the Wave 0 infrastructure every Phase 3 CTF test and the vault extension depend on.**

## Performance

- **Duration:** 4 min
- **Started:** 2026-05-23T21:37:00Z
- **Completed:** 2026-05-23T21:41:00Z
- **Tasks:** 2
- **Files created:** 2

## Accomplishments
- `src/interfaces/IConditionalTokens.sol` — typed CTF interface declaring exactly the five functions the vault and mock need (`splitPosition`, `mergePositions`, `redeemPositions`, `payoutNumerators`, `payoutDenominator`), signatures copied verbatim from the cloned Polymarket reference, adapted to `pragma solidity 0.8.24` and the `@openzeppelin/contracts` project remapping.
- `test/unit/mocks/MockConditionalTokens.sol` — offline CTF mock implementing `IConditionalTokens` over ERC-1155 + ERC-20 bookkeeping. `splitPosition` pulls collateral via `transferFrom` (exercises the vault allowance), `mergePositions` burns positions and returns collateral, `redeemPositions` reverts on an unresolved condition and pays out at the resolved ratio. A test-only `resolve()` helper sets per-condition resolution state.
- `forge build` clean; `forge fmt --check` clean for both files; all 33 existing tests still green.

## Task Commits

Each task was committed atomically:

1. **Task 1: Define the project IConditionalTokens interface** - `ab08f31` (feat)
2. **Task 2: Build the offline MockConditionalTokens** - `c0e020c` (test)

**Plan metadata:** committed separately with STATE.md / ROADMAP.md.

## Files Created/Modified
- `src/interfaces/IConditionalTokens.sol` - Typed interface to the Gnosis CTF; the surface the vault (Plan 02) and the mock call split/merge/redeem through.
- `test/unit/mocks/MockConditionalTokens.sol` - Offline ERC-1155 + ERC-20 CTF test double implementing `IConditionalTokens`; blocks every CTFA unit test until it exists.

## Decisions Made
- **Interface scoped to 5 functions.** Per the plan and 03-RESEARCH § Standard Stack: the three action functions plus the two payout views. `prepareCondition` / `reportPayouts` / `getConditionId` / `getCollectionId` / `getPositionId` / `getOutcomeSlotCount` from the cloned reference are omitted — the vault never uses them this phase (on-chain position-id derivation is a deferred Phase 4 hardening per 03-CONTEXT § Deferred Ideas). Narrows the typed surface.
- **`supportsInterface` needed no override.** `ERC1155` and `IConditionalTokens` do not collide on `supportsInterface` (the interface declares none), so no override clause was required — `forge build` confirmed no unimplemented-function or override error.
- All other implementation choices followed the plan and the 03-RESEARCH § Code Examples reference verbatim.

## Deviations from Plan

None - plan executed exactly as written.

## Issues Encountered
None.

## User Setup Required
None - no external service configuration required.

## Next Phase Readiness
- Wave 0 infrastructure is complete: both `IConditionalTokens` and `MockConditionalTokens` exist, compile, and pass `forge fmt --check`.
- Plan 02 (vault CTF entrypoints) can now extend `PolymarketVault.sol` against the typed interface.
- Plan 03 (CTF unit suite) can now drive split/merge/redeem against the mock, including resolved and unresolved redeem paths via `resolve()`.
- No blockers.

## Self-Check: PASSED

- `src/interfaces/IConditionalTokens.sol` — FOUND
- `test/unit/mocks/MockConditionalTokens.sol` — FOUND
- `.planning/phases/03-on-chain-ctf-actions/03-01-SUMMARY.md` — FOUND
- Commit `ab08f31` (Task 1) — FOUND
- Commit `c0e020c` (Task 2) — FOUND

---
*Phase: 03-on-chain-ctf-actions*
*Completed: 2026-05-23*
