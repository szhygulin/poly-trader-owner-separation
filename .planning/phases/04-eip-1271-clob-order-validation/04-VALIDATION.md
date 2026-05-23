---
phase: 4
slug: eip-1271-clob-order-validation
status: approved
nyquist_compliant: true
wave_0_complete: false
created: 2026-05-23
---

# Phase 4 — Validation Strategy

> Per-phase validation contract. Derived from `04-RESEARCH.md` § Validation Architecture.

---

## Test Infrastructure

| Property | Value |
|----------|-------|
| **Framework** | Foundry `forge` 1.2.2 with forge-std 1.16.1 |
| **Config file** | `foundry.toml` (default profile; `[profile.integration]` for fork tests) |
| **Quick run command** | `forge test --match-path "test/unit/VaultEip1271*"` |
| **Full unit/invariant suite** | `forge test` (excludes `test/integration/**`) |
| **Fork-test command (orchestrator-only)** | `FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL"` |

---

## Sampling Rate

- **Per task commit:** `forge test --match-path "test/unit/Vault*.t.sol"`
- **Per wave merge:** `forge test` (default profile — unit + invariants)
- **Phase gate:** Full default suite green AND orchestrator-run fork parity test green

---

## Per-Task Verification Map

Every row has an automated `forge test` command. The one `fork` row is run by the orchestrator only.

| Req | Behavior | Test Type | Automated Command | Status |
|-----|----------|-----------|-------------------|--------|
| CLOB-01 | Well-formed POLY_1271 order returns `0x1626ba7e` | unit | `forge test --mt test_IsValidSignature_HappyPath` | ⬜ pending |
| CLOB-01 | `isValidSignature` is staticcall-safe | unit | `forge test --mt test_IsValidSignature_StaticcallSafe` | ⬜ pending |
| CLOB-01 | Hash mismatch returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectHashMismatch` | ⬜ pending |
| CLOB-01 | Wrong `order.maker` returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectWrongMaker` | ⬜ pending |
| CLOB-01 | Wrong `order.signer` returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectWrongSigner` | ⬜ pending |
| CLOB-01 | Wrong signatureType returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectWrongSigType` | ⬜ pending |
| CLOB-01 | Paused returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectWhenPaused` | ⬜ pending |
| CLOB-01 | **OrderHashLib.hashOrder == live CTFExchange.hashOrder** (Polygon-fork) | fork | `FOUNDRY_PROFILE=integration forge test --mt test_HashParity` | ⬜ pending |
| CLOB-02 | Non-whitelisted `tokenId` returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectUnwhitelistedToken` | ⬜ pending |
| CLOB-04 | `feeRateBps > maxFeeRateBps` returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectFeeOverCap` | ⬜ pending |
| CLOB-04 | Owner-only `setMaxFeeRateBps`; non-owner reverts | unit | `forge test --mt test_SetMaxFeeRateBps_AccessControl` | ⬜ pending |
| CLOB-04 | `setMaxFeeRateBps` rejects values > 1000 | unit | `forge test --mt test_SetMaxFeeRateBps_RejectAboveExchangeMax` | ⬜ pending |
| CLOB-05 | Trading-key sig recovers correctly | unit | `forge test --mt test_IsValidSignature_TradingKeySigRecovers` | ⬜ pending |
| CLOB-05 | Wrong trading-key sig returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectWrongTradingKeySig` | ⬜ pending |
| CLOB-05 | `tradingKey == address(0)` returns `bytes4(0)` | unit | `forge test --mt test_IsValidSignature_RejectWhenTradingKeyRevoked` | ⬜ pending |
| CLOB-05 | Malformed trading-key sig rejected | unit | `forge test --mt test_IsValidSignature_RejectMalformedTradingKeySig` | ⬜ pending |
| CLOB-06 | `cancelOrders` calls Exchange with vault as `msg.sender` | unit | `forge test --mt test_CancelOrders_VaultIsMsgSender` | ⬜ pending |
| CLOB-06 | `cancelOrders` callable by trading key | unit | `forge test --mt test_CancelOrders_TradingKeyCanCall` | ⬜ pending |
| CLOB-06 | `cancelOrders` callable by owner | unit | `forge test --mt test_CancelOrders_OwnerCanCall` | ⬜ pending |
| CLOB-06 | Non-owner / non-trading-key reverts | unit | `forge test --mt test_CancelOrders_RevertOnRandom` | ⬜ pending |
| CLOB-06 | `incrementNonce` calls Exchange with vault as `msg.sender` | unit | `forge test --mt test_IncrementNonce_VaultIsMsgSender` | ⬜ pending |
| CLOB-06 | `incrementNonce` callable by owner OR trading key | unit | `forge test --mt test_IncrementNonce_AccessControl` | ⬜ pending |
| config | Owner-only `setExchange`; non-owner reverts | unit | `forge test --mt test_SetExchange_AccessControl` | ⬜ pending |
| config | `setExchange` grants allowances to new Exchange | unit | `forge test --mt test_SetExchange_GrantsAllowances` | ⬜ pending |
| config | `setExchange` revokes OLD allowances on reconfig | unit | `forge test --mt test_SetExchange_RevokesOldAllowances` | ⬜ pending |
| WTHD-03 | 4 new mutators cannot move assets to non-Exchange address | unit | `forge test --mt test_NoTradingKeyAssetExfil_Phase4` | ⬜ pending |

