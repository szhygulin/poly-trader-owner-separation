---
phase: 3
slug: on-chain-ctf-actions
status: approved
nyquist_compliant: true
wave_0_complete: false
created: 2026-05-23
---

# Phase 3 — Validation Strategy

> Per-phase validation contract for feedback sampling during execution.
> Derived from `03-RESEARCH.md` § Validation Architecture.

---

## Test Infrastructure

| Property | Value |
|----------|-------|
| **Framework** | Foundry `forge` 1.2.2 with forge-std 1.16.1 |
| **Config file** | `foundry.toml` (default profile; `no_match_path = "test/integration/**"`) |
| **Quick run command** | `forge test --match-path "test/unit/VaultCtfActions.t.sol"` |
| **Full suite command** | `forge test` (unit + invariant; excludes `test/integration/**`) |
| **Estimated runtime** | ~15 seconds (offline; no fork) |

---

## Sampling Rate

- **After every task commit:** `forge test --match-path "test/unit/VaultCtfActions.t.sol"`
- **After every plan wave:** `forge test` (full offline suite — unit + invariant)
- **Before `/gsd-verify-work`:** `forge test` green + `forge build` clean + `forge fmt --check` clean
- **Max feedback latency:** ~20 seconds

---

## Per-Task Verification Map

Every row has an automated `forge test` command — no manual-only verifications.

| Req | Behavior | Test Type | Automated Command | File Exists | Status |
|-----|----------|-----------|-------------------|-------------|--------|
| CTFA-01 | Trading-key `splitPosition` decreases vault USDC, increases both outcome balances by `amount` | unit | `forge test --mt test_Split_TradingKeyConvertsCollateral` | ❌ W0 | ⬜ pending |
| CTFA-01 | `splitPosition` reverts for a non-whitelisted conditionId | unit | `forge test --mt test_Split_NonWhitelistedReverts` | ❌ W0 | ⬜ pending |
| CTFA-01 | `splitPosition` reverts for owner / attacker (non-trading-key) | unit | `forge test --mt test_Split_NonTradingKeyReverts` | ❌ W0 | ⬜ pending |
| CTFA-01 | `splitPosition` reverts while `paused` | unit | `forge test --mt test_Split_PausedReverts` | ❌ W0 | ⬜ pending |
| CTFA-01 | `splitPosition` emits `PositionsSplit` | unit | `forge test --mt test_Split_EmitsEvent` | ❌ W0 | ⬜ pending |
| CTFA-02 | `mergePositions` is the exact inverse of split (round-trip) | unit | `forge test --mt test_Merge_IsInverseOfSplit` | ❌ W0 | ⬜ pending |
| CTFA-02 | `mergePositions` reverts non-whitelisted / non-trading-key / paused | unit | `forge test --mt test_Merge_Gates` | ❌ W0 | ⬜ pending |
| CTFA-02 | `mergePositions` emits `PositionsMerged` | unit | `forge test --mt test_Merge_EmitsEvent` | ❌ W0 | ⬜ pending |
| CTFA-03 | `redeemPositions` of a resolved condition returns payout USDC to the vault | unit | `forge test --mt test_Redeem_ResolvedReturnsCollateral` | ❌ W0 | ⬜ pending |
| CTFA-03 | `redeemPositions` callable by the owner | unit | `forge test --mt test_Redeem_OwnerMayCall` | ❌ W0 | ⬜ pending |
| CTFA-03 | `redeemPositions` callable by the trading key; reverts for an attacker | unit | `forge test --mt test_Redeem_CallerGate` | ❌ W0 | ⬜ pending |
| CTFA-03 | `redeemPositions` of an unresolved condition reverts | unit | `forge test --mt test_Redeem_UnresolvedReverts` | ❌ W0 | ⬜ pending |
| CTFA-03 | `redeemPositions` reverts non-whitelisted; trading-key path paused-blocked; owner path succeeds while paused | unit | `forge test --mt test_Redeem_Gates` | ❌ W0 | ⬜ pending |
| (config) | `collateral.allowance(vault, ctf) == max` after both addresses configured | unit | `forge test --mt test_Config_GrantsScopedAllowance` | ❌ W0 | ⬜ pending |
| (config) | Reconfiguring the CTF zeroes the old allowance and max-approves the new | unit | `forge test --mt test_Config_ReapprovalZeroesOldCtf` | ❌ W0 | ⬜ pending |
| (config) | `setConditionalTokens` / `setCollateral` revert for a non-owner | unit | `forge test --mt test_Config_NonOwnerReverts` | ❌ W0 | ⬜ pending |
| WTHD-03 | The three CTF entrypoints move no asset to an external address | unit | `forge test --mt test_NoTradingKeyEntrypoint` | ✅ extend `VaultAccessControl.t.sol` | ⬜ pending |
| value-conservation | No trading-key split/merge sequence reduces total vault value (USDC + complete sets) | invariant | `forge test --match-path "test/invariant/CtfValueConservation*"` | ❌ W0 | ⬜ pending |

*Status: ⬜ pending · ✅ green · ❌ red · ⚠️ flaky*

---

## Wave 0 Requirements

- [ ] `src/interfaces/IConditionalTokens.sol` — project CTF interface (signatures from cloned source). Blocks vault code + mock.
- [ ] `test/unit/mocks/MockConditionalTokens.sol` — offline CTF mock (ERC-1155 + ERC-20 bookkeeping; `resolve()` test helper). Blocks every CTFA test.
- [ ] `test/unit/VaultCtfActions.t.sol` — split/merge/redeem + config/allowance unit suite (CTFA-01..03).
- [ ] `test/unit/VaultAccessControl.t.sol` — EXTEND: add the five new external mutators to the enumeration table; extend `test_NoTradingKeyEntrypoint` with the three CTF entrypoints.
- [ ] `test/invariant/CtfValueConservation.invariant.t.sol` + `test/invariant/handlers/CtfHandler.sol` — value-conservation invariant.
- [ ] No framework install needed — Foundry + deps present in `lib/`.

---

## Manual-Only Verifications

All Phase 3 behaviors have automated verification with a mock CTF. Real-CTF
behavior is exercised by Phase 7's Polygon-fork integration tests — not a Phase 3
manual step.

---

## Validation Sign-Off

- [x] All tasks have `<automated>` verify or Wave 0 dependencies
- [x] Sampling continuity: no 3 consecutive tasks without automated verify
- [x] Wave 0 covers all MISSING references
- [x] No watch-mode flags
- [x] Feedback latency < 30s
- [x] `nyquist_compliant: true` set in frontmatter

**Approval:** approved 2026-05-23
