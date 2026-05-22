---
phase: 03-on-chain-ctf-actions
verified: 2026-05-23T00:00:00Z
status: passed
score: 12/12 must-haves verified
overrides_applied: 0
---

# Phase 3: On-Chain CTF Actions — Verification Report

**Phase Goal:** The trading key can convert collateral and outcome tokens through the Conditional Tokens Framework — split, merge, redeem — for whitelisted markets only, with all value remaining inside the vault.
**Verified:** 2026-05-23
**Status:** PASSED
**Re-verification:** No — initial verification

---

## Goal Achievement

### Observable Truths

| #  | Truth | Status | Evidence |
|----|-------|--------|----------|
| 1  | The vault can call split/merge/redeem against a typed CTF interface that compiles offline | VERIFIED | `src/interfaces/IConditionalTokens.sol` declares 5 functions; `forge build` clean |
| 2  | An offline mock CTF mints/burns ERC-1155 outcome tokens and transfers ERC-20 collateral, so split/merge/redeem are unit-provable without a Polygon fork | VERIFIED | `test/unit/mocks/MockConditionalTokens.sol` is ERC1155+IConditionalTokens; pulls collateral via `transferFrom`; burns/mints ERC-1155 positions |
| 3  | The mock can be put into a resolved or unresolved state by a test helper, so redeem-resolved and redeem-unresolved paths are both testable | VERIFIED | `resolve()` helper at line 115; `test_Redeem_UnresolvedReverts` and `test_Redeem_ResolvedReturnsCollateral` both pass |
| 4  | The trading key can split USDC into a complete set of binary outcome tokens for a whitelisted market — vault USDC decreases by amount, both outcome-token balances increase by amount | VERIFIED | `splitPosition` with `onlyTradingKey nonReentrant`; `test_Split_TradingKeyConvertsCollateral` PASS |
| 5  | The trading key can merge a complete set of outcome tokens back into USDC — the exact inverse of split; a split+merge round-trip leaves vault balances unchanged | VERIFIED | `mergePositions` with `onlyTradingKey nonReentrant`; `test_Merge_IsInverseOfSplit` PASS |
| 6  | The trading key OR the owner can redeem a resolved position for USDC; redeem of an unresolved condition reverts | VERIFIED | Dual-caller inline gate; `test_Redeem_OwnerMayCall`, `test_Redeem_ResolvedReturnsCollateral`, `test_Redeem_UnresolvedReverts` all PASS |
| 7  | Every CTF entrypoint reverts for a non-whitelisted conditionId | VERIFIED | `isConditionWhitelisted` checked in every entrypoint body before the external call; `test_Split_NonWhitelistedReverts`, `test_Merge_Gates`, `test_Redeem_Gates` all PASS |
| 8  | split/merge revert for a non-trading-key caller (owner included) and while paused; the trading-key redeem path is paused-blocked but the owner redeem path succeeds while paused | VERIFIED | `redeemPositions` applies `paused` check inside `if (msg.sender == tradingKey)` block; `test_Redeem_Gates` (owner-while-paused succeeds) PASS |
| 9  | After the owner configures both the CTF and collateral addresses, the vault holds a max USDC allowance scoped to exactly the configured CTF; reconfiguring the CTF zeroes the old CTF's allowance | VERIFIED | `setConditionalTokens` calls `forceApprove(oldCtf, 0)` then `forceApprove(newCtf, type(uint256).max)`; `test_Config_GrantsScopedAllowance` and `test_Config_ReapprovalZeroesOldCtf` PASS |
| 10 | Only the owner can set the integration addresses — the trading key has no allowance-granting or address-changing path | VERIFIED | Both setters are `onlyOwner`; `test_Config_NonOwnerReverts` PASS; `test_NoTradingKeyEntrypoint` asserts trading key reverts on both setters |
| 11 | WTHD-03 enumeration covers all 5 Phase 3 mutators and `test_NoTradingKeyEntrypoint` proves the three CTF entrypoints move no value to an external address | VERIFIED | All 5 rows appear in the NatSpec enumeration table; `test_NoTradingKeyEntrypoint` runs a real split+merge round trip and asserts attacker received nothing |
| 12 | No fuzzed trading-key sequence of split/merge reduces the vault's total economic value — value is only transformed, never extracted | VERIFIED | `invariant_VaultValueIsConserved` and `invariant_NoValueLeavesTheVault` run 256x64 fuzz sequences with 0 reverts; both PASS |

