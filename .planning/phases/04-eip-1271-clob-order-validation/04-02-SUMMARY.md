---
phase: 04-eip-1271-clob-order-validation
plan: 02
subsystem: vault-eip1271
tags: [solidity, foundry, eip-1271, polymarket, vault, signature-validation, access-control, allowances]
dependency-graph:
  requires:
    - "OrderStructs::Order"
    - "OrderStructs::Side"
    - "OrderStructs::SignatureType"
    - "OrderHashLib::hashOrder"
    - "IExchange"
  provides:
    - "PolymarketVault::isValidSignature(bytes32,bytes)"
    - "PolymarketVault::setExchange"
    - "PolymarketVault::setMaxFeeRateBps"
    - "PolymarketVault::exchange"
    - "PolymarketVault::maxFeeRateBps"
    - "PolymarketVault::EIP1271_MAGIC_VALUE"
    - "MockExchange (call-recording test fixture)"
  affects:
    - "phase-04 plan-03 (cancellation passthrough + Polygon-fork parity test + WTHD-03 enumeration extension)"
    - "phase-05 (price band + guardrails — inserts at isValidSignature step 8)"
tech-stack:
  added: []
  patterns:
    - "Staticcall-safe `external view` EIP-1271 entrypoint (compiler-enforced no-SSTORE — Pitfall 3 mitigation)"
    - "Zero-check-before-ECDSA-recover ordering (Pitfall 5 mitigation — revoked role cannot validate via malformed sig that recovers to address(0))"
    - "Revoke-then-grant scoped-allowance reconfiguration on `setExchange` (Pitfall 6 — mirrors Phase 3 `setConditionalTokens`)"
    - "Cap-of-cap fee ceiling (`setMaxFeeRateBps` rejects > 1000 = Exchange's MAX_FEE_RATE_BIPS)"
    - "Nine-step `isValidSignature` flow with explicit Phase 5 insertion point at step 8 (append-only contract)"
key-files:
  created:
    - test/unit/mocks/MockExchange.sol
    - test/unit/VaultExchangeConfig.t.sol
    - test/unit/VaultEip1271.t.sol
  modified:
    - src/PolymarketVault.sol
decisions:
  - "isValidSignature is external view — staticcall-safe by compiler enforcement (Pitfall 3)."
  - "Step 5 zero-checks tradingKey BEFORE ECDSA.recover comparison so a revoked role cannot validate via a malformed sig that recovers to address(0) (Pitfall 5)."
  - "setExchange revokes OLD allowances FIRST then grants NEW (Pitfall 6) — mirrors Phase 3 setConditionalTokens precedent."
  - "setMaxFeeRateBps caps at 1000 (Exchange's MAX_FEE_RATE_BIPS = Fees.sol line 7) — vault's owner cannot configure a ceiling looser than the Exchange's own."
  - "Step 8 of isValidSignature is a single-line marked insertion point for Phase 5 — Phase 5 must not reshape steps 1-7 or step 9."
  - "MockExchange records msg.sender per cancel call but does NOT implement matchOrders/settlement — Phase 7 fork tests cover that."
  - "Owner is the SOLE authority that can set Exchange address and fee cap; trading key has no path to either (T-04-09)."
  - "V2 CLOB API blob tolerance probe RESOLVED — per CONTEXT.md the V2 /order endpoint accepts a longer-than-65-byte signature for POLY_1271, so live validation is the design and REGR-01 (pre-registration) stays a v2 fallback only."
requirements-completed:
  - "CLOB-01 (offline)"
  - "CLOB-02"
  - "CLOB-04"
  - "CLOB-05"
metrics:
  duration: "12 min"
  completed: "2026-05-23"
  tasks: 2
  files: 4
  commits: 2
---

# Phase 4 Plan 2: Vault EIP-1271 isValidSignature + Exchange config Summary

