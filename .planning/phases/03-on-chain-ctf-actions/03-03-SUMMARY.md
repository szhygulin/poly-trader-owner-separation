---
phase: 03-on-chain-ctf-actions
plan: 03
subsystem: testing
tags: [solidity, foundry, invariant-testing, access-control, ctf, value-conservation, wthd-03]

# Dependency graph
requires:
  - phase: 03-on-chain-ctf-actions
    provides: "splitPosition / mergePositions / redeemPositions trading-key entrypoints and the setConditionalTokens / setCollateral owner setters (Plan 02)"
  - phase: 01-foundation
    provides: "VaultAccessControl.t.sol WTHD-03 enumeration guard, the VaultCustody invariant + handler pattern"
  - phase: 02-market-whitelist
    provides: "the WhitelistInvariant + handler conventions mirrored by CtfHandler"
provides:
  - "Extended WTHD-03 enumeration checklist + extended test_NoTradingKeyEntrypoint covering all five Phase 3 mutators"
  - "test_NoTradingKeyEntrypoint proof that the three CTF entrypoints are recipient-free — a real split+merge round trip leaves vault USDC unchanged and leaks nothing to attacker"
  - "CtfValueConservation invariant — vault total economic value (USDC + complete sets) is conserved exactly across 256x64 fuzzed trading-key split/merge sequences and never leaks to an EOA"
  - "CtfHandler — bounded trading-key split/merge actor surface for the value-conservation fuzz"
affects: [phase-04 clob-order-validation, phase-05 loss-guardrails, phase-07 fork-integration-tests]

# Tech tracking
tech-stack:
  added: []
  patterns:
    - "Authorized-entrypoint asset-movement test: where the actor IS authorized, the WTHD-03 sweep proves the value-preservation property (recipient-free round trip) instead of a revert"
    - "Reachable-state handler bounding: split clamps to live vault USDC, merge clamps to live complete-set count — keeps the fuzz sequence inside the reachable space so fail_on_revert=false does not mask a real revert"
    - "Exact value-conservation invariant: split mints / merge burns both binary legs in equal amounts, so USDC + min(YES,NO) is conserved exactly — assertEq, not a one-sided bound"

key-files:
  created:
    - test/invariant/handlers/CtfHandler.sol
    - test/invariant/CtfValueConservation.invariant.t.sol
  modified:
    - test/unit/VaultAccessControl.t.sol

key-decisions:
  - "Stated the NatSpec onlyTradingKey count as 5 — the literal `grep -c` line count (definition + two NatSpec mentions + two applications); redeemPositions uses an inline gate, noted explicitly so the count is not mistaken for an entrypoint tally"
  - "test_NoTradingKeyEntrypoint proves asset-movement (a real split+merge round trip), not a revert, for the three CTF entrypoints — the trading key IS authorized to call them, so a revert is not the right property; recipient-freedom is"
  - "CtfHandler exposes only split and merge — redeem needs a resolved condition and adds no new value-conservation surface (split mints / merge burns are the only value-transforming pair); kept the handler minimal"

patterns-established:
  - "WTHD-03 guard extension: every phase adding a trading entrypoint extends the inline enumeration table AND test_NoTradingKeyEntrypoint and re-syncs the grep -c count — Phase 3 closes this for its five mutators"
  - "Invariant suites complement unit tests: the unit test proves a single round trip, the invariant proves no sequence — same property, single-call vs sequential coverage"

requirements-completed: [CTFA-01, CTFA-02, CTFA-03]

# Metrics
duration: 4min
completed: 2026-05-23
---

# Phase 3 Plan 03: CTF Test Hardening Summary

**Closes Phase 3's two cross-cutting test obligations: the WTHD-03 external-mutator enumeration guard now lists all five Phase 3 mutators with `test_NoTradingKeyEntrypoint` proving the three CTF entrypoints move no value externally, and a new handler-driven value-conservation invariant proves no fuzzed trading-key split/merge sequence can change the vault's total economic value or leak it to an EOA.**

## Performance

- **Duration:** ~4 min
- **Tasks:** 2
- **Files modified:** 3 (2 created, 1 modified)

## Accomplishments

