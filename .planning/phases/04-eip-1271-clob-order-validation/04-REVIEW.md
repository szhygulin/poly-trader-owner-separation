---
status: issues_found
phase: 04-eip-1271-clob-order-validation
review_scope: V2-retrofit-Phases-1+3+4
commits_reviewed: 6b5d233..3199431
findings_total: 9
findings_blocking: 0
findings_high: 0
findings_medium: 3
findings_low: 4
findings_info: 2
created: 2026-05-23T06:17:35Z
---

# Phase 4 V2 Retrofit — Adversarial Code Review

**Reviewed:** 2026-05-23T06:17:35Z
**Reviewer:** Claude (gsd-code-reviewer, adversarial)
**Scope:** Waves A/B/C of the V2 retrofit as of HEAD = `3199431`

## Summary

The V2 retrofit is structurally sound. The load-bearing properties — staticcall-safe `isValidSignature`, V2 hash parity (verified empirically by the orchestrator's fork test), asymmetric pause gating, revoke-then-grant in `setExchange`/`setCtfAdapter`/`setCollateralOnramp`/`setCollateralOfframp`, owner-only `wrap`/`unwrap` with `address(this)` as recipient, deleted-step-7 documentation, foundry profile isolation — all hold. The structural withdrawal-key guarantee is intact: every new mutator in Waves A/B/C is either owner-only or (for `pauseUserOnExchange`) metadata-only on the Exchange side with no recipient parameter. The 9-step `isValidSignature` flow's deleted step 7 is cleanly documented and `address(this)` is not referenced anywhere in `OrderHashLib`.

Findings are concentrated on **invariant drift in the new `setPmct` mutator** (which does NOT follow the revoke-then-grant pattern that the same wave's other setters established), a small handful of stale-allowance edge cases reachable only via owner mis-sequencing, and one code-quality regression where `ECDSA.recover` can revert out of `isValidSignature` instead of returning `bytes4(0)` cleanly. No BLOCKING or HIGH findings; no security defect. Recommend marking the phase complete; the three MEDIUM findings are reasonable carry-forward candidates for a single hardening commit.

## Findings

| Severity | Location | Issue | Recommendation |
|----------|----------|-------|----------------|
| MEDIUM | `src/PolymarketVault.sol:547-551` | `setPmct` does NOT follow the revoke-then-grant precedent the same wave's other setters established (`setExchange` line 502, `setCollateralOnramp` line 567, `setCollateralOfframp` line 592, `setCtfAdapter` line 634 all revoke OLD allowances first). If the owner calls `setPmct(newPmct)` while `exchange`, `ctfAdapter`, or `collateralOfframp` are configured, the OLD PMCT keeps a `type(uint256).max` allowance to each of those spenders. Any PMCT-balance the vault still holds in the OLD PMCT is drainable by the spender; conversely the NEW PMCT has NO allowance grants until each downstream setter is re-invoked. Practical impact is low (PMCT is a canonical Polygon-mainnet address unlikely to rotate), but it's a documented-pattern drift that contradicts the file's own design discipline. | Either (a) zero the OLD PMCT's allowance to `exchange`, `ctfAdapter`, `collateralOfframp` before storage write AND grant the NEW PMCT the same approvals, OR (b) document explicitly in the NatSpec that `setPmct` is a one-shot initialization-only setter and any later rotation requires zeroing all four downstream integrations to `address(0)` first via their own setters, then re-wiring. (a) is the safer fix and matches the file's existing pattern. |
| MEDIUM | `src/PolymarketVault.sol:502, 547` | Asymmetric invariant maintenance: `setExchange` ENFORCES `pmct != address(0)` (line 508) so the vault can't reach a state where `exchange != 0 && pmct == 0` via `setExchange`. But `setPmct(address(0))` can ALSO produce that exact state — `setPmct` does not check whether downstream consumers (`exchange`, `ctfAdapter`, `collateralOfframp`) are still configured. If the owner mis-sequences, the vault enters `pmct == 0 && exchange != 0 && ctfAdapter != 0`, after which `splitPosition` line 731 (`IERC20(pmct).balanceOf(address(this))`) reverts with an opaque "call to zero-code address" rather than a typed `PmctNotSet`. The `PmctNotSet` invariant is one-way only. | Add `if (newPmct == address(0) && (exchange != address(0) \|\| ctfAdapter != address(0) \|\| collateralOfframp != address(0))) revert PmctNotSet();` (or a new typed error like `PmctInUseByDownstream()`) in `setPmct`. Alternative: in `splitPosition`/`mergePositions`, replace the implicit zero-address probe with an explicit `if (pmct == address(0)) revert PmctNotSet()` BEFORE the balance read at line 731. |
| MEDIUM | `src/PolymarketVault.sol:966` | `isValidSignature` step 5 uses `ECDSA.recover(hash, tradingKeySig)` which REVERTS on malformed signatures (e.g. v=0). The Exchange's outer `SignatureCheckerLib` catches reverts so the runtime result is equivalent to non-magic, but EIP-1271's canonical contract is to RETURN `bytes4(0)` on rejection — reverting is a deviation that the existing test `test_IsValidSignature_RejectMalformedTradingKeySig` already had to special-case (lines 209-218 of `VaultEip1271.t.sol`). The vault NatSpec at line 911 explicitly says "every rejection path returns `bytes4(0)`" — `recover` reverting contradicts that contract. | Swap `ECDSA.recover` for `ECDSA.tryRecover`: `(address recovered, ECDSA.RecoverError err, ) = ECDSA.tryRecover(hash, tradingKeySig); if (err != ECDSA.RecoverError.NoError \|\| recovered != tk) return bytes4(0);`. Then collapse `test_IsValidSignature_RejectMalformedTradingKeySig` to assert NOT_MAGIC unconditionally (remove the revert-branch). Project pattern already uses solady; consider `SignatureCheckerLib.isValidSignatureNow` for parity with V2 upstream. |
| LOW | `src/PolymarketVault.sol:470-477` | `setCollateral` (pre-existing Phase 1 code) overwrites the storage slot WITHOUT zeroing the OLD collateral's max allowance to `conditionalTokens` first — same drift as `setPmct`. Not Phase 4 scope strictly, but the V2 retrofit added more setters that DO follow revoke-then-grant, making this divergence more visible. The `setCollateral` NatSpec at line 459 explicitly invokes the `setConditionalTokens` precedent — but `setConditionalTokens` DOES revoke (line 447-449) and `setCollateral` does NOT. | Add to `setCollateral`: `if (oldCollateral != address(0) && address(conditionalTokens) != address(0)) IERC20(oldCollateral).forceApprove(address(conditionalTokens), 0);` before the `collateral = IERC20(newCollateral);` storage write. Document the change with a comment crediting the precedent. |
| LOW | `src/libraries/OrderStructs.sol:48-50` | The literal `ORDER_TYPEHASH` is built from a hand-copied 11-field string. The comment at line 51-54 says `cast keccak` was used to cross-check the literal — but there's no offline test that asserts `ORDER_TYPEHASH == 0xbb86…8589` directly. The fork parity test (`OrderHashParity.t.sol`) implicitly verifies parity end-to-end against the live V2 Exchange, but that test is excluded from the default `forge test` profile. A reviewer reading the source offline cannot confirm the typehash literal matches the V2 hardcoded constant without RPC access. | Add an offline assertion in `test/unit/OrderHashLib.t.sol`: `assertEq(ORDER_TYPEHASH, 0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589, "V2 typehash drift");`. The verification report at line 105 already claims this test exists ("V2 typehash literal asserted offline in `test/unit/OrderHashLib.t.sol:87-100`") — confirm the assertion is at the claimed location with the claimed literal (this review did not open the file directly). |
| LOW | `src/PolymarketVault.sol:512-519` | `setExchange(address(0))` (clearing path) when `pmct == address(0)` skips PMCT-allowance revocation on the OLD exchange (line 513 guards on `pmct != address(0)`). This means if the owner ever calls `setPmct(address(0))` first, then `setExchange(address(0))` second, the old Exchange's PMCT allowance is stranded — the contract has no record of the old PMCT address to revoke. Reachable only via owner mis-sequence + earlier hostile `setPmct(0)` action. Same root cause as the `setPmct` finding above. | If `setPmct` is hardened (top finding) so the `pmct == 0 && exchange != 0` state cannot be reached, this finding self-resolves. Otherwise: cache the OLD PMCT address inside `setExchange` when revoking, but this requires an additional storage read/write per setter — not worth it relative to fixing the root cause. |
| LOW | `src/PolymarketVault.sol:932-933` | The NatSpec at line 933 marks step 7 as "DELETED in V2 retarget" and tells the reader "Step number retained so steps 8 and 9 keep their positions." Good. But the SAME comment block at line 971-979 inside the function body repeats the rationale. The two comment blocks are 95% redundant; the NatSpec one is canonical (callers read the contract interface) and the inline one is the runtime hint for an auditor reading the code path. Drift risk: a future edit might update one but not the other. | Either consolidate to a single source (prefer NatSpec only; let the function body just have a one-liner `// Step 7: DELETED — see NatSpec.`), OR add a literal cross-reference (`// See NatSpec step-7 paragraph for the V2 deletion rationale.`). Low priority. |
| INFO | `src/PolymarketVault.sol:69` | `IERC20 public collateral` (Phase 1 slot) keeps its name "collateral" but its V2 meaning is "the underlying USDC variant" (not the trading collateral, which is PMCT). The NatSpec at lines 54-68 documents this carefully. A new reader unfamiliar with the V1→V2 retrofit could still be momentarily confused: `collateral` does NOT hold the asset the vault trades with. Renaming would break Phase 1 / Phase 3 tests that pre-date the retrofit, so it's deliberately retained. Worth flagging as a future-cleanup item. | No action required for this review. If a future refactor touches Phase 1, consider renaming `collateral` → `underlying` for clarity. |
| INFO | `foundry.toml:37-40` | The `[profile.integration] evm_version = "cancun"` is correctly isolated to the integration profile. Verified: `[profile.default]` keeps `evm_version = "paris"` (line 14); `[profile.ci]` (lines 43-51) inherits from default and does NOT override evm_version, so it stays Paris-compatible. `script/DeployVault.s.sol` does not set evm_version itself (it inherits from the default profile when compiled). MCOPY is a solc 0.8.25+ feature; this vault pins solc `0.8.24` so it cannot emit MCOPY regardless of evm_version setting. Profile bleed risk is zero. | None — this is a positive observation captured here for the audit trail. |

## What's Clean (explicit positive observations)

The following were checked and passed:

1. **V2 typehash literal correctness.** `ORDER_TYPEHASH` in `OrderStructs.sol:48-50` is the V2 11-field string ending in `bytes32 metadata,bytes32 builder`; the hex literal at line 52 (`0xbb86…8589`) matches the V2 upstream's hardcoded constant per `04-V2-DELTA.md` §2. The orchestrator's fork test PASSED (triple-match: local lib == live V2 == pre-computed expected `0x0575…bc40`).
2. **`VERSION_HASH = keccak256("2")`** at `OrderHashLib.sol:42` — correctly bumped from V1's `"1"`. Verified offline that nothing in the codebase still references `"1"` for the EIP-712 domain version.
3. **No `address(this)` in `OrderHashLib`.** Confirmed by grep (0 occurrences). Pitfall 2 (verifying contract must be the Exchange, not the vault) is structurally enforced — the `exchange` parameter is the only path.
4. **`isValidSignature` is `external view`** at `PolymarketVault.sol:944`. Compiler enforces no SSTORE on any path. The 9-step flow's rejection paths all `return bytes4(0)` (no revert except the implicit one inside `ECDSA.recover` — see MEDIUM finding above). Step 8 carries a Phase-5-insertion-point comment so future authors don't accidentally compact the gap.
5. **Asymmetric pause gating works as documented.** `pauseUserOnExchange` (line 848) accepts trading-key OR owner via inline `NotTradingKeyOrOwner` revert. `unpauseUserOnExchange` (line 868) is `onlyOwner` — the trading key cannot silently undo its own pause. Both functions check `exchange == address(0)` first and revert `ExchangeNotSet` with a typed error. `VaultUserPause.t.sol` tests all four caller × pause/unpause combinations.
6. **`pauseUserOnExchange` / `unpauseUserOnExchange` route with `address(this)` as `msg.sender` to the Exchange.** Verified by `MockExchange.pauseUserSenders[0] == address(vault)` assertion in `VaultUserPause.t.sol::test_PauseUserOnExchange_VaultIsMsgSender`. Pitfall 8 / T-04-16 invariant preserved across V1→V2.
7. **`setExchange` revoke-then-grant ordering.** `PolymarketVault.sol:510-519` zeros OLD allowances first (PMCT + ERC-1155 setApprovalForAll), then writes storage at line 520, then grants NEW allowances at line 522-528. A revert mid-grant cannot leave the vault with stale storage. Same pattern verified in `setCtfAdapter` (line 634), `setCollateralOnramp` (line 567), `setCollateralOfframp` (line 592).
8. **`setExchange` and `setCtfAdapter` fail fast on `pmct == address(0)`.** Line 508 and line 635 both check `if (newSomething != address(0) && pmct == address(0)) revert PmctNotSet();` BEFORE any external call. Identical error name and gating shape.
9. **`wrapCollateral` / `unwrapCollateral` recipients are `address(this)`.** `PolymarketVault.sol:680` (`ICollateralOnramp(collateralOnramp).wrap(address(collateral), address(this), amount)`) and line 696 (`ICollateralOfframp(collateralOfframp).unwrap(address(collateral), address(this), amount)`). No recipient parameter is exposed to callers — the vault cannot be tricked into shipping wrapped/unwrapped assets to an external address. Both are owner-only (`onlyOwner nonReentrant`), so the trading key has zero callable path.
10. **`isValidSignature` step-7 deletion is documented, not silent.** The NatSpec at lines 928-933 explains why step 7 is gone (V2 Order has no `feeRateBps`) and tells reviewers the step number is intentionally retained so step 8 (Phase 5 insertion point) does not shift. A reader scanning the function body sees the same rationale at lines 971-979.
11. **WTHD-03 enumeration is current.** `VaultAccessControl.t.sol:242-271` table lists every new Wave-A/B/C mutator: `setExchange`, `pauseUserOnExchange`, `unpauseUserOnExchange`, `setPmct`, `setCollateralOnramp`, `setCollateralOfframp`, `wrapCollateral`, `unwrapCollateral`, `setCtfAdapter`. `test_NoTradingKeyAssetExfil_Phase4` (line 686-748) asserts asset conservation across `setExchange`, `pauseUserOnExchange`, `unpauseUserOnExchange` under tradingKey and attacker callers. `test_NoTradingKeyEntrypoint` (line 401-664) extends the trading-key-revert enumeration to cover every Wave-A/B mutator.
12. **No vestigial V1 fee-cap references.** `grep -n "maxFeeRateBps\|setMaxFeeRateBps\|MaxFeeRateBpsSet\|FeeCapExceedsExchangeMax"` against `src/` and `test/` returns only NatSpec / comment references explaining the deletion (lines 89, 310-311, 583 in `VaultAccessControl.t.sol`; lines 931, 972, 974 in `PolymarketVault.sol`; lines 64-65, 231 in `VaultEip1271.t.sol`; lines 15-16, 207-211 in `VaultExchangeConfig.t.sol`). All references are documentation explaining the deletion — no live code path.
13. **Foundry profile isolation.** `evm_version = "cancun"` is only in `[profile.integration]` (foundry.toml:37-40). `[profile.default]` stays at `paris` (line 14). `[profile.ci]` does NOT override `evm_version`. solc 0.8.24 cannot emit MCOPY regardless of evm_version, so vault production-bytecode is unchanged across profiles.
14. **Custom error naming follows the existing pattern.** New errors `NotTradingKeyOrOwner`, `ExchangeNotSet`, `PmctNotSet`, `CollateralOnrampNotSet`, `CollateralOfframpNotSet`, `CollateralNotSet`, `AdapterNotSet` all use PascalCase, match the existing precedent (`NotTradingKey`, `TradingKeyRevoked`, `TradingPaused`, `ZeroRecipient`, `ZeroAmount`, `MarketNotWhitelisted`, etc.), and are documented with NatSpec explaining when they fire.
15. **No generic external call / multicall / delegatecall surface introduced.** No new function in Waves A/B/C accepts an arbitrary `address target` + arbitrary `bytes calldata data`. Every new entrypoint is narrowly typed — `wrapCollateral(uint256)`, `unwrapCollateral(uint256)`, `pauseUserOnExchange()`, `unpauseUserOnExchange()`, `setPmct(address)`, etc. The trading-key-callable surface is unchanged at the role level: `splitPosition`, `mergePositions`, `redeemPositions`, `pauseUserOnExchange` (none takes a recipient parameter; the adapter ships assets back to `msg.sender`).
16. **Step-5 zero-check ordering preserved.** `PolymarketVault.sol:964-966` reads `tk = tradingKey` then checks `if (tk == address(0)) return bytes4(0);` BEFORE calling `ECDSA.recover`. Pitfall 5 / T-04-05 guard intact — a revoked role cannot validate via a malformed sig recovering to address(0).

## Carry-forward to Phase 5/6/7

1. **(MEDIUM) `setPmct` invariant hardening** — fix in a single hardening commit alongside the related `setCollateral` low finding. The cleanest fix is to revoke OLD PMCT allowances to `exchange`/`ctfAdapter`/`collateralOfframp` inside `setPmct` AND grant the NEW PMCT the same allowances, with a guard that PMCT cannot be cleared while downstream integrations are still wired. Adds ~30 LOC to the setter plus 3-4 new unit tests.
2. **(MEDIUM) `ECDSA.tryRecover` migration** — Phase 5 will add step-8 guardrails which may also need to inspect the signature. Migrating to `tryRecover` (or solady `SignatureCheckerLib`) before step 8 lands keeps the canonical "return bytes4(0) on any rejection" contract intact and makes step-8 code simpler.
3. **(LOW) Offline typehash literal assertion** — verify `test/unit/OrderHashLib.t.sol` actually contains the offline assertion the verification report claims at lines 87-100. If yes, this finding is already closed; if no, add it. A one-liner.
4. **(INFO, defence regression carried from Wave-C SUMMARY)** — Phase 5's step-8 should consider an event-monitoring "max-realized-fee-per-fill" backstop since the on-order fee cap was deleted with the V2 `feeRateBps` field. This is documented in `04-VERIFICATION.md` "Threat flags" and `04-V2-DELTA.md` §9.4; carrying forward here for visibility.
5. **(INFO, defence trade-off carried from Wave-C SUMMARY)** — V2's per-user pause is coarser than V1's per-order cancel. Phase 5's price-band guardrail design should consider whether the per-pause grace period (`userPauseBlockInterval`, ~3 min on Polygon) is acceptable given the trading profile (hundreds-to-thousands of orders/day). Documented as `defence-trade-off` in `04-VERIFICATION.md`.

---

## Hardening Applied (post-review)

Applied 2026-05-23 in three atomic commits on `master` (sequential
executor; worktrees disabled per orchestrator directive). The fourth
LOW finding called out by the reviewer (offline `ORDER_TYPEHASH` literal
assertion) was already in place at `test/unit/OrderHashLib.t.sol:87-100`
per the verifier — NOT re-added.

| # | Finding | Commit | Files Touched | Tests Added |
|---|---------|--------|---------------|-------------|
| M1 + M2 | `setPmct` revoke-then-grant + downstream-wired clear guard | `cc224eb` | `src/PolymarketVault.sol` (new `PmctInUseByDownstream` error; rewritten `setPmct`), `test/unit/VaultCollateralModel.t.sol` | 4: rotate-all-downstreams, clear-reverts-while-wired, clear-succeeds-after-unwired, partially-wired-revoke |
| M3 | `isValidSignature` step 5 → `ECDSA.tryRecover` | `8b7848f` | `src/PolymarketVault.sol` (step 5 swap), `test/unit/VaultEip1271.t.sol` (collapse revert branch) | 0 new; 1 existing test tightened to assert unconditional NOT_MAGIC |
| LOW | `setCollateral` revoke-then-grant alignment | `f0ab157` | `src/PolymarketVault.sol` (`setCollateral` pre-write revoke), `test/unit/VaultCollateralModel.t.sol` | 1: `test_SetCollateral_RevokesOldAllowance` |

**Post-hardening state:**

- `forge build`: clean, zero warnings (solc 0.8.24, evm_version paris).
- `forge test` (default profile, offline): **131/131** passing
  (baseline 126 + 5 new tests — 4 for fix #1, 0 for fix #2, 1 for fix
  #3). Invariant suite unchanged (`256 × 64 = 16384 calls, 0 reverts`).
- Integration / fork parity tests NOT re-run by this fixer (subagents
  have no network access — orchestrator owns the fork run).
- `isValidSignature` no longer contains a direct `ECDSA.recover` call;
  only `ECDSA.tryRecover` remains, restoring the canonical
  "every rejection path returns `bytes4(0)`" contract.
- The `pmct == 0 && exchange != 0` mis-sequence is now structurally
  unreachable — `setExchange` blocks one direction (`PmctNotSet`) and
  `setPmct` blocks the inverse (`PmctInUseByDownstream`).

The two remaining LOWs not addressed here are documentation-only
(`setExchange(0)` stale-allowance edge case self-resolves via M1+M2
hardening per the reviewer's own note; step-7 NatSpec / inline comment
duplication is a stylistic cleanup, not a defect). The two INFOs are
audit-trail observations only.

---

_Reviewed: 2026-05-23T06:17:35Z_
_Reviewer: Claude (gsd-code-reviewer)_
_Depth: deep (cross-file, structural-finding-aware)_