**Score:** 12/12 truths verified

---

### Required Artifacts

| Artifact | Expected | Status | Details |
|----------|----------|--------|---------|
| `src/interfaces/IConditionalTokens.sol` | Typed CTF interface — 5 functions | VERIFIED | 5 functions, `indexSets` named correctly, OZ import path correct |
| `test/unit/mocks/MockConditionalTokens.sol` | Offline ERC-1155 + ERC-20 mock | VERIFIED | `contract MockConditionalTokens is ERC1155, IConditionalTokens`; `transferFrom` required; `resolve()` helper present |
| `src/PolymarketVault.sol` | Split/merge/redeem entrypoints + setters; min 350 lines | VERIFIED | 464 lines; all 3 entrypoints + `_binaryPartition` + 2 owner setters present |
| `test/unit/VaultCtfActions.t.sol` | CTFA-01..03 unit suite | VERIFIED | `contract VaultCtfActionsTest is Test`; 19 test functions all PASS |
| `test/unit/VaultAccessControl.t.sol` | Extended WTHD-03 enumeration + `test_NoTradingKeyEntrypoint` | VERIFIED | All 5 Phase 3 mutators in enumeration table; round-trip asset-movement assertion present |
| `test/invariant/handlers/CtfHandler.sol` | Bounded split/merge handler | VERIFIED | `contract CtfHandler`; bounded `split` and `merge` actions pranking trading key |
| `test/invariant/CtfValueConservation.invariant.t.sol` | Value-conservation invariant | VERIFIED | 2 `invariant_` functions; `targetContract(address(handler))` registered |

---

### Key Link Verification

| From | To | Via | Status | Details |
|------|----|-----|--------|---------|
| `src/PolymarketVault.sol` | `conditionalTokens.splitPosition / mergePositions / redeemPositions` | External CTF call with `msg.sender == vault` | WIRED | Lines 366, 384, 417 |
| `src/PolymarketVault.sol` | `isConditionWhitelisted` | Whitelist gate, first statement of every CTF entrypoint body | WIRED | 3 occurrences in entrypoints; checked before external call |
| `src/PolymarketVault.sol` | `collateral.forceApprove(conditionalTokens, ...)` | Scoped allowance granted as side-effect of owner-only setter | WIRED | `forceApprove` count = 7 (zero-out + max-grant in setConditionalTokens + max-grant in setCollateral + NatSpec references) |
| `test/unit/mocks/MockConditionalTokens.sol` | `src/interfaces/IConditionalTokens.sol` | `is ERC1155, IConditionalTokens` | WIRED | Contract declaration confirmed |
| `test/invariant/CtfValueConservation.invariant.t.sol` | `test/invariant/handlers/CtfHandler.sol` | `targetContract(address(handler))` | WIRED | Line 108 of invariant file |

---

### Data-Flow Trace (Level 4)

