---
phase: 1
slug: vault-skeleton-custody-withdrawal-access-control
status: approved
nyquist_compliant: true
wave_0_complete: false
created: 2026-05-22
---

# Phase 1 — Validation Strategy

> Per-phase validation contract for feedback sampling during execution.
> Derived from `01-RESEARCH.md` § Validation Architecture.

---

## Test Infrastructure

| Property | Value |
|----------|-------|
| **Framework** | Foundry `forge` 1.2.2 with forge-std 1.16.1 |
| **Config file** | `foundry.toml` (default profile; `no_match_path = "test/integration/**"`) |
| **Quick run command** | `forge test --match-contract PolymarketVault` |
| **Full suite command** | `forge test` (runs `test/unit/**` + `test/invariant/**`; excludes `test/integration/**`) |
| **Estimated runtime** | ~15 seconds (offline; no fork) |

---

## Sampling Rate

- **After every task commit:** Run `forge build && forge test --match-contract PolymarketVault`
- **After every plan wave:** Run `forge test` (full offline suite)
- **Before `/gsd-verify-work`:** `forge test` green + `forge fmt --check` clean
- **Max feedback latency:** ~20 seconds

---

## Per-Task Verification Map

Mapped at requirement granularity across Phase 1 plans 01-01 / 01-02 / 01-03. Every
row has an automated `forge test` command — there are no manual-only verifications.

| Req | Plan(s) | Wave | Threat Ref | Secure Behavior | Test Type | Automated Command | File Exists | Status |
|-----|---------|------|-----------|-----------------|-----------|-------------------|-------------|--------|
| CUST-01 | 01-01, 01-02 | 1, 2 | — | Vault holds USDC + ERC-1155 balances | unit | `forge test --match-test test_HoldsERC20AndERC1155` | ❌ W0 | ⬜ pending |
| CUST-02 | 01-01, 01-02 | 1, 2 | — | Inbound ERC-1155 accepted (receiver hooks) | unit | `forge test --match-test test_AcceptsIncomingERC1155` | ❌ W0 | ⬜ pending |
| CUST-03 | 01-01, 01-02 | 1, 2 | — | Deposit via plain transfer lands in balance | unit | `forge test --match-test test_DepositLandsInBalance` | ❌ W0 | ⬜ pending |
| WTHD-01 | 01-01, 01-02 | 1, 2 | — | Owner withdraws ERC-20; non-owner reverts | unit | `forge test --match-test test_WithdrawERC20` | ❌ W0 | ⬜ pending |
| WTHD-02 | 01-01, 01-02 | 1, 2 | — | Owner withdraws ERC-1155; non-owner reverts | unit | `forge test --match-test test_WithdrawERC1155` | ❌ W0 | ⬜ pending |
| WTHD-03 | 01-01, 01-03 | 1, 2 | T-01-03-01 | No trading-key path moves assets out | unit | `forge test --match-test test_NoTradingKeyEntrypoint` | ❌ W0 | ⬜ pending |
| ACCS-01 | 01-01, 01-03 | 1, 2 | — | Owner / trading-key roles distinct | unit | `forge test --match-test test_RolesSeparate` | ❌ W0 | ⬜ pending |
| ACCS-02 | 01-01, 01-03 | 1, 2 | — | Owner rotates trading key; non-owner cannot | unit | `forge test --match-test test_RotateTradingKey` | ❌ W0 | ⬜ pending |
| ACCS-03 | 01-01, 01-03 | 1, 2 | — | Owner revokes trading key (set to address(0)) | unit | `forge test --match-test test_RevokeTradingKey` | ❌ W0 | ⬜ pending |
| ACCS-04 | 01-01, 01-03 | 1, 2 | — | Pause gates trading only; owner withdrawal still succeeds | unit | `forge test --match-test test_PauseGatesTradingOnly` | ❌ W0 | ⬜ pending |
| ACCS-05 | 01-01, 01-03 | 1, 2 | — | Two-step ownership transfer + accept | unit | `forge test --match-test test_TwoStepOwnership` | ❌ W0 | ⬜ pending |
| ACCS-06 | 01-01, 01-03 | 1, 2 | T-01-03-01 | No generic / arbitrary external call exists | unit | `forge test --match-test test_NoGenericCallSurface` | ❌ W0 | ⬜ pending |
| (invariant) | 01-03 | 2 | T-01-01 | No non-owner state transition moves assets out of the vault | invariant | `forge test --match-contract VaultCustodyInvariant` | ❌ W0 | ⬜ pending |
| (reentrancy) | 01-01, 01-03 | 1, 2 | T-01-04 | ERC-1155 receiver-hook reentrancy blocked on withdrawal | unit | `forge test --match-test test_WithdrawReentrancy` | ❌ W0 | ⬜ pending |

*Status: ⬜ pending · ✅ green · ❌ red · ⚠️ flaky*

---

## Wave 0 Requirements

Test infrastructure created during execution (the contract and mocks land in plan 01-01,
the test suites in 01-02 / 01-03):

- [ ] `test/unit/mocks/MockERC20.sol` — USDC stand-in (6 decimals)
- [ ] `test/unit/mocks/MockERC1155.sol` — CTF outcome-token stand-in (project-owned; no reachable OZ/solady mock)
- [ ] `test/unit/VaultCustody.t.sol` — CUST + WTHD coverage
- [ ] `test/unit/VaultAccessControl.t.sol` — ACCS + WTHD-03 coverage
- [ ] `test/unit/VaultSkeleton.smoke.t.sol` — walking-skeleton deposit→withdraw smoke test
- [ ] `test/invariant/VaultCustody.invariant.t.sol` + `test/invariant/handlers/VaultHandler.sol` — custody invariant
- [ ] No framework install needed — Foundry + forge-std already present in `lib/`.

---

## Manual-Only Verifications

All Phase 1 behaviors have automated verification — Phase 1 is fully offline-provable
(no fork tests, no manual steps).

---

## Validation Sign-Off

- [x] All tasks have `<automated>` verify or Wave 0 dependencies
- [x] Sampling continuity: no 3 consecutive tasks without automated verify
- [x] Wave 0 covers all MISSING references
- [x] No watch-mode flags
- [x] Feedback latency < 30s
- [x] `nyquist_compliant: true` set in frontmatter

**Approval:** approved 2026-05-22
