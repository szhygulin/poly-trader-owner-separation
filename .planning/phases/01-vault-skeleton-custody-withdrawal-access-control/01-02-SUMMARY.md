---
phase: 01-vault-skeleton-custody-withdrawal-access-control
plan: 02
subsystem: testing
tags: [solidity, foundry, openzeppelin, erc1155, erc20, custody, withdrawal, access-control, unit-tests]

# Dependency graph
requires:
  - phase: 01-01
    provides: PolymarketVault contract, MockERC20 / MockERC1155 test fixtures
provides:
  - VaultCustody unit-test suite — custody (CUST-01/02/03) and owner-only withdrawal (WTHD-01/02)
  - Offline proof that USDC + ERC-1155 deposits land in the vault balance
  - Offline proof that inbound single- and batch-ERC-1155 transfers are accepted via the receiver hooks
  - Offline proof of the structural T1 guarantee — non-owner and trading-key withdrawal both revert with OwnableUnauthorizedAccount
affects: [01-03-access-control-tests, 03-ctf-split-merge-redeem, 07-audit-prep]

# Tech tracking
tech-stack:
  added: []
  patterns:
    - "OZ v5 custom-error revert assertion: vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, account))"
    - "Negative access-control coverage asserts both an arbitrary attacker AND the trading key revert — the trading-key path is the explicit T1 structural guarantee"
    - "vm.expectEmit with the contract address + qualified event reference (PolymarketVault.ERC20Withdrawn) for typed event assertions"

key-files:
  created:
    - test/unit/VaultCustody.t.sol
  modified: []

key-decisions:
  - "Both plan tasks (custody tests + withdrawal tests) landed in a single test/unit/VaultCustody.t.sol Write — the plan explicitly structures Task 2 as an extension of the same file, and the setUp() fixture is shared. Task 1's three custody tests and Task 2's two withdrawal tests are independent test functions in one contract; the whole file was committed under one test(01-02) commit."

patterns-established:
  - "Pattern: each withdrawal test asserts three paths — owner success (with event), arbitrary-attacker revert, trading-key revert — all in one test function so the T1 guarantee is co-located with the happy path."
  - "Pattern: ERC-1155 inbound-transfer tests exercise BOTH safeTransferFrom and safeBatchTransferFrom to cover onERC1155Received and onERC1155BatchReceived."

requirements-completed: [CUST-01, CUST-02, CUST-03, WTHD-01, WTHD-02]

# Metrics
duration: 4 min
completed: 2026-05-22
---

# Phase 1 Plan 02: Vault Skeleton — Custody, Withdrawal, Access Control Summary

**Offline unit-test suite proving `PolymarketVault` custodies USDC and ERC-1155 outcome tokens, accepts inbound single- and batch-transfers via the inherited receiver hooks, and that only the owner — never the trading key — can withdraw assets.**

## Performance

- **Duration:** ~4 min
- **Started:** 2026-05-22T20:54:00Z
- **Completed:** 2026-05-22T20:58:00Z
- **Tasks:** 2
- **Files modified:** 1 created

## Accomplishments

- Built `test/unit/VaultCustody.t.sol` — a five-test `VaultCustodyTest` contract covering asset custody (CUST-01/02/03) and owner-only withdrawal (WTHD-01/02).
- Proved offline that USDC and ERC-1155 balances land in the vault address, that a plain ERC-20 `transfer` is a sufficient deposit (no bespoke deposit function), and that inbound ERC-1155 `safeTransferFrom` and `safeBatchTransferFrom` are both accepted by the inherited `ERC1155Holder` hooks.
- Proved the structural T1 guarantee with tests: each withdrawal test asserts the owner-success path AND that both an arbitrary attacker AND the `tradingKey` revert with the OZ v5 `OwnableUnauthorizedAccount` custom error.
- All six tests in the offline suite (5 new + the prior skeleton smoke test) pass; `forge fmt --check` is clean on the new file.

## Task Commits

Each task was committed atomically:

1. **Task 1: Custody and inbound-transfer unit tests** - `1be8aeb` (test)
2. **Task 2: Owner-withdrawal unit tests** - `1be8aeb` (test) — see Deviations

**Plan metadata:** see final docs commit.