| Artifact | Data Variable | Source | Produces Real Data | Status |
|----------|---------------|--------|--------------------|--------|
| `VaultCtfActions.t.sol` `test_Split_TradingKeyConvertsCollateral` | `usdc.balanceOf`, `ctf.balanceOf` | `MockERC20.mint` + `MockConditionalTokens.splitPosition` | Yes — real balance state changes asserted | FLOWING |
| `CtfValueConservation.invariant.t.sol` `_vaultTotalValue()` | `usdc.balanceOf`, `ctf.balanceOf` | `MockERC20.mint(VAULT_USDC)` + handler split/merge actions | Yes — live balances queried each invariant check | FLOWING |
| `redeemPositions` in vault | Collateral returned from CTF | `MockConditionalTokens.redeemPositions` → `collateralToken.transfer` | Yes — `usdcBefore + AMOUNT` asserted in `test_Redeem_ResolvedReturnsCollateral` | FLOWING |

---

### Behavioral Spot-Checks

| Behavior | Command | Result | Status |
|----------|---------|--------|--------|
| `forge build` clean | `forge build` | `Compiler run successful!` | PASS |
| All 54 tests pass | `forge test -v` | 54 passed, 0 failed, 0 skipped | PASS |
| IConditionalTokens has exactly 5 functions | `grep -c 'function '` | 5 | PASS |
| `redeemPositions` whitelist+pause bind trading-key only | Code read lines 409-418 | `if (msg.sender == tradingKey) { if (paused)... if (!isConditionWhitelisted...)... }` | PASS |

---

### Probe Execution

No conventional probe scripts found in `scripts/*/tests/probe-*.sh` for this phase. No probes declared in PLAN frontmatter. Step 7c: SKIPPED (no probes defined for this phase).

---

### Requirements Coverage

| Requirement | Source Plan | Description | Status | Evidence |
|-------------|------------|-------------|--------|----------|
| CTFA-01 | 03-01, 03-02, 03-03 | Trading key can split USDC into outcome tokens for whitelisted market | SATISFIED | `splitPosition` with `onlyTradingKey`; whitelist gate; 7 split tests PASS |
| CTFA-02 | 03-01, 03-02, 03-03 | Trading key can merge outcome tokens back into USDC | SATISFIED | `mergePositions` with `onlyTradingKey`; split+merge inverse verified; 4 merge tests PASS |
| CTFA-03 | 03-01, 03-02, 03-03 | Trading key OR owner can redeem resolved positions for USDC | SATISFIED | `redeemPositions` dual-caller gate; `test_Redeem_OwnerMayCall`, `test_Redeem_CallerGate`, `test_Redeem_Gates` PASS |

All three phase-3 requirements are satisfied. REQUIREMENTS.md traceability table marks all three as Complete.

---

### Note on IN-01 (Code-Review Finding)

The review (03-REVIEW.md IN-01) flagged that `redeemPositions` was whitelist-gated even for the owner, contradicting the "owner fund-recovery must always succeed" principle. This was fixed before submission: both the `paused` gate and the `isConditionWhitelisted` gate are now wrapped inside `if (msg.sender == tradingKey)`, leaving the owner's path fully unconstrained. The fix is implemented in `src/PolymarketVault.sol` lines 412-416 and is proven by `test_Redeem_OwnerMayRedeemDeWhitelistedMarket` (owner redeems from a de-whitelisted resolved market) and `test_Redeem_Gates` (owner redeem succeeds while paused). Both tests PASS.

---

### Anti-Patterns Found

| File | Line | Pattern | Severity | Impact |
|------|------|---------|----------|--------|
| None | — | — | — | — |

No `TBD`, `FIXME`, `XXX`, `placeholder`, or `TODO` markers found in any Phase 3 modified file. No stub implementations. No empty data sources. No integration test files created under `test/integration/`.

---

### Human Verification Required

None. All observable behaviors are mechanically verifiable via `forge test` and source inspection. No visual, real-time, or external-service behaviors are introduced in this phase.

---

### Gaps Summary

None. All 12 must-have truths are verified. The full offline test suite (54 tests / 8 suites) passes cleanly. The codebase matches the plan specification at all four verification levels: exists, substantive, wired, and data-flowing.

---

_Verified: 2026-05-23T00:00:00Z_
_Verifier: Claude (gsd-verifier)_