---

## Wave 0 Requirements

- [ ] `src/libraries/OrderStructs.sol` — `Order` + `ORDER_TYPEHASH` (verbatim from cloned source).
- [ ] `src/libraries/OrderHashLib.sol` — pure library, `hashOrder(order, exchange, chainId)`.
- [ ] `src/interfaces/IExchange.sol` — minimal interface (`cancelOrder`, `cancelOrders`, `incrementNonce`, `hashOrder`).
- [ ] `test/unit/mocks/MockExchange.sol` — call-recording mock.
- [ ] `test/unit/VaultEip1271.t.sol` — `isValidSignature` happy path + rejection paths + staticcall safety.
- [ ] `test/unit/VaultCancellation.t.sol` — `cancelOrders` / `incrementNonce` access + passthrough.
- [ ] `test/unit/VaultExchangeConfig.t.sol` — `setExchange`, `setMaxFeeRateBps`, allowance reconfig.
- [ ] `test/integration/OrderHashParity.t.sol` — Polygon-fork parity test (executor writes; orchestrator runs).
- [ ] `test/unit/VaultAccessControl.t.sol` — EXTEND enumeration with the four new mutators.
- [ ] No framework install needed.

---

## Manual-Only Verifications

The fork-based `OrderHashParity` test is not "manual" — it is automated but runs in the
orchestrator's network-enabled context only (subagents have no RPC). All other Phase 4
behaviors run fully offline in the default suite.

---

## Validation Sign-Off

- [x] All tasks have `<automated>` verify or Wave 0 dependencies
- [x] Sampling continuity holds
- [x] Wave 0 covers all MISSING references
- [x] No watch-mode flags
- [x] `nyquist_compliant: true`

**Approval:** approved 2026-05-23

---

## V2 Retarget (2026-05-23)

The Phase 4 implementation above was originally built against Polymarket CTF
Exchange V1 (`0x4bFb…982E`), which is archived and does not expose
POLY_1271. Mid-phase the user confirmed a V2 retrofit. The original V1
implementation has been **superseded** by a three-wave retrofit; the V1
plan files (`04-01-PLAN.md`, `04-02-PLAN.md`, `04-03-PLAN.md`) and their
per-plan summaries remain as historical record of the V1 architecture, but
the **authoritative post-retrofit state** is captured in the wave summaries:

- `04-V2-RETROFIT-WAVE-A-SUMMARY.md` — Phase 1 collateral retrofit
  (USDC → PMCT custody, Exchange-side allowance retargeted).
- `04-V2-RETROFIT-WAVE-B-SUMMARY.md` — Phase 3 CTF actions retrofit
  (split / merge / redeem routed through `CtfCollateralAdapter`).
- `04-V2-RETROFIT-WAVE-C-SUMMARY.md` — Phase 4 V2 retarget
  (Order struct 12→11 fields, OrderHashLib version "1"→"2", IExchange
  cancel/nonce → pauseUser/unpauseUser, step-7 fee cap deleted,
  OrderHashParity fork test retargeted to V2).

The validation evidence for the V2 architecture is the post-Wave-C test
suite (126 offline unit + fuzz + invariant tests, all green) plus the
orchestrator-run Polygon-fork parity assertion against V2 mainnet
`hashOrder` (selector `0x3d861a4d` at `0xE111…996B`). The orchestrator's
fork-test result is the close-out gate.

Per-row status of the V1 verification map above:
- CLOB-04 fee-cap rows (`test_IsValidSignature_RejectFeeOverCap`,
  `test_SetMaxFeeRateBps_AccessControl`, `test_SetMaxFeeRateBps_RejectAboveExchangeMax`):
  **deleted** — the V2 Order struct has no `feeRateBps` field; the on-
  order fee-cap check is gone (see Wave C SUMMARY for the rationale).
- CLOB-06 cancel/nonce rows (`test_CancelOrders_*`, `test_IncrementNonce_*`):
  **superseded** by the V2 pause surface tests in `VaultUserPause.t.sol`
  (`test_PauseUserOnExchange_*`, `test_UnpauseUserOnExchange_*`).
- All other rows pass against the V2 architecture (Order shape changed
  but the validation flow is structurally identical).