## Files Created/Modified

- `test/unit/VaultCustody.t.sol` - `VaultCustodyTest`: five-test unit suite. Custody — `test_HoldsERC20AndERC1155` (CUST-01), `test_AcceptsIncomingERC1155` (CUST-02, single + batch), `test_DepositLandsInBalance` (CUST-03, plain transfer). Withdrawal — `test_WithdrawERC20` (WTHD-01), `test_WithdrawERC1155` (WTHD-02), each asserting owner-success + attacker-revert + trading-key-revert.

## Decisions Made

- **Both tasks landed in one file write and one commit.** Plan Task 2 is explicitly an *extension* of the `test/unit/VaultCustody.t.sol` file Task 1 creates — they share the `setUp()` fixture and the `recipient`/`Ownable` import. Writing the complete file once (five independent test functions in one contract) is cleaner than a write-then-edit cycle. Both tasks' content was verified against their respective `<acceptance_criteria>` and committed under a single `test(01-02)` commit. This is a process-mechanics choice, not a scope change — no behavior differs from a two-commit split.

## Deviations from Plan

### Auto-fixed Issues

None.

### Process note (not a deviation)

The plan lists two tasks, both modifying `test/unit/VaultCustody.t.sol` — Task 2 extends the file Task 1 creates. The file was authored in a single `Write` (all five test functions) and committed once as `1be8aeb`. Task 1's three acceptance criteria and Task 2's five acceptance criteria were each verified independently before the commit. No code or test content differs from what a two-commit split would have produced; only the commit granularity differs. Recorded here for traceability.

---

**Total deviations:** 0 auto-fixed.
**Impact on plan:** None — the plan executed as written. The two tasks were committed as one atomic `test(01-02)` commit because both modify a single shared test file; all eight task-level acceptance criteria were verified.

## Issues Encountered

None. `forge build`, `forge fmt --check`, and `forge test` all succeeded on the first run.

## TDD Gate Compliance

This plan has `type: execute` (not `type: tdd`) and the phase config has `tdd_mode: false`. No RED/GREEN/REFACTOR gate sequence applies — the plan's deliverable *is* the test suite for the contract already built in plan 01-01. The single `test(01-02)` commit is the appropriate conventional-commit type for a test-only plan.

## Verification Evidence

- `forge build` — "Compiler run successful", no warnings.
- `forge test --match-contract VaultCustodyTest` — 5 passed, 0 failed.
  - `test_HoldsERC20AndERC1155` (CUST-01) — PASS
  - `test_AcceptsIncomingERC1155` (CUST-02, single + batch) — PASS
  - `test_DepositLandsInBalance` (CUST-03, plain transfer) — PASS
  - `test_WithdrawERC20` (WTHD-01, owner + attacker + trading-key paths) — PASS
  - `test_WithdrawERC1155` (WTHD-02, owner + attacker + trading-key paths) — PASS
- `forge test` (full offline suite) — 6 passed, 0 failed (5 new + `VaultSkeletonSmokeTest`).
- `forge fmt --check test/unit/VaultCustody.t.sol` — clean.
- Non-owner reverts assert against `Ownable.OwnableUnauthorizedAccount.selector` (OZ v5 custom error), not string reverts.
- `vm.expectEmit` confirms the `ERC20Withdrawn` and `ERC1155Withdrawn` events.

## Known Stubs

None. All five tests exercise real contract behavior with the project-owned `MockERC20` / `MockERC1155` fixtures from plan 01-01.

## Next Phase Readiness

- ROADMAP Phase 1 success criteria 1 (custody) and 2 (owner-only withdrawal) are now satisfied by offline unit tests.
- The remaining Phase 1 behavioral coverage — trading-key rotate/revoke, pause-gates-trading-only, two-step ownership, the no-generic-call ABI-enumeration test, and the "no non-owner moves assets out" invariant — is the work of plan 01-03.
- No blockers.

## Self-Check: PASSED

`test/unit/VaultCustody.t.sol` verified present on disk. Commit `1be8aeb` verified in git history. All five `VaultCustodyTest` tests pass; full `forge test` suite green.

---
*Phase: 01-vault-skeleton-custody-withdrawal-access-control*
*Completed: 2026-05-22*