**One-liner:** PolymarketVault becomes a working POLY_1271 maker — the 9-step `isValidSignature` view returns the EIP-1271 magic value for a well-formed order and `bytes4(0)` for every documented rejection path, with owner-only `setExchange` (revoke-then-grant allowance reconfig) and `setMaxFeeRateBps` (capped at the Exchange's own 1000 bps) on top, all proven by 24 offline unit tests including a real staticcall-safety assertion.

## What Was Built

| File | Role |
|------|------|
| `src/PolymarketVault.sol` (modified) | Three new state fields (`exchange`, `maxFeeRateBps`, `EIP1271_MAGIC_VALUE`), three new owner-only / view entrypoints (`setExchange`, `setMaxFeeRateBps`, `isValidSignature`), one new error (`FeeCapExceedsExchangeMax`), two new events (`ExchangeSet`, `MaxFeeRateBpsSet`), four new imports (`Order`, `SignatureType`, `OrderHashLib`, `IExchange`, OZ `ECDSA`) |
| `test/unit/mocks/MockExchange.sol` (new) | Call-recording test fixture — records `msg.sender` of every `cancelOrder` / `cancelOrders` / `incrementNonce` call; exposes `hashOrder(Order)` so unit tests can synthesise the EIP-712 hash the Exchange would pass into `isValidSignature` |
| `test/unit/VaultExchangeConfig.t.sol` (new) | 9 unit tests covering `setExchange` (access, event, allowance grant, revoke-on-reconfig, deferred grant, zero-address clears) and `setMaxFeeRateBps` (access, cap-of-cap, event+store) |
| `test/unit/VaultEip1271.t.sol` (new) | 15 unit tests covering the happy path, the **staticcall-safe** assertion via low-level `staticcall`, every rejection path (hash mismatch, wrong maker/signer/signatureType, paused, revoked trading key, wrong/malformed trading-key sig, unwhitelisted token, fee over cap), the trading-key rotation recovery (CLOB-05), the step-ordering proof, and the malformed-blob path |

## The 9 isValidSignature steps shipped

| Step | Check | Source line |
|------|-------|-------------|
| 1 | `(Order order, bytes tradingKeySig) = abi.decode(signature, (Order, bytes))` | `src/PolymarketVault.sol` decoding the calldata blob to memory |
| 2 | `OrderHashLib.hashOrder(order, exchange, block.chainid) == hash` (T-04-03 / Pitfall 2 — uses the configured `exchange`, NEVER `address(this)`) | step 2 |
| 3 | `order.maker == address(this) && order.signer == address(this) && order.signatureType == POLY_1271` | step 3 |
| 4 | `!paused` | step 4 |
| 5 | `tk = tradingKey; if (tk == address(0)) return bytes4(0); if (ECDSA.recover(hash, tradingKeySig) != tk) return bytes4(0);` — zero-check BEFORE recover (T-04-05 / Pitfall 5) | step 5 |
| 6 | `isTokenWhitelisted(order.tokenId)` (CLOB-02) | step 6 |
| 7 | `order.feeRateBps <= maxFeeRateBps` (CLOB-04 / T-04-10) | step 7 |
| 8 | **Phase 5 insertion point** — `// Step 8: [Phase 5 - price band + guardrails - insertion point; DO NOT add code here in Phase 4]` | step 8 marker — single-line comment |
| 9 | `return EIP1271_MAGIC_VALUE` (`0x1626ba7e`) | step 9 |

`grep -c "Step 8:" src/PolymarketVault.sol` returns 1 — the marker is present and unique, ready for Phase 5.

## Tests Added (24 offline)

`test/unit/VaultExchangeConfig.t.sol` — 9 tests:

1. `test_SetExchange_AccessControl` — owner can set; attacker AND trading key both rejected with `OwnableUnauthorizedAccount`.
2. `test_SetExchange_EmitsEvent` — first set emits `ExchangeSet(0, new)`.
3. `test_SetExchange_GrantsAllowances` — USDC `allowance` is `max` and CTF `isApprovedForAll` is true after configuring both integrations.
4. `test_SetExchange_RevokesOldAllowances` — reconfig zeroes the OLD exchange's USDC allowance and the CTF approval (Pitfall 6 — T-04-07).
5. `test_SetExchange_DeferredGrantWhenCollateralUnset` — setExchange succeeds and updates storage when collateral/CTF are still unset.
6. `test_SetExchange_ZeroAddressClearsIntegration` — `setExchange(address(0))` from a configured state revokes the old allowances and clears storage.
7. `test_SetMaxFeeRateBps_AccessControl` — owner can set; attacker AND trading key both rejected.
8. `test_SetMaxFeeRateBps_RejectAboveExchangeMax` — 1001 reverts `FeeCapExceedsExchangeMax(1001)`; 1000 is the inclusive boundary.
9. `test_SetMaxFeeRateBps_EmitsEventAndStores` — `MaxFeeRateBpsSet(0, 50)` event + storage update.

`test/unit/VaultEip1271.t.sol` — 15 tests:

1. `test_IsValidSignature_HappyPath` — well-formed order returns `0x1626ba7e`.
2. `test_IsValidSignature_StaticcallSafe` — low-level `staticcall` against `isValidSignature(bytes32,bytes)` succeeds and returndata decodes to `0x1626ba7e` (Pitfall 3 — the canonical no-SSTORE proof).
3. `test_IsValidSignature_RejectHashMismatch` — step 2 (T-04-03).
4. `test_IsValidSignature_RejectWrongMaker` — step 3.
5. `test_IsValidSignature_RejectWrongSigner` — step 3.
6. `test_IsValidSignature_RejectWrongSigType` — step 3.
7. `test_IsValidSignature_RejectWhenPaused` — step 4.
8. `test_IsValidSignature_RejectWhenTradingKeyRevoked` — step 5 (T-04-05 / Pitfall 5).
9. `test_IsValidSignature_RejectWrongTradingKeySig` — step 5 (CLOB-05).
10. `test_IsValidSignature_RejectMalformedTradingKeySig` — step 5; 65 zero bytes; the call either reverts or returns non-magic, both are acceptable per EIP-1271 (the Exchange's outer SignatureCheckerLib catches reverts).
11. `test_IsValidSignature_RejectUnwhitelistedToken` — step 6 (CLOB-02).
12. `test_IsValidSignature_RejectFeeOverCap` — step 7 (CLOB-04).
13. `test_IsValidSignature_TradingKeySigRecovers` — exercises `vm.sign(privKey, hash)`, rotates the trading key, and re-signs with the new key (CLOB-05 round trip).
14. `test_IsValidSignature_StepOrdering_TamperedOrderRejectsBeforeStorageReads` — compound-fail path AND isolated hash-only mismatch both reject.
15. `test_IsValidSignature_MalformedBlob_DoesNotPassMagic` — 32-byte payload that cannot decode to `(Order, bytes)` either reverts or returns non-magic.

## Pitfalls Covered

| Pitfall | Mitigation | Where it's enforced | Test that pins it |
|---------|------------|---------------------|-------------------|
| **3** — staticcall state-write revert | `isValidSignature` is `external view` (compiler-enforced no SSTORE / no non-view calls) | `src/PolymarketVault.sol` — function signature | `test_IsValidSignature_StaticcallSafe` performs a real low-level staticcall |
| **4** — ECDSA malleability | OZ `ECDSA.recover` rejects high-s by default (OZ 5.1.0) | `src/PolymarketVault.sol` — step 5 `ECDSA.recover` call | indirectly via `test_IsValidSignature_TradingKeySigRecovers` (vm.sign produces canonical sigs) |
| **5** — revoked-key bypass | Zero-check `tk == address(0)` BEFORE the `ECDSA.recover` comparison | `src/PolymarketVault.sol` — step 5 | `test_IsValidSignature_RejectWhenTradingKeyRevoked` — revokes the key and asserts non-magic |
| **6** — allowance retention on Exchange swap | `setExchange` revokes OLD allowances FIRST then grants NEW | `src/PolymarketVault.sol::setExchange` | `test_SetExchange_RevokesOldAllowances` — asserts old USDC allowance is 0 AND old ERC-1155 approval is false after reconfig |
| **7** — USDC approve-from-non-zero revert | `SafeERC20.forceApprove` (already in use for setConditionalTokens) | `src/PolymarketVault.sol::setExchange` | covered structurally — `setExchange` reuses `forceApprove`; reconfig test exercises it twice |

## Decisions Made

- **`isValidSignature` is `external view`** — compiler-enforced staticcall safety (Pitfall 3 mechanical guard). The function MUST stay `view` forever; changing to `nonpayable` silently rejects every order at the Exchange's staticcall.
- **Step 5 zero-checks `tradingKey` BEFORE `ECDSA.recover`** — Pitfall 5 mitigation. Without this guard, a malformed sig that recovers to `address(0)` would equal the revoked `tradingKey` and validate arbitrary orders.
- **`setExchange` revokes OLD allowances FIRST** — Pitfall 6 / T-04-07 mitigation. Without revoke-first, a swapped-out Exchange retains a max USDC allowance and a compromised old Exchange could later drain the vault.
- **`setMaxFeeRateBps` caps at 1000** — the Exchange's own `MAX_FEE_RATE_BIPS = 1000` (verified at `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Fees.sol` line 7). Cap-of-cap prevents the vault owner from configuring a ceiling looser than the Exchange's own structural ceiling.
- **Step 8 of isValidSignature is a single-line marked Phase 5 insertion point** — Phase 5 must extend the function APPEND-ONLY at this comment; steps 1-7 and step 9 are frozen.
- **MockExchange is call-recording only** — no `matchOrders`, no signature validation, no settlement. Phase 7 fork tests cover the full match flow.
- **V2 CLOB API probe RESOLVED** — per CONTEXT.md the V2 `/order` endpoint accepts a longer-than-65-byte signature blob for POLY_1271. Live validation is the design; REGR-01 (on-chain pre-registration) stays a documented v2 fallback only and is NOT built in this plan.

## Deviations from Plan

### Auto-fixed Issues

**1. [Rule 3 - Blocking] `IConditionalTokens` does not expose `setApprovalForAll`**
- **Found during:** Task 1 GREEN — `forge build` after wiring `setExchange`.
- **Issue:** The first compile failed with `Error (9582): Member "setApprovalForAll" not found or not visible after argument-dependent lookup in contract IConditionalTokens`. The narrow `IConditionalTokens` interface (Phase 1 / Plan 04-01) deliberately exposes only the five CTF entrypoints the vault calls — `setApprovalForAll` is an ERC-1155 base method and not on the interface.
- **Fix:** Cast `conditionalTokens` to `IERC1155` at the call sites inside `setExchange`. The CTF IS an ERC-1155 (the Gnosis CTF inherits from ERC-1155), so the cast is correct; the Phase 3 `setConditionalTokens` setter does not need this cast because it only calls `IERC20.forceApprove` on `collateral`, not `setApprovalForAll` on the CTF.
- **Files modified:** `src/PolymarketVault.sol` (within Task 1).
- **Committed:** within the Task 1 commit (`f016b77`).

**2. [Rule 3 - Blocking] Em-dash in Solidity string literal**
- **Found during:** Task 2 RED — `forge build` after writing `VaultEip1271.t.sol`.
- **Issue:** Solidity 0.8.x rejects non-ASCII characters inside regular `"..."` string literals (`Error (8936): Invalid character in string`). One assertion message in the staticcall-safe test contained an em-dash (`—`).
- **Fix:** Replaced the em-dash with a hyphen-minus inside the literal. NatSpec `///` comments and inline `//` comments tolerate UTF-8 freely, so other em-dashes throughout the file remained.
- **Files modified:** `test/unit/VaultEip1271.t.sol` (within Task 2).
- **Committed:** within the Task 2 commit (`4661865`).

**3. [Rule 3 - Compiler-warning hygiene] Test function marked `public` instead of `public view`**
- **Found during:** Task 2 GREEN — `forge build` after adding `isValidSignature`.
- **Issue:** `test_IsValidSignature_RejectMalformedTradingKeySig` did not modify state (it only uses `staticcall`), so the compiler emitted `Warning (2018): Function state mutability can be restricted to view`. The Task 1 acceptance criterion "no warnings on edited files" applies to Task 2 as well.
- **Fix:** Added `view`.
- **Files modified:** `test/unit/VaultEip1271.t.sol` (within Task 2).
- **Committed:** within the Task 2 commit (`4661865`).

### Architectural Changes

None.

### Auth Gates

None — fully offline test suite.

## Files Modified

### Created

- `test/unit/mocks/MockExchange.sol` — 80 lines
- `test/unit/VaultExchangeConfig.t.sol` — 208 lines
- `test/unit/VaultEip1271.t.sol` — 297 lines

### Modified

- `src/PolymarketVault.sol` — +186 lines (state, errors, events, two setters, `isValidSignature`)

## Commits

| Task | Commit | Subject |
|------|--------|---------|
| 1 | `f016b77` | `feat(04-02): add setExchange + setMaxFeeRateBps + MockExchange (Pitfalls 6/7)` |
| 2 | `4661865` | `feat(04-02): implement isValidSignature 9-step EIP-1271 view + unit suite` |

## Verification Results

- `forge build` → `Compiler run successful!` (no warnings on edited files).
- `forge test --match-path "test/unit/VaultExchangeConfig.t.sol" -vv` → 9 passed, 0 failed.
- `forge test --match-path "test/unit/VaultEip1271.t.sol" -vv` → 15 passed, 0 failed.
- Full default `forge test` → 82 tests pass, 0 failed (24 new + 58 prior to Phase 4 + 0 regressions).
- `grep -c "external view returns (bytes4)" src/PolymarketVault.sol` → 1 (compiler-enforced Pitfall 3 guard).
- `grep -c "EIP1271_MAGIC_VALUE" src/PolymarketVault.sol` → 4 (constant decl + return site + 2 docstring mentions; ≥ 2 required).
- `grep -c "Step 8:" src/PolymarketVault.sol` → 1 (Phase 5 insertion point present).
- `grep -cE "if \(tk == address\(0\)\)" src/PolymarketVault.sol` → 1 (Pitfall 5 zero-check before recover).
- `grep -c "forceApprove(oldExchange, 0)" src/PolymarketVault.sol` → 1 (Pitfall 6 revoke-first).
- `grep -c "setApprovalForAll(oldExchange, false)" src/PolymarketVault.sol` → 1.
- `grep -c "exchange = newExchange" src/PolymarketVault.sol` → 1.
- `grep -c "if (newCap > 1000)" src/PolymarketVault.sol` → 1 (cap-of-cap gate).
- `grep -c "EIP1271_MAGIC_VALUE = 0x1626ba7e" src/PolymarketVault.sol` → 1.
- `grep -c "OrderHashLib.hashOrder" src/PolymarketVault.sol` → 1 (only inside isValidSignature step 2).

## Requirements Completed

- **CLOB-01 (offline)** — `isValidSignature(bytes32,bytes)` implemented as a 9-step `external view`; the happy path returns `0x1626ba7e` and every rejection path returns `bytes4(0)`. The byte-for-byte parity against the live Polygon CTFExchange is Plan 03's fork test (orchestrator runs it).
- **CLOB-02** — step 6 of `isValidSignature` rejects an order whose `tokenId` is not on the whitelist; reuses Phase 2's `isTokenWhitelisted`.
- **CLOB-04** — step 7 rejects `feeRateBps > maxFeeRateBps`; `setMaxFeeRateBps` is owner-only and caps at 1000 bps (Exchange's `MAX_FEE_RATE_BIPS`).
- **CLOB-05** — step 5 rejects when `tradingKey == address(0)` or `ECDSA.recover(hash, tradingKeySig) != tradingKey`. The trading-key recovery + rotation test exercises the round trip.

## Open Items / Notes for Plan 03

- Plan 03 wires `cancelOrders(Order[])` and `incrementNonce()` passthrough (CLOB-06) on top of the `exchange` storage Plan 02 added. Both callable by owner OR trading key. The unused `IExchange` import added in `src/PolymarketVault.sol` by Plan 02 is for that consumption.
- Plan 03 writes `test/integration/OrderHashParity.t.sol` — the Polygon-fork parity test (`OrderHashLib.hashOrder(o, realExchange, 137) == CTFExchange(realExchange).hashOrder(o)`). Executor writes; orchestrator runs with `POLYGON_RPC_URL`.
- Plan 03 extends `test/unit/VaultAccessControl.t.sol` with the four new external mutators introduced in Phase 4 (`setExchange`, `setMaxFeeRateBps`, plus the Plan 03 `cancelOrders` + `incrementNonce`) — WTHD-03 enumeration extension.

## Self-Check: PASSED

All four created files exist on disk (`MockExchange.sol`, `VaultExchangeConfig.t.sol`, `VaultEip1271.t.sol`, `04-02-SUMMARY.md`); `src/PolymarketVault.sol` modified as documented; both task commits (`f016b77`, `4661865`) present in `git log --oneline -5`.
