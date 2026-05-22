---
phase: 2
slug: market-whitelist
status: approved
nyquist_compliant: true
wave_0_complete: false
created: 2026-05-23
---

# Phase 2 — Validation Strategy

> Per-phase validation contract for feedback sampling during execution.
> Derived from `02-RESEARCH.md` § Validation Architecture.

---

## Test Infrastructure

| Property | Value |
|----------|-------|
| **Framework** | Foundry `forge` 1.2.2 with forge-std 1.16.1 |
| **Config file** | `foundry.toml` (default profile; `no_match_path = "test/integration/**"`) |
| **Quick run command** | `forge test --match-contract VaultWhitelistTest` |
| **Full suite command** | `forge test` (runs `test/unit/**` + `test/invariant/**`; excludes `test/integration/**`) |
| **Estimated runtime** | ~15 seconds (offline; no fork) |

---

## Sampling Rate

- **After every task commit:** `forge build && forge test --match-contract VaultWhitelistTest`
- **After every plan wave:** `forge test` (full offline suite — unit + invariant)
- **Before `/gsd-verify-work`:** `forge test` green + `forge fmt --check` clean
- **Max feedback latency:** ~20 seconds

---

## Per-Task Verification Map

Every row has an automated `forge test` command — there are no manual-only verifications.

| Req | Behavior | Test Type | Automated Command | File Exists | Status |
|-----|----------|-----------|-------------------|-------------|--------|
| WHTL-01 | Owner adds a market; queryable by conditionId + both token IDs | unit | `forge test --match-test test_AddMarket_OwnerSucceeds` | ❌ W0 | ⬜ pending |
| WHTL-01 | Add reverts: zero conditionId | unit | `forge test --match-test test_AddMarket_ZeroConditionReverts` | ❌ W0 | ⬜ pending |
| WHTL-01 | Add reverts: zero token id | unit | `forge test --match-test test_AddMarket_ZeroTokenReverts` | ❌ W0 | ⬜ pending |
| WHTL-01 | Add reverts: identical YES/NO token ids | unit | `forge test --match-test test_AddMarket_DuplicateTokenReverts` | ❌ W0 | ⬜ pending |
| WHTL-01 | Add reverts: conditionId already whitelisted | unit | `forge test --match-test test_AddMarket_DuplicateMarketReverts` | ❌ W0 | ⬜ pending |
| WHTL-01 | Add reverts: token id already mapped to another condition | unit | `forge test --match-test test_AddMarket_TokenCollisionReverts` | ❌ W0 | ⬜ pending |
| WHTL-01 | Add reverts: non-owner caller (incl. trading key) | unit | `forge test --match-test test_AddMarket_NonOwnerReverts` | ❌ W0 | ⬜ pending |
| WHTL-01 | `MarketWhitelisted` event emitted with correct args | unit | `forge test --match-test test_AddMarket_EmitsEvent` | ❌ W0 | ⬜ pending |
| WHTL-02 | Owner removes a market; no handle resolves afterward | unit | `forge test --match-test test_RemoveMarket_ClearsAllHandles` | ❌ W0 | ⬜ pending |
| WHTL-02 | Remove reverts: market not whitelisted | unit | `forge test --match-test test_RemoveMarket_NotWhitelistedReverts` | ❌ W0 | ⬜ pending |
| WHTL-02 | Remove reverts: non-owner caller (incl. trading key) | unit | `forge test --match-test test_RemoveMarket_NonOwnerReverts` | ❌ W0 | ⬜ pending |
| WHTL-02 | `MarketRemoved` event emitted | unit | `forge test --match-test test_RemoveMarket_EmitsEvent` | ❌ W0 | ⬜ pending |
| WHTL-02 | Re-add a previously removed market succeeds (storage fully cleared) | unit | `forge test --match-test test_RemoveThenReAdd` | ❌ W0 | ⬜ pending |
| WHTL-03 | Query helpers return false/zero for unknown conditionId and tokenId | unit | `forge test --match-test test_Query_UnknownReturnsFalse` | ❌ W0 | ⬜ pending |
| WHTL-03 | `isConditionWhitelisted(bytes32(0))` returns false | unit | `forge test --match-test test_Query_ZeroConditionFalse` | ❌ W0 | ⬜ pending |
| WHTL-03 | Trading key cannot mutate the whitelist set (invariant) | invariant | `forge test --match-contract WhitelistInvariant` | ❌ W0 | ⬜ pending |
| WHTL-03 | WTHD-03 enumeration checklist + `test_NoTradingKeyEntrypoint` extended for `addMarket`/`removeMarket` | unit | `forge test --match-test test_NoTradingKeyEntrypoint` | ✅ exists — EXTEND | ⬜ pending |

*Status: ⬜ pending · ✅ green · ❌ red · ⚠️ flaky*

---

## Wave 0 Requirements

- [ ] `test/unit/VaultWhitelist.t.sol` — new file; add/remove/query/access-control cases above (mirror `VaultAccessControl.t.sol` structure).
- [ ] `test/unit/VaultAccessControl.t.sol` — EDIT: extend the external-mutator enumeration checklist and `test_NoTradingKeyEntrypoint` with `addMarket` / `removeMarket` (the load-bearing WTHD-03 guard).
- [ ] `test/invariant/WhitelistInvariant.t.sol` — handler-based invariant: no non-owner call sequence mutates the whitelist set.
- [ ] No framework install needed — Foundry + forge-std present in `lib/`.

---

## Manual-Only Verifications

All Phase 2 behaviors have automated verification — Phase 2 is fully offline-provable
(no fork tests, no manual steps).

---

## Validation Sign-Off

- [x] All tasks have `<automated>` verify or Wave 0 dependencies
- [x] Sampling continuity: no 3 consecutive tasks without automated verify
- [x] Wave 0 covers all MISSING references
- [x] No watch-mode flags
- [x] Feedback latency < 30s
- [x] `nyquist_compliant: true` set in frontmatter

**Approval:** approved 2026-05-23
