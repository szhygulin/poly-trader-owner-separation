---
phase: 02-market-whitelist
plan: 02
subsystem: testing
tags: [solidity, foundry, invariant, whitelist, polymarket, access-control, wthd-03]

# Dependency graph
requires:
  - phase: 02-market-whitelist
    provides: "addMarket / removeMarket onlyOwner whitelist surface and the isConditionWhitelisted / isTokenWhitelisted / marketOf query helpers from Plan 02-01"
  - phase: 01-foundation
    provides: "VaultAccessControl.t.sol WTHD-03 enumeration guard + test_NoTradingKeyEntrypoint; StdInvariant + handler pattern (VaultCustody.invariant.t.sol / VaultHandler.sol)"
provides:
  - "WTHD-03 external-mutator enumeration checklist extended with addMarket / removeMarket (both onlyOwner, non-generic)"
  - "test_NoTradingKeyEntrypoint extended: trading key reverts OwnableUnauthorizedAccount on addMarket and removeMarket"
  - "WhitelistInvariant suite: no non-owner call sequence mutates the whitelist set (seeded market stays whitelisted; absent market stays absent)"
  - "WhitelistHandler: bounded non-owner actor surface for the whitelist fuzzer"
affects: [03-ctf, 04-clob, 05-guardrails]

# Tech tracking
tech-stack:
  added: []
  patterns:
    - "Whitelist invariant: owner seeds one known market in setUp, registers ONLY a non-owner handler via targetContract, asserts a known-good market stays whitelisted AND a never-added market stays absent"
    - "Non-owner-only handler: every action pranks a _nonOwnerCaller and try/catch-wraps the vault call; no owner-driven mutator exposed so the protected state is only ever challenged by non-owner sequences"

key-files:
  created:
    - test/invariant/WhitelistInvariant.t.sol
    - test/invariant/handlers/WhitelistHandler.sol
  modified:
    - test/unit/VaultAccessControl.t.sol

key-decisions:
  - "Two invariants — invariant_SeededMarketStaysWhitelisted and invariant_AbsentMarketStaysAbsent — cover both mutation directions (removal of a present market, addition of an absent one) rather than one combined check"
  - "The WhitelistHandler exposes no owner-driven action: an owner mutator would change the set legitimately and would not test threat T2"

patterns-established:
  - "WTHD-03 enumeration guard stays current: every phase adding an entrypoint extends both the EXTERNAL-MUTATOR ENUMERATION table and test_NoTradingKeyEntrypoint"
  - "Whitelist invariant complements the unit guard: test_NoTradingKeyEntrypoint proves no direct mutator; WhitelistInvariant proves no call sequence reaches a mutation"

requirements-completed: [WHTL-03]

# Metrics
duration: 1 min
completed: 2026-05-22
---

# Phase 2 Plan 2: Market Whitelist Hardening Summary

**Hardened the WHTL-03 "trading key cannot influence the whitelist" guarantee — extended the load-bearing WTHD-03 enumeration guard with the `addMarket`/`removeMarket` selectors, and added a handler-based invariant proving no fuzzed sequence of 16384 non-owner calls ever mutates the whitelist set.**

## Performance

- **Duration:** 1 min
- **Started:** 2026-05-22T21:16:35Z
- **Completed:** 2026-05-22T21:17:57Z
- **Tasks:** 2
- **Files modified:** 3 (2 created, 1 modified)

## Accomplishments

- Extended the load-bearing WTHD-03 `EXTERNAL-MUTATOR ENUMERATION` checklist in `VaultAccessControl.t.sol` with two new rows — `addMarket(bytes32,uint256,uint256)` and `removeMarket(bytes32)`, both `onlyOwner` and non-generic — plus a self-documenting note that Phase 2 added the whitelist-admin pair. The file's own NatSpec mandates this update; the guard is now current.
- Extended `test_NoTradingKeyEntrypoint` to prank the trading key against `addMarket` and `removeMarket`, each asserting `OwnableUnauthorizedAccount(tradingKey)` — the trading key has zero direct path to mutate the whitelist (threat T2, enumeration proof).
- Added `WhitelistInvariant.t.sol` + `WhitelistHandler.sol`: a handler-based invariant proving — across `runs = 256` × `depth = 64` (16384 calls) randomized non-owner sequences — that the owner-seeded market stays whitelisted and a never-added market stays absent. No counterexample found (threat T2, sequence proof).
- Full offline `forge test` suite green: 32 tests across 6 suites, 0 failures.

## Task Commits

Each task was committed atomically:

1. **Task 1: Extend the WTHD-03 enumeration guard for the whitelist selectors** - `2d6d450` (test)
2. **Task 2: Add the whitelist invariant — no non-owner sequence mutates the set** - `dab18d8` (test)

**Plan metadata:** docs commit follows this SUMMARY.

## Files Created/Modified

