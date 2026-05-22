---
phase: 01-vault-skeleton-custody-withdrawal-access-control
plan: 03
subsystem: testing
tags: [solidity, foundry, openzeppelin, access-control, invariant-testing, fuzzing, erc1155]

# Dependency graph
requires:
  - phase: 01-01
    provides: PolymarketVault contract, MockERC20/MockERC1155 test fixtures
provides:
  - VaultAccessControlTest — unit suite for the two-role model, pause, two-step ownership, and the no-generic-call enumeration (ACCS-01..06, WTHD-03)
  - VaultCustodyInvariant — fuzzed custody invariant proving no non-owner sequence drains the vault (Phase 7 seed)
  - VaultHandler — bounded non-owner actor handler for the invariant fuzzer
  - Extensible WTHD-03 enumeration guard — inline external-mutator checklist later phases must update as trading entrypoints are added
affects: [03-ctf-split-merge-redeem, 04-clob-eip1271, 05-loss-guardrails, 07-audit-prep]

# Tech tracking
tech-stack:
  added: []
  patterns:
    - "Handler-based invariant testing: a bounded actor contract is the sole targetContract; the fuzzer never drives the vault directly"
    - "Non-owner caller bounding: handler maps every fuzzed seed to a deterministic non-owner, non-zero address so every action is a non-owner action"
    - "Ghost-variable accounting: handler tracks a deposited total the invariant compares the live vault balance against"
    - "Extensible enumeration guard: an inline external-mutator checklist + a trading-key-prank revert test that later phases extend as entrypoints are added"

key-files:
  created:
    - test/unit/VaultAccessControl.t.sol
    - test/invariant/VaultCustody.invariant.t.sol
    - test/invariant/handlers/VaultHandler.sol
  modified: []

key-decisions:
  - "The no-generic-call test (ACCS-06) is implemented as a runtime assertion (raw low-level call with an unknown selector returns success==false) plus an inline enumeration comment — Foundry has no ABI-introspection cheatcode, so this low-tech durable form was used per RESEARCH Open Question 2."
  - "VaultHandler derives every fuzzed caller from a keccak of the seed with the low bit forced set, then forces it off the owner address — so the invariant only ever exercises non-owner action sequences."
  - "The invariant asserts the vault balance equals (not just >=) the handler-tracked deposited total — the owner never withdraws in this suite, so the exact-equality floor is the strongest provable assertion."

patterns-established:
  - "Pattern: handler-based invariant — VaultHandler is the only targetContract; bounded try* functions wrap vault calls in try/catch so reverts do not abort the run."
  - "Pattern: extensible WTHD-03 guard — the inline external-mutator enumeration in test_NoGenericCallSurface and the trading-key-prank revert test in test_NoTradingKeyEntrypoint are updated by every later phase that adds a trading entrypoint."

requirements-completed: [WTHD-03, ACCS-01, ACCS-02, ACCS-03, ACCS-04, ACCS-05, ACCS-06]

# Metrics
duration: 2min
completed: 2026-05-22
---

# Phase 01 Plan 03: Vault Skeleton — Custody, Withdrawal, Access Control Summary

**Access-control unit suite (two-role model, emergency pause, two-step ownership, no-generic-call enumeration) plus a fuzzed custody invariant proving no non-owner action sequence can drain the vault — 14 offline tests green, the Phase 7 invariant suite seeded.**

## Performance

- **Duration:** ~2 min
- **Started:** 2026-05-22T20:47:45Z
- **Completed:** 2026-05-22T20:49:49Z
- **Tasks:** 3
- **Files modified:** 3 created

## Accomplishments

- Built `test/unit/VaultAccessControl.t.sol` — seven unit tests proving the two-role model offline: roles are distinct (ACCS-01), the owner can rotate (ACCS-02) and revoke (ACCS-03) the trading key, emergency pause gates trading actions only (ACCS-04 — owner withdrawal of both asset types succeeds while `paused() == true`), and two-step ownership transfer (ACCS-05) moves control only on the pending owner's `acceptOwnership()`.
- Implemented the load-bearing ACCS-06 / WTHD-03 properties: `test_NoGenericCallSurface` asserts a raw low-level call with an unknown selector returns `success == false` (no call-forwarding fallback) and carries an inline enumeration of every external mutator and its gate as the extensible WTHD-03 guard; `test_NoTradingKeyEntrypoint` pranks as the trading key against every asset-moving and admin function and asserts each reverts — the trading key has zero callable path to move assets.
- Built the custody invariant suite — `VaultHandler` (bounded non-owner actor surface) and `VaultCustodyInvariant` — proving `invariant_NonOwnerCannotDrainVault` across 256 runs × 64 depth (16384 calls, 0 reverts): no fuzzed non-owner action sequence reduces the vault balance below the deposited total. This seeds the Phase 7 invariant suite.
- Full offline suite green: `forge test` runs 14 tests across 4 suites, 0 failed; all three new files `forge fmt --check` clean.

## Task Commits

Each task was committed atomically:

1. **Task 1: Two-role, pause, and two-step ownership unit tests** - `e96d94e` (test)
2. **Task 2: No-generic-call enumeration test** - `34339c8` (test)
3. **Task 3: Custody invariant suite — no non-owner can move assets out** - `4d92401` (test)

**Plan metadata:** see final docs commit.

## Files Created/Modified

