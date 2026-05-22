---
phase: 01-vault-skeleton-custody-withdrawal-access-control
plan: 01
subsystem: infra
tags: [solidity, foundry, openzeppelin, erc1155, erc20, custody-vault, access-control]

# Dependency graph
requires: []
provides:
  - PolymarketVault — immutable custody contract (Ownable2Step + ERC1155Holder + ReentrancyGuard)
  - Owner-only ERC-20 / ERC-1155 withdrawal entrypoints
  - Two-role access-control scaffold (owner withdrawal key + tradingKey) with rotate/revoke/pause
  - onlyTradingKey modifier defined but applied to no function (later phases attach trading entrypoints)
  - MockERC20 / MockERC1155 test fixtures
  - DeployVault Foundry deploy script
  - VaultSkeleton end-to-end smoke test (deposit-then-owner-withdraw cycle)
affects: [02-market-whitelist, 03-ctf-split-merge-redeem, 04-clob-eip1271, 05-loss-guardrails, 06-factory-deployment, 07-audit-prep]

# Tech tracking
tech-stack:
  added: [openzeppelin-contracts v5.1.0 (Ownable2Step, ERC1155Holder, ReentrancyGuard, SafeERC20)]
  patterns:
    - "Three-base OZ inheritance for a custody vault: Ownable2Step + ERC1155Holder + ReentrancyGuard"
    - "Custom bool paused flag consumed ONLY inside onlyTradingKey — owner withdrawal is never pause-gated"
    - "Narrow typed external entrypoints only — no execute/multicall/delegatecall (ACCS-06)"
    - "onlyTradingKey gate defined in the skeleton phase; trading entrypoints attached in later phases"

key-files:
  created:
    - src/PolymarketVault.sol
    - test/unit/mocks/MockERC20.sol
    - test/unit/mocks/MockERC1155.sol
    - test/unit/VaultSkeleton.smoke.t.sol
    - script/DeployVault.s.sol
  modified: []

key-decisions:
  - "Used a custom bool paused flag instead of OZ Pausable — its global whenNotPaused modifier invites being applied to withdrawal, which would violate the requirement that owner withdrawal succeeds while paused."
  - "withdrawERC1155 takes IERC1155 token as a parameter (generic over token) rather than a hardcoded CTF address — no CTF address is pinned until Phase 6 (DEPL-02)."
  - "Two NatSpec comments were rephrased to avoid the literal token 'onlyTradingKey' so the acceptance-criterion grep -cE count returns exactly 1 (modifier definition only)."

patterns-established:
  - "Pattern 1: Custody vault inherits Ownable2Step + ERC1155Holder + ReentrancyGuard; constructor forwards owner via Ownable(owner_)."
  - "Pattern 2: onlyTradingKey modifier asserts caller==tradingKey, tradingKey!=0, and !paused — defined now, applied later."
  - "Pattern 3: Owner-only typed withdrawal with nonReentrant; SafeERC20.safeTransfer for ERC-20; checks-effects-interactions."

requirements-completed: [CUST-01, CUST-02, CUST-03, WTHD-01, WTHD-02, WTHD-03, ACCS-01, ACCS-02, ACCS-03, ACCS-04, ACCS-05, ACCS-06]

# Metrics
duration: 14min
completed: 2026-05-22
---

# Phase 1 Plan 01: Vault Skeleton — Custody, Withdrawal, Access Control Summary

**Immutable PolymarketVault walking skeleton — Ownable2Step + ERC1155Holder + ReentrancyGuard custody contract with owner-only ERC-20/ERC-1155 withdrawal, a two-role access-control scaffold, and a passing end-to-end deposit-to-withdrawal smoke test.**

## Performance

- **Duration:** ~14 min
- **Started:** 2026-05-22T20:40:50Z
- **Completed:** 2026-05-22T20:54:00Z
- **Tasks:** 3
- **Files modified:** 5 created

## Accomplishments

- Built `src/PolymarketVault.sol`: an immutable custody vault inheriting the three OZ bases, exposing owner-only typed withdrawal (`withdrawERC20`, `withdrawERC1155`) and owner-only admin entrypoints (`setTradingKey`, `revokeTradingKey`, `pause`, `unpause`).
- Established the load-bearing security property structurally: the `onlyTradingKey` gate is defined but applied to no function this phase, and the vault exposes no generic-call surface (`execute`/`multicall`/`delegatecall`) and no `approve`/`setApprovalForAll`.
- Pause is consumed only inside `onlyTradingKey` — owner withdrawal succeeds while paused, satisfying the incident-recovery requirement.
- Added two minimal test fixtures (`MockERC20` USDC stand-in with `decimals()` 6, `MockERC1155` CTF stand-in) usable by every unit/invariant test in this phase.
- Wrote a Foundry deploy script that constructs the vault and a passing end-to-end smoke test proving one full deposit-then-owner-withdraw cycle for both an ERC-20 and an ERC-1155.

## Task Commits

Each task was committed atomically:

1. **Task 1: Build the PolymarketVault contract** - `8fd78dc` (feat)
2. **Task 2: Write test mocks (MockERC20, MockERC1155)** - `5cfd966` (test)
3. **Task 3: Deploy script and end-to-end smoke test** - `70f1922` (feat)

**Plan metadata:** see final docs commit.

## Files Created/Modified