- **WTHD-03 enumeration guard extended** — the inline external-mutator table in `test_NoGenericCallSurface`'s NatSpec now carries five Phase 3 rows: `splitPosition` / `mergePositions` (`onlyTradingKey`), `redeemPositions` (`tradingKey-or-owner`), and `setConditionalTokens` / `setCollateral` (`onlyOwner`). A Phase 3 note records that none takes a recipient parameter, and the `grep -c 'onlyTradingKey'` count is re-synced to 5 (the live `src/PolymarketVault.sol` value). Pitfall 7's stale-checklist failure mode is closed for this phase.
- **`test_NoTradingKeyEntrypoint` extended** — the two owner-only setters revert `OwnableUnauthorizedAccount` for the trading key (threat T-03-T7: no trading-key allowance-hijack path). For the three CTF entrypoints — which the trading key IS authorized to call — the test now proves the ASSET-MOVEMENT property instead of a revert: a real `splitPosition` + `mergePositions` round trip through the configured `MockConditionalTokens` leaves the vault's USDC balance exactly unchanged, mints/burns the outcome tokens to/from the vault, and leaks nothing to `attacker`. An explicit comment records that all three CTF entrypoints are recipient-free.
- **`CtfHandler`** — a bounded trading-key actor surface mirroring `VaultHandler` / `WhitelistHandler`. Its `split` / `merge` actions clamp the fuzzed amount to the vault's live USDC balance / live complete-set count respectively, keeping the fuzz sequence inside the reachable state space so `fail_on_revert = false` cannot mask a genuine revert behind an out-of-range input.
- **`CtfValueConservation.invariant.t.sol`** — two invariants over 256×64 fuzzed sequences (16384 calls, 0 reverts each): `invariant_VaultValueIsConserved` asserts the vault's total economic value (`USDC + min(YES,NO)` complete sets) is conserved EXACTLY, and `invariant_NoValueLeavesTheVault` asserts the trading-key and attacker EOAs hold zero USDC and zero outcome tokens. Threats T-03-T1b (a fuzzed sequence extracting value) confirmed mitigated.
- Full offline `forge test` green — 52 tests, no Phase 1/2 regression; `forge build` and `forge fmt --check` clean on every touched file.

## Task Commits

Each task was committed atomically:

1. **Task 1: Extend the WTHD-03 enumeration guard with the five Phase 3 mutators** — `f837bb5` (test)
2. **Task 2: Value-conservation invariant — split/merge never extract vault value** — `36bc912` (feat)

**Plan metadata:** committed separately with STATE.md / ROADMAP.md / REQUIREMENTS.md.

## Files Created/Modified

- `test/unit/VaultAccessControl.t.sol` — Extended: imports `MockConditionalTokens`; `setUp` deploys it and owner-configures the CTF integration (whitelist one binary market, set collateral then CTF); the enumeration table gains five rows + a Phase 3 note + a re-synced `grep -c` count; `test_NoTradingKeyEntrypoint` gains the two setter reverts and a recipient-freedom split/merge round-trip proof.
- `test/invariant/handlers/CtfHandler.sol` — New: `contract CtfHandler` — bounded trading-key `split` / `merge` actor surface for the value-conservation fuzz.
- `test/invariant/CtfValueConservation.invariant.t.sol` — New: `contract CtfValueConservationInvariant` — `invariant_VaultValueIsConserved` and `invariant_NoValueLeavesTheVault` registered against the `CtfHandler`.

## Decisions Made

- **NatSpec `onlyTradingKey` count stated as 5** — the plan's acceptance criterion ties the NatSpec count to the literal `grep -c 'onlyTradingKey' src/PolymarketVault.sol` output (5: the modifier definition, two NatSpec mentions, two applications). The NatSpec explicitly notes `redeemPositions` uses an inline trading-key-OR-owner gate rather than the modifier, so the count is not misread as a trading-entrypoint tally.
- **CTF entrypoints proved by asset-movement, not revert** — the trading key is the authorized caller of `splitPosition` / `mergePositions` / `redeemPositions`, so a `vm.expectRevert` would be wrong. The test drives a real split+merge round trip and asserts value-preservation + no external recipient — the property the threat model (T-03-T1) actually requires.
- **`CtfHandler` exposes only `split` and `merge`** — `redeemPositions` requires a resolved condition and adds no new value-transforming surface (split mint / merge burn is the only value-transforming pair). Keeping the handler to the two value-transforming actions matches the invariant's economic-value measure exactly.

## Deviations from Plan

None — plan executed exactly as written. Both tasks' `<action>` and `<acceptance_criteria>` were followed verbatim; `forge fmt` applied the formatter's expected layout before each commit (one `assertEq` block re-wrapped by the formatter — `forge fmt --check` clean on every touched file).

## Issues Encountered

None.

## User Setup Required

None — no external service configuration required. All dependencies are pre-vendored `lib/` submodules; no `forge install` or network command was run. The new invariant suite runs fully offline under the default `forge test` profile.

## Next Phase Readiness

- Phase 3 is complete: the trading-key CTF entrypoints are covered by both the Plan 02 unit suite and this plan's extended WTHD-03 guard + value-conservation invariant. The trading key cannot extract value through the CTF path by any means — single-call or sequential.
- Phase 4 (CLOB order validation) adds the first EIP-1271 trading surface; when it does, the WTHD-03 enumeration table and `test_NoTradingKeyEntrypoint` must be extended again, and the `grep -c 'onlyTradingKey'` count re-synced — the pattern is now established for two phases.
- No blockers.

## Threat Flags

None — no security-relevant surface was introduced; this plan adds only test code. All three threat-register rows it owns (T-03-T1, T-03-T1b, T-03-WTHD3) are mitigated as specified.

## Self-Check: PASSED

- `test/unit/VaultAccessControl.t.sol` — FOUND
- `test/invariant/handlers/CtfHandler.sol` — FOUND
- `test/invariant/CtfValueConservation.invariant.t.sol` — FOUND
- Commit `f837bb5` (Task 1) — FOUND
- Commit `36bc912` (Task 2) — FOUND

---
*Phase: 03-on-chain-ctf-actions*
*Completed: 2026-05-23*