- `test/unit/VaultAccessControl.t.sol` - Seven unit tests for the two-role model, emergency pause, two-step ownership, the no-generic-call enumeration, and the no-trading-key-path assertion (ACCS-01..06, WTHD-03). Carries the extensible WTHD-03 enumeration guard as inline NatSpec.
- `test/invariant/handlers/VaultHandler.sol` - Bounded non-owner actor handler for the invariant fuzzer: deposit helpers with ghost accounting, and `try*` non-owner attempt functions wrapped in `try/catch` so reverts do not abort the run.
- `test/invariant/VaultCustody.invariant.t.sol` - Custody invariant suite registering only the handler via `targetContract`; `invariant_NonOwnerCannotDrainVault` asserts the vault ERC-20/ERC-1155 balance never drops below the handler-tracked deposited total.

## Decisions Made

- **No-generic-call test is a runtime assertion plus an inline enumeration** — Foundry has no ABI-introspection cheatcode, so ACCS-06 is proven by (a) raw low-level `call`s with unknown selectors that return `success == false` (no call-forwarding fallback) and (b) an inline external-mutator checklist documented as the extensible WTHD-03 guard. This is the low-tech durable form RESEARCH Open Question 2 resolved on.
- **Handler derives non-owner callers deterministically** — `VaultHandler._nonOwnerCaller` maps each fuzzed seed through `keccak256` with the low bit forced set (non-zero) and then forces the result off the owner address. Every handler action is therefore a non-owner action, which is exactly the space the invariant must cover.
- **Invariant asserts exact balance equality** — the owner never withdraws in this suite, so the strongest provable floor is `vault balance == handler.ghost_totalDeposited()`, not merely `>=`. Later phases that add owner-authorized withdrawals will relax this to a tracked floor.

## Deviations from Plan

### Auto-fixed Issues

**1. [Rule 3 - Blocking] Replaced an em-dash inside a Solidity string literal**

- **Found during:** Task 2 (No-generic-call enumeration test)
- **Issue:** A `vm.assertFalse` revert message string contained a Unicode em-dash (`—`). Solidity rejects non-ASCII characters in a plain `"..."` string literal — `forge build` failed with `Error (8936): Invalid character in string`.
- **Fix:** Replaced the em-dash with an ASCII hyphen in that one string literal. NatSpec comments retain em-dashes (valid there); only the string literal needed ASCII.
- **Files modified:** test/unit/VaultAccessControl.t.sol
- **Verification:** `forge build` succeeds; `forge fmt --check` clean; all 7 access-control tests pass.
- **Committed in:** `34339c8` (Task 2 commit)

---

**Total deviations:** 1 auto-fixed (1 blocking).
**Impact on plan:** Cosmetic ASCII swap in one revert-message string to satisfy the Solidity lexer. No behavior change, no scope creep.

## Issues Encountered

- The `foundry.toml` invariant profile already sets `runs = 256`, `depth = 64`, `fail_on_revert = false` (set in an earlier plan) — no config change was needed, matching the plan's stated expectation.

## TDD Gate Compliance

Plan 01-03 is `type: execute`, not `type: tdd`, and the phase config has `tdd_mode: false`. The plan ships test artifacts as its deliverable (it tests the contract built in plan 01-01) — no RED/GREEN gate sequence applies. All three tasks are `type="auto"` and were committed atomically as `test(...)` commits.

## Verification Evidence

- `forge build` — "Compiler run successful", no warnings on the three new files.
- `forge test --match-contract VaultAccessControlTest` — 7 passed, 0 failed (`test_RolesSeparate`, `test_RotateTradingKey`, `test_RevokeTradingKey`, `test_PauseGatesTradingOnly`, `test_TwoStepOwnership`, `test_NoGenericCallSurface`, `test_NoTradingKeyEntrypoint`).
- `forge test --match-contract VaultCustodyInvariant` — 1 passed, 0 failed: `invariant_NonOwnerCannotDrainVault` (runs: 256, calls: 16384, reverts: 0), no counterexample.
- `forge test` (full offline suite) — 14 passed, 0 failed across 4 test suites.
- `forge fmt --check` — clean on all three created files.
- `grep -c 'onlyTradingKey' src/PolymarketVault.sol` returns 1 — the modifier is defined, applied nowhere (re-stated in a test comment).

## Known Stubs

None. The `onlyTradingKey` modifier being applied to no function is the deliberate, plan-mandated Phase 1 boundary — `test_NoTradingKeyEntrypoint` documents that Phase 3+ adds trading entrypoints and must extend the test. That is a documented forward-extension point, not a stub.

## Next Phase Readiness

- ROADMAP Phase 1 success criteria 3 (no generic call / no trading-key path), 4 (pause gates trading only, owner withdrawal works while paused), and 5 (two-step ownership) are all proven offline.
- The custody invariant suite is the Phase 7 seed — `VaultHandler` is structured so later phases extend it with trading-key actions and tighten the floor with owner-authorized withdrawal accounting.
- The extensible WTHD-03 enumeration guard (inline checklist in `test_NoGenericCallSurface` + `test_NoTradingKeyEntrypoint`) is in place; every later phase adding a trading entrypoint must update both.
- No blockers.

## Self-Check: PASSED

All 3 created files verified present on disk. All 3 task commits (`e96d94e`, `34339c8`, `4d92401`) verified in git history.

---
*Phase: 01-vault-skeleton-custody-withdrawal-access-control*
*Completed: 2026-05-22*