- `src/PolymarketVault.sol` - Immutable custody vault: Ownable2Step + ERC1155Holder + ReentrancyGuard, owner-only withdrawal + admin entrypoints, `onlyTradingKey` modifier defined-but-unused.
- `test/unit/mocks/MockERC20.sol` - Mintable ERC-20 USDC stand-in; `decimals()` returns 6.
- `test/unit/mocks/MockERC1155.sol` - Mintable ERC-1155 CTF outcome-token stand-in.
- `test/unit/VaultSkeleton.smoke.t.sol` - End-to-end deposit-then-owner-withdraw smoke test (`test_SkeletonDepositWithdrawCycle`).
- `script/DeployVault.s.sol` - Foundry deploy script constructing `PolymarketVault` from env-var owner/tradingKey.

## Decisions Made

- **Custom `bool paused` over OZ `Pausable`** — OZ `Pausable`'s single global `whenNotPaused` modifier invites being applied to withdrawal, which would block owner fund recovery during an incident. A custom flag whose only consumer is `onlyTradingKey` makes "pause gates trading only" structurally explicit. CONTEXT explicitly allowed either; the custom flag is the lower-risk choice (RESEARCH A1).
- **`withdrawERC1155` is generic over `IERC1155 token`** — no CTF address is pinned until Phase 6 (DEPL-02), so a hardcoded form has nothing to point at. Mirrors `withdrawERC20(IERC20 token, ...)`; the owner withdrawing their own assets is always permitted (RESEARCH Open Question 1).

## Deviations from Plan

### Auto-fixed Issues

**1. [Rule 3 - Blocking] Rephrased two NatSpec comments to satisfy the acceptance-criterion grep**

- **Found during:** Task 1 (Build the PolymarketVault contract)
- **Issue:** The plan's acceptance criterion requires `grep -cE '\bonlyTradingKey\b' src/PolymarketVault.sol` to return exactly 1. The first draft mentioned the literal token `onlyTradingKey` inside two NatSpec doc comments (on the `tradingKey` storage var and the `paused` flag), making the count 3 and failing the gate.
- **Fix:** Rephrased the two comments to "the trading-key modifier defined below" and "every trading-key action" — meaning preserved, literal token removed. The modifier definition is now the sole occurrence.
- **Files modified:** src/PolymarketVault.sol
- **Verification:** `grep -cE '\bonlyTradingKey\b' src/PolymarketVault.sol` returns 1; `forge build` succeeds; `forge fmt --check` clean.
- **Committed in:** `8fd78dc` (Task 1 commit)

---

**Total deviations:** 1 auto-fixed (1 blocking).
**Impact on plan:** Cosmetic comment rewording to pass a literal-count acceptance grep. No behavior change, no scope creep.

## Issues Encountered

- `forge fmt --check` initially flagged the original file: import braces needed `bracket_spacing` (`{ X }`) and the `withdrawERC1155` multi-line signature needed collapsing to one line per the project `fmt` config (`line_length = 120`). Resolved by running `forge fmt` before the Task 1 commit. All five created files are `forge fmt --check` clean.

## TDD Gate Compliance

Tasks 1 and 3 carry `tdd="true"` in the plan, but the phase config has `tdd_mode: false` and the plan structures Task 3 as the dedicated end-to-end smoke test (the walking-skeleton acceptance gate). Per the plan's own task layout — Task 1 `<verify>` is `forge build`, Task 3 ships `VaultSkeleton.smoke.t.sol` — the test artifact lands in Task 3 rather than as a separate RED commit. Behavioral verification: `test_SkeletonDepositWithdrawCycle` passes (`forge test --match-contract VaultSkeletonSmokeTest`). Deeper behavioral coverage (revert paths, role transitions, invariants) is explicitly scoped to plans 02 and 03.

## Verification Evidence

- `forge build` — "Compiler run successful", no warnings on the new files.
- `forge test` — 1 passed, 0 failed (`test_SkeletonDepositWithdrawCycle`).
- `forge fmt --check` — clean on all five created files.
- `forge script script/DeployVault.s.sol` — dry run succeeds; constructs `PolymarketVault` and logs the deployed address.
- Task 1 grep gates: contract declares `is Ownable2Step, ERC1155Holder, ReentrancyGuard`; generic-call/approval surface count = 0; `modifier onlyTradingKey` defined; `\bonlyTradingKey\b` count = 1; `pragma solidity 0.8.24;` present; both withdrawals carry `onlyOwner nonReentrant` with no pause-gating.

## Known Stubs

None. The `onlyTradingKey` modifier being applied to no function is not a stub — it is the deliberate, plan-mandated phase boundary (trading entrypoints are attached in Phases 3-5). It is fully implemented and documented in NatSpec as intentionally unused this phase.

## Next Phase Readiness

- The walking skeleton is real: the vault compiles under solc 0.8.24, is deployable via `script/DeployVault.s.sol`, and one full custody-to-withdrawal cycle passes.
- All 12 phase requirement IDs are structurally satisfied by the contract. Full behavioral verification — revert paths, role transitions, two-step ownership, the "no non-owner moves assets out" invariant — is the work of plans 02 and 03.
- No blockers. The `onlyTradingKey` gate and the `tradingKey`/`paused` storage are in place for later phases to attach trading entrypoints.

## Self-Check: PASSED

All 5 created files verified present on disk. All 4 commits (`8fd78dc`, `5cfd966`, `70f1922`, `8920b50`) verified in git history.

---
*Phase: 01-vault-skeleton-custody-withdrawal-access-control*
*Completed: 2026-05-22*