- `test/unit/VaultAccessControl.t.sol` (modified) - Added `addMarket`/`removeMarket` rows to the `EXTERNAL-MUTATOR ENUMERATION` table (with a Phase 2 note); extended `test_NoTradingKeyEntrypoint` to prank `tradingKey` against both new whitelist selectors, each expecting `OwnableUnauthorizedAccount`. The end-of-test asset-balance assertions are unchanged.
- `test/invariant/WhitelistInvariant.t.sol` (created) - `WhitelistInvariant is StdInvariant, Test`. `setUp` constructs the vault, has the owner seed one known market (`SEED_CONDITION` / `SEED_YES` / `SEED_NO`), then registers ONLY the handler via `targetContract`. Two invariants: `invariant_SeededMarketStaysWhitelisted` (seeded market stays whitelisted) and `invariant_AbsentMarketStaysAbsent` (`ABSENT_CONDITION` / `ABSENT_YES`, never added, stay absent).
- `test/invariant/handlers/WhitelistHandler.sol` (created) - `WhitelistHandler is Test`. Holds an immutable `vault` + `owner`; a `_nonOwnerCaller(seed)` helper (copied from `VaultHandler`) maps a fuzzed seed to a deterministic non-owner, non-zero address. `tryAddMarket` / `tryRemoveMarket` prank a `_nonOwnerCaller` and `try/catch`-wrap the vault call. No owner-driven action is exposed — every action is a non-owner attempt.

## Decisions Made

- **Two separate invariants** (`invariant_SeededMarketStaysWhitelisted`, `invariant_AbsentMarketStaysAbsent`) rather than one combined assertion — they cover the two distinct mutation directions (a non-owner removing a present market vs. a non-owner adding an absent one). The plan's acceptance criteria expect exactly two `function invariant_` definitions.
- **`WhitelistHandler` exposes no owner-driven action** (threat-model `T-02-08`, accepted scope) — an owner mutator would legitimately change the whitelist set and would not test threat T2. Every handler action is a non-owner attempt, so the protected state is only ever challenged by non-owner sequences.

## Deviations from Plan

None - plan executed exactly as written.

The plan's two `<verify><automated>` blocks for Task 1 were specified as `forge test --match-test test_NoTradingKeyEntrypoint --match-test test_NoGenericCallSurface` — `forge test` rejects a repeated `--match-test` flag, so verification used the equivalent single regex `--match-test "test_NoTradingKeyEntrypoint|test_NoGenericCallSurface"`. Same two tests, same result; no behavior change, not a plan deviation.

## Issues Encountered

None.

## User Setup Required

None - no external service configuration required.

## Next Phase Readiness

- The WHTL-03 "trading key cannot influence the whitelist" guarantee is now proven two ways: by enumeration (`test_NoTradingKeyEntrypoint` — no direct mutator) and by fuzzing (`WhitelistInvariant` — no non-owner *sequence* reaches a mutation). The threat-T2 structural block is infallible against the trading key.
- The WTHD-03 enumeration guard is current — every external mutator the vault exposes through Phase 2 is listed with its gate. Phase 3 (CTF split/merge/redeem) and Phase 4 (CLOB) MUST extend both the `EXTERNAL-MUTATOR ENUMERATION` table and `test_NoTradingKeyEntrypoint` when they add `onlyTradingKey` entrypoints — the file's NatSpec mandates it.
- Phase 2 is complete (both plans executed); the whitelist surface and its test guards are ready for Phase 3 to consume.

## Verification Evidence

- `forge test --match-test "test_NoTradingKeyEntrypoint|test_NoGenericCallSurface"` — 2 passed, 0 failed.
- `forge test --match-contract WhitelistInvariant` — 2 passed (`invariant_SeededMarketStaysWhitelisted`, `invariant_AbsentMarketStaysAbsent`), runs: 256, calls: 16384, reverts: 0, 0 counterexamples.
- `forge test` (full offline suite) — 32 passed, 0 failed, 0 skipped across 6 suites.
- `grep -c "function invariant_" test/invariant/WhitelistInvariant.t.sol` returns `2`.
- `grep -n "vault.addMarket\|vault.removeMarket" test/unit/VaultAccessControl.t.sol` returns matches at lines 297 and 301 (inside `test_NoTradingKeyEntrypoint`); the enumeration table rows are at lines 202-203.

## Self-Check: PASSED

- `test/invariant/WhitelistInvariant.t.sol` exists on disk — FOUND.
- `test/invariant/handlers/WhitelistHandler.sol` exists on disk — FOUND.
- `test/unit/VaultAccessControl.t.sol` modified and on disk — FOUND.
- Commit `2d6d450` (Task 1) — FOUND in git log.
- Commit `dab18d8` (Task 2) — FOUND in git log.

---
*Phase: 02-market-whitelist*
*Completed: 2026-05-22*
