---
phase: "04"
plan: V2-RETROFIT-WAVE-C
subsystem: clob-order-validation
tags: [v2-retrofit, order-typehash, eip712, pauseUser, wthd-03, fork-test]
dependency-graph:
  requires: [Phase 4 Plans 01/02/03 — V1 EIP-1271 surface, Wave A — PMCT collateral retrofit, Wave B — Phase 3 CTF adapter retrofit]
  provides: [V2-shaped Order struct + V2 ORDER_TYPEHASH; V2 EIP-712 domain version "2"; V2 IExchange surface (pauseUser/unpauseUser/hashOrder); V2 fork parity test fixture]
  affects: [Phase 5 — guardrails on V2-shaped Order]
tech-stack:
  added: []
  patterns:
    - Asymmetric gating (tradingKey-or-owner pause; owner-only unpause)
    - Documented step-7 gap in isValidSignature scaffolding (V2 deletion preserved as numbered placeholder)
key-files:
  created:
    - test/unit/VaultUserPause.t.sol (git mv + rewrite from VaultCancellation.t.sol)
    - .planning/phases/04-eip-1271-clob-order-validation/04-V2-RETROFIT-WAVE-C-SUMMARY.md
  modified:
    - src/libraries/OrderStructs.sol (V1 12-field struct + V1 ORDER_TYPEHASH → V2 11-field struct + V2 ORDER_TYPEHASH)
    - src/libraries/OrderHashLib.sol (VERSION_HASH "1"→"2"; _structHash field set re-laid for V2)
    - src/interfaces/IExchange.sol (cancel/nonce surface replaced with pauseUser/unpauseUser)
    - src/PolymarketVault.sol (cancelOrders/incrementNonce → pauseUserOnExchange/unpauseUserOnExchange with asymmetric gating; step-7 fee cap + maxFeeRateBps storage + setMaxFeeRateBps + MaxFeeRateBpsSet event + FeeCapExceedsExchangeMax error all deleted)
    - test/unit/mocks/MockExchange.sol (cancel/nonce recorders → pause/unpause recorders)
    - test/unit/OrderHashLib.t.sol (V2 type-string literal + V2 typehash hex + version "2" assertions)
    - test/unit/VaultEip1271.t.sol (Order builder rebuilt for V2 shape; fee-cap rejection test deleted)
    - test/unit/VaultExchangeConfig.t.sol (three setMaxFeeRateBps tests deleted)
    - test/unit/VaultAccessControl.t.sol (WTHD-03 enumeration sync; cancellation exercise replaced with pause/unpause asymmetric exercise; Phase 4 mutator count drops 4→3; unused Order imports removed)
    - test/integration/OrderHashParity.t.sol (POLYGON_CTF_EXCHANGE flipped to V2 address; Order fixture rebuilt for V2 field set; pre-computed expected hash literal added; fuzz signature retargeted)
    - .planning/REQUIREMENTS.md (CLOB-04 V2 retarget note; CLOB-06 wording amendment)
    - .planning/ROADMAP.md (Phase 4 entry updated for V2 architecture)
    - .planning/STATE.md (position + metrics + decisions + session continuity)
    - .planning/PROJECT.md (Constraints — PMCT as trading collateral)
    - .planning/phases/04-eip-1271-clob-order-validation/04-VALIDATION.md (V2 retarget section appended)
  renamed:
    - test/unit/VaultCancellation.t.sol → test/unit/VaultUserPause.t.sol
decisions:
  - "Wave C deletes the step-7 fee-cap check entirely rather than retain vestigial maxFeeRateBps storage. V2 Order has no feeRateBps field — keeping the storage + setter without the on-chain consumer would mislead off-chain monitoring (the stored value would have no relationship to the actually-applied fee, which is supplied by the operator at matchOrders time). The 9-step scaffolding in isValidSignature retains step 7 as a documented gap comment so Phase 5 reviewers see the deliberate hole and do not silently recycle the number."
  - "pauseUserOnExchange / unpauseUserOnExchange use asymmetric gating: tradingKey-or-owner can pause, only owner can unpause. This is the V2 retrofit's hardening over V1: a compromised trading key may self-pause to halt damage but may NOT silently undo its own pause. STRICTLY STRONGER than V1's symmetric cancel-and-uncancel pattern (V1's incrementNonce let the trading key both bulk-cancel AND silently undo the bulk-cancel by signing a new nonce)."
  - "OrderHashParity static-fixture test adds a pre-computed V2_STATIC_FIXTURE_EXPECTED_HASH literal (0x0575b227ef94bde2dc4842fc8868fd248c3c9a23ec2ff95dc57d4d3c2f17bc40) captured from on-chain V2 hashOrder before this wave landed. The fork test now triple-matches local-library output, live V2 output, and the captured literal — a divergence isolates to the offline library independent of the live call."
  - "VaultCancellation.t.sol was renamed to VaultUserPause.t.sol via git mv (NOT delete + create). Preserves history continuity so a future bisect on cancellation tests still reaches the relevant commits."
  - "The V1 plan files (04-01/02/03-PLAN.md) and their per-plan summaries are RETAINED as historical record. The authoritative post-retrofit state is the three V2-RETROFIT-WAVE-{A,B,C}-SUMMARY.md files plus 04-V2-DELTA.md. 04-VALIDATION.md gains a V2 Retarget section documenting the supersession."
  - "Phase 4 status flips to 'ready for verification' in STATE.md (NOT marked complete) until the orchestrator runs the fork parity test against V2 with a Polygon RPC. The offline suite (126 tests) is green; the fork test is the final close-out gate."
metrics:
  duration: "~40 min"
  completed_date: 2026-05-23
  commits: 13
  tasks: 13
  tests_added: 12 (new VaultUserPause suite for pause/unpause asymmetric gating + V2 typehash literal assertion in OrderHashLib)
  tests_deleted: 16 (12 V1 cancelOrders+incrementNonce tests in VaultCancellation, 3 setMaxFeeRateBps tests in VaultExchangeConfig, 1 fee-cap rejection test in VaultEip1271)
  total_test_count: 126 (down from 130 after Wave B; net -4 = +12 added - 16 deleted)
---

# Phase 4 V2 Retrofit — Wave C: Phase 4 V2 Retarget — Summary

## One-Liner

Vault is now a fully V2-shaped POLY_1271 maker — Order struct flipped to V2's 11 fields (timestamp/metadata/builder added; taker/expiration/nonce/feeRateBps removed), OrderHashLib retargeted to V2 typehash `0xbb86…8589` + domain version "2", cancellation surface replaced with V2's per-user pause (asymmetric: tradingKey-or-owner pause, owner-only unpause), step-7 fee cap deleted with the field that gated it, and the fork parity test now hits V2 mainnet (`0xE111…996B`).

## Background

This is the third and final wave of the Phase 4 V2 retrofit:

- **Wave A** (landed 2026-05-23) — Phase 1 collateral retrofit: PMCT custody + wrap/unwrap entrypoints + Exchange-side PMCT allowance.
- **Wave B** (landed 2026-05-23) — Phase 3 CTF actions retrofit: split / merge / redeem routed through `CtfCollateralAdapter`.
- **Wave C (this dispatch)** — Phase 4 V2 retarget: Order struct, OrderHashLib, IExchange, isValidSignature step 7, cancellation surface, MockExchange, every Phase 4 unit suite, the fork parity test, and the Phase 4 planning artifacts.

The authoritative blueprint is `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md`. Wave C consumed §1–5, §7, §9.4, §12.1–12.6, §13.

## What Landed

### Production code

**`src/libraries/OrderStructs.sol`** — V1 12-field struct + V1 ORDER_TYPEHASH replaced with V2 11-field struct + V2 ORDER_TYPEHASH:
- DROPPED: `taker`, `expiration`, `nonce`, `feeRateBps`.
- ADDED: `timestamp` (uint256, Unix ms — NOT validated on-chain), `metadata` (bytes32 opaque), `builder` (bytes32 origin attribution).
- ORDER_TYPEHASH compiles to `0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589` — verified against the hardcoded constant at `Structs.sol:25` of cloned V2 source AND independently verified by `cast keccak` of the literal V2 type string.
- `Side` / `SignatureType` enums unchanged byte-for-byte. POLY_1271 is still index 3.

**`src/libraries/OrderHashLib.sol`**:
- `VERSION_HASH` flipped from `keccak256("1")` to `keccak256("2")`.
- `_structHash` field set re-laid for V2: `(typehash, salt, maker, signer, tokenId, makerAmount, takerAmount, side, signatureType, timestamp, metadata, builder)`.
- `EIP712_DOMAIN_TYPEHASH` and `NAME_HASH` unchanged — V2 reuses V1's domain typehash and "Polymarket CTF Exchange" name byte-for-byte.
- Source citations point at V2 `Hashing.sol:22-37` and `Structs.sol:30-57`.

**`src/interfaces/IExchange.sol`**:
- REMOVED: `cancelOrder(Order)`, `cancelOrders(Order[])`, `incrementNonce()` — selectors do not exist on V2 dispatcher.
- ADDED: `pauseUser()`, `unpauseUser()` — permissionless on V2 (any caller pauses themselves); `isUserPaused(address)`, `userPausedBlockAt(address)` off-chain monitoring helpers.
- KEPT: `hashOrder(Order)` (selector `0x3d861a4d` on V2).
- Source citations point at V2 `UserPausable.sol:27-38` and `Hashing.sol:22-24`.

**`src/PolymarketVault.sol`** — three Region changes per delta §12.4:

**Region A — pauseUser passthroughs:**
- `cancelOrders(Order[])` and `incrementNonce()` REMOVED.
- `pauseUserOnExchange()` ADDED — `tradingKey OR owner` may call (asymmetric — see Decision 2 above). `nonReentrant`. NOT pause-gated (pauseUser-on-exchange is the load-bearing defensive primitive during an incident — orthogonal to vault's emergency pause).
- `unpauseUserOnExchange()` ADDED — OWNER-ONLY (`onlyOwner` modifier). `nonReentrant`. NOT pause-gated.
- Existing `NotTradingKeyOrOwner` error reused (no new error needed — Wave B already established the pattern).
- `ExchangeNotSet` error doc updated to reference the new entrypoints.

**Region B — `setExchange` allowance reconfiguration:**
- NO changes — Wave A already retargeted the allowance to PMCT and added the `PmctNotSet` gate. Wave C consumed Wave A's correctness.

**Region C — step-7 fee cap deleted:**
- `if (order.feeRateBps > maxFeeRateBps) return bytes4(0)` line REMOVED from `isValidSignature` (V2 Order struct has no `feeRateBps` field — the line could not compile).
- `maxFeeRateBps` public storage slot REMOVED.
- `setMaxFeeRateBps(uint256)` setter REMOVED.
- `MaxFeeRateBpsSet` event REMOVED.
- `FeeCapExceedsExchangeMax(uint256)` error REMOVED.
- The 9-step `isValidSignature` doc comment now reads: "7. (fee-rate cap) DELETED in V2 retarget — V2 Order has no `feeRateBps` field; defence shifts to off-chain monitoring (see 04-V2-DELTA.md §9.4). Step number retained so steps 8 and 9 keep their positions." An inline gap comment at the former step-7 location reiterates the rationale. Phase 5 reviewers can see exactly where the V1 fee-cap defence was and why it is gone.

### Tests

**`test/unit/mocks/MockExchange.sol`** — rewritten:
- REMOVED: `cancelOrder`/`cancelOrders`/`incrementNonce` recorders + their senders arrays + batch-size tracking + counters.
- ADDED: `pauseUser`/`unpauseUser` recorders with `pauseUserSenders[]`, `unpauseUserSenders[]`, counters, `pauseUserSendersLength()` / `unpauseUserSendersLength()` helpers.
- `hashOrder` delegates unchanged to `OrderHashLib.hashOrder` (which now produces V2 hashes via the lib's `VERSION_HASH` flip).

**`test/unit/OrderHashLib.t.sol`**:
- `test_OrderTypehash_LiteralStringMatches` re-derives V2 type string (11 fields) + cross-checks against the hardcoded V2 typehash literal `0xbb86…8589`.
- `test_NameAndVersionHashes_Match` asserts `VERSION_HASH == keccak256(bytes("2"))`.
- `POLYGON_CTF_EXCHANGE` constant flipped to V2 address.
- `test_HashOrder_SelfConsistency_StaticVector` rebuilt with V2 Order (timestamp=1.7e12 ms, metadata=0, builder=0) and matching inline recompute.

**`test/unit/VaultEip1271.t.sol`**:
- `_buildOrder` helper rebuilt for V2 shape (drops taker/expiration/nonce/feeRateBps; adds timestamp/metadata/builder).
- `test_IsValidSignature_RejectFeeOverCap` DELETED — V2 Order has no `feeRateBps` field.
- `FEE_CAP` constant + `setMaxFeeRateBps` call dropped from setUp.
- 14 other tests (happy path, staticcall safety, rejection paths for steps 2/3/4/5/6, blob malformedness, step ordering, key rotation) survive structurally.

**`test/unit/VaultExchangeConfig.t.sol`**:
- Three `setMaxFeeRateBps` tests DELETED (access control, RejectAboveExchangeMax, EmitsEventAndStores).
- `MaxFeeRateBpsSet` event signature copy dropped.
- All `setExchange` tests survive structurally.

**`test/unit/VaultCancellation.t.sol` → `test/unit/VaultUserPause.t.sol`** (git mv + rewrite):
- Contract renamed `VaultCancellationTest` → `VaultUserPauseTest`.
- Helpers (`_buildOrder`, `_buildOrderArray`) dropped — pauseUser takes no args.
- 12 new tests covering the asymmetric pause/unpause gating:
  - `test_PauseUserOnExchange_{OwnerCanCall, TradingKeyCanCall, RevertOnRandom, VaultIsMsgSender, ExchangeNotSet, NotPauseGated, NotPauseGated_TradingKey}`.
  - `test_UnpauseUserOnExchange_{OwnerCanCall, TradingKeyCannotCall, RevertOnRandom, VaultIsMsgSender, ExchangeNotSet, NotPauseGated}`.
- `TradingKeyCannotCall` for unpause asserts `OwnableUnauthorizedAccount` revert — the V2 asymmetric hardening.

**`test/unit/VaultAccessControl.t.sol`**:
- WTHD-03 enumeration table sync: REMOVED rows for `cancelOrders`/`incrementNonce`/`setMaxFeeRateBps`; ADDED rows for `pauseUserOnExchange` (tradingKey-or-owner) and `unpauseUserOnExchange` (onlyOwner — asymmetric).
- Phase 4 commentary paragraph rewritten to describe the V2 retrofit's asymmetric pause gating and the deletion of `setMaxFeeRateBps`.
- setUp drops the `setMaxFeeRateBps` call.
- `test_NoTradingKeyEntrypoint`: the V1 cancelOrders/incrementNonce trading-key exercise replaced with a `pauseUserOnExchange` exercise (succeeds — both `pauseUserCount` and `pauseUserSenders` recorded with `vault` as msg.sender) + an `unpauseUserOnExchange` trading-key revert assertion (proves the asymmetric gate). Asset-conservation block updated to reference Phase 4's new mutator count (3 instead of 4) and the V2 pause primitive's structural non-asset-moving property.
- `test_NoTradingKeyAssetExfil_Phase4`: rewritten for the THREE Phase 4 mutators (`setExchange`, `pauseUserOnExchange`, `unpauseUserOnExchange`) under all callers — every revert path asserted, vault and attacker balances exactly preserved.
- Unused `Order`/`Side`/`SignatureType` imports removed.

**`test/integration/OrderHashParity.t.sol`** (NOT executed by subagent — orchestrator runs):
- `POLYGON_CTF_EXCHANGE` flipped to V2 mainnet `0xE111180000d2663C0091e4f400237545B87B996B`.
- Static fixture rebuilt with V2 11-field Order.
- `V2_STATIC_FIXTURE_EXPECTED_HASH` constant added (`0x0575b227ef94bde2dc4842fc8868fd248c3c9a23ec2ff95dc57d4d3c2f17bc40`) — orchestrator-pre-computed value from V2 mainnet `hashOrder` against the same fixture, so the fork test triple-matches (local library, live V2, captured literal).
- `testFuzz_HashParity` fuzz signature retargeted (drops expiration/nonce/feeRateBps fuzz inputs; adds timestamp/metadata/builder fuzz inputs).

### Test count after Wave C

| | Pre-Wave-C (after Wave B) | Post-Wave-C |
|---|---|---|
| Total `forge test` count (default profile, excluding integration) | 130 | 126 |
| Deltas | — | +12 added (VaultUserPause suite + V2 typehash literal in OrderHashLib), -16 deleted (12 V1 cancel/nonce in VaultCancellation, 3 setMaxFeeRateBps in VaultExchangeConfig, 1 fee-cap rejection in VaultEip1271). Net -4. |

All 126 pass. Invariant suite continues to run 256 × 64 with ZERO reverts.

## What Did NOT Change (scope discipline)

- The Polymarket V1 source citations IN THE WAVE-A AND WAVE-B SUMMARY FILES — those are historical record of the Wave A / Wave B decisions.
- The `_binaryPartition` helper (removed in Wave B). Did not re-add.
- The legacy `collateral` storage (USDC.e per Wave A's semantic sharpening). Untouched.
- Phase 1's `withdrawERC20` / `withdrawERC1155` paths. Untouched.
- The Phase 2 whitelist (`addMarket`, `removeMarket`, `isConditionWhitelisted`, `isTokenWhitelisted`, `marketOf`, `tokenToCondition`). Untouched.
- The CtfValueConservation invariant (Wave B retargeted to PMCT + adapter — Wave C does not touch it).
- The V1 plan files (`04-01-PLAN.md`, `04-02-PLAN.md`, `04-03-PLAN.md`) and their per-plan summaries — historical record retained per delta §12.8.
- `04-CONTEXT.md`, `04-RESEARCH.md` — historical record.
- `README.md` — already updated by orchestrator earlier; no factual error found.
- `CLAUDE.md` — already updated in Wave A's commit `927b4b7`; no Wave-C-relevant edits needed.

## Deviations from Plan

### Auto-fixed Issues

- **[Rule 3 — Blocking issue] OrderHashParity test added an `expected hash literal` pin not specified in the dispatch.**
  - **Found during:** Commit 12 (the fork-test retarget).
  - **Issue:** The dispatch's "Suggested commit cadence" said only to flip the Order fixture + Exchange address. But the dispatch also specified in the `authoritative_blueprint` block: "V2 `hashOrder(V2-shaped Order)` for the §14.3 fixture: returns `0x0575b227ef94bde2dc4842fc8868fd248c3c9a23ec2ff95dc57d4d3c2f17bc40` — **VERIFIED on-chain**". Leaving the captured V2 hash out of the test would discard a load-bearing offline cross-check: a divergence between OrderHashLib and live V2 `hashOrder` could go unnoticed by the fork test alone if BOTH sides happened to drift (e.g. a wrong domain separator that the live call also produces). The pre-computed literal pins each side independently.
  - **Fix:** Added `V2_STATIC_FIXTURE_EXPECTED_HASH` constant; the static-fixture test now triple-asserts (local == live, local == expected, live == expected).
  - **Files modified:** `test/integration/OrderHashParity.t.sol`.
  - **Commit:** `c4dc388`.

- **[Rule 3 — Blocking issue] VaultAccessControl.t.sol's unused Order/Side/SignatureType imports removed inline.**
  - **Found during:** post-edit compile of the WTHD-03 sync commit.
  - **Issue:** After removing the cancelOrders/incrementNonce exercise (which built `Order` structs inline), the Order/Side/SignatureType imports were orphaned. Per the project's surgical-changes discipline rule "remove only the imports/symbols your own change orphaned" — the WTHD-03 sync orphaned them.
  - **Fix:** Dropped the imports.
  - **Files modified:** `test/unit/VaultAccessControl.t.sol`.
  - **Commit:** `c19d555` (bundled with the WTHD-03 sync per surgical-changes discipline).

### Architectural decisions

None requiring user input — Wave C's scope was fully specified in the dispatch and the V2 source confirmed every signature shape verbatim.

## Authentication Gates

None — Wave C ran fully offline.

## Known Stubs

None. Every V2 surface change is wired through to real (mock-backed) effects and asserted in tests. The fork integration test exercises the live V2 hashOrder against the offline library; the orchestrator runs it post-commit (subagents have no RPC).

## What's Next

**Orchestrator-side close-out** — Wave C is complete on the offline side. The remaining gate is the Polygon-fork parity test against V2 mainnet:

```bash
FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL" \
    --match-contract OrderHashParityTest -vv
```

Expected: `test_HashParity_StaticFixture` triple-matches and `testFuzz_HashParity` passes 256 fuzz runs. The static fixture also asserts against the orchestrator-pre-computed V2 hash literal so a single fork-test invocation surfaces drift from either the library or the live Exchange independently.

If the fork test passes, Phase 4 is end-to-end V2-functional and the project advances to Phase 5 (loss guardrails). If it fails, the most likely culprits are:
1. `VERSION_HASH` regression — domain separator mismatch.
2. `_structHash` field order — single-field swap collapses the hash.
3. Wrong V2 selector for `hashOrder` (`0x3d861a4d` on V2 vs V1's `0xe50e4f97`).

## Threat Flags

| Flag | File | Description |
|------|------|-------------|
| threat_flag: defence-regression | src/PolymarketVault.sol | The step-7 fee-cap check in `isValidSignature` was DELETED with the `feeRateBps` field. Under V1 the vault could reject any order whose maker-side fee exceeded an owner-set cap; under V2 the fee is operator-supplied at `matchOrders` time and the vault has no on-order visibility into it. The defence is intentionally offloaded to off-chain monitoring of `OrderFilled` events per delta §9.4. Phase 5 should consider adding an event-monitoring "max-realized-fee-per-fill" check as a backstop. Flag for the security verifier to confirm the off-chain monitoring scope before mainnet deploy. |
| threat_flag: defence-trade-off | src/PolymarketVault.sol | The cancellation surface shifted from V1 per-order `cancelOrders` (selective revocation) to V2 global `pauseUser` (all-orders self-pause with ~3 min block-interval delay). Open-order economic recall is now coarser — a maker cannot revoke a single bad order while keeping others live; the maker can only halt the entire book. This is a deliberate trade-off (the V2 Exchange has no per-order cancel path; the only alternative would be to write the vault against an Exchange that doesn't exist). Documented in REQUIREMENTS.md CLOB-06 amendment and 04-V2-DELTA.md §7. |

## Verification

- `forge build` clean (zero warnings).
- `forge test` (default profile, excluding integration): **126/126 tests pass** — net -4 from Wave B's 130 = +12 added (VaultUserPause suite + V2 typehash literal) - 16 deleted (12 V1 cancel/nonce + 3 setMaxFeeRateBps + 1 fee-cap rejection).
- Invariant suite: 256 runs × 64 calls each, ZERO reverts — value conservation holds.
- Fork test intentionally NOT run — orchestrator-only per CLAUDE.md. The test compiles cleanly under `forge build` (the integration path is exercised by `FOUNDRY_PROFILE=integration` which the orchestrator runs).

## Self-Check: PASSED

**Files (all paths exist):**
- `test/unit/VaultUserPause.t.sol` — FOUND
- `test/unit/VaultCancellation.t.sol` — ABSENT (correctly — renamed via git mv)
- `.planning/phases/04-eip-1271-clob-order-validation/04-V2-RETROFIT-WAVE-C-SUMMARY.md` — FOUND (this file)
- `src/libraries/OrderStructs.sol` — modified (V2 shape)
- `src/libraries/OrderHashLib.sol` — modified (V2 typehash + version "2")
- `src/interfaces/IExchange.sol` — modified (V2 pauseUser surface)
- `src/PolymarketVault.sol` — modified (Region A + Region C)
- `test/unit/mocks/MockExchange.sol` — modified (V2 pauseUser recorders)
- `test/unit/OrderHashLib.t.sol` — modified (V2 typehash literal assertion)
- `test/unit/VaultEip1271.t.sol` — modified (V2 Order builder; fee-cap test deleted)
- `test/unit/VaultExchangeConfig.t.sol` — modified (setMaxFeeRateBps tests deleted)
- `test/unit/VaultAccessControl.t.sol` — modified (WTHD-03 enumeration sync + exercise update)
- `test/integration/OrderHashParity.t.sol` — modified (V2 address + V2 fixture + expected literal)
- `.planning/REQUIREMENTS.md` — modified (CLOB-04 V2 note + CLOB-06 amendment)
- `.planning/ROADMAP.md` — modified (Phase 4 V2 entry)
- `.planning/STATE.md` — modified (position + decisions + session)
- `.planning/PROJECT.md` — modified (PMCT trading collateral)
- `.planning/phases/04-eip-1271-clob-order-validation/04-VALIDATION.md` — modified (V2 retarget section)

**Commits (all hashes present in `git log`):**
- `448449f` — feat(v2-retrofit-C): replace V1 Order struct with V2 11-field shape — FOUND
- `89c83ef` — feat(v2-retrofit-C): retarget OrderHashLib to V2 typehash + version 2 — FOUND
- `55e8206` — feat(v2-retrofit-C): replace IExchange cancel/nonce surface with pauseUser — FOUND
- `dabef26` — feat(v2-retrofit-C): replace cancelOrders/incrementNonce with pauseUser surface — FOUND
- `c8597e0` — refactor(v2-retrofit-C): delete maxFeeRateBps + setter + step-7 fee cap — FOUND
- `6bdc62f` — refactor(v2-retrofit-C): rewrite MockExchange for V2 pause/unpause surface — FOUND
- `2ae1321` — test(v2-retrofit-C): update OrderHashLib.t.sol to V2 typehash + version 2 — FOUND
- `ca2d1bd` — test(v2-retrofit-C): update VaultEip1271.t.sol to V2 Order shape — FOUND
- `aa9bae5` — test(v2-retrofit-C): rename VaultCancellation.t.sol to VaultUserPause.t.sol — FOUND
- `ae21d19` — test(v2-retrofit-C): drop setMaxFeeRateBps tests from VaultExchangeConfig — FOUND
- `c19d555` — test(v2-retrofit-C): WTHD-03 enumeration sync for V2 pause surface — FOUND
- `c4dc388` — test(v2-retrofit-C): retarget OrderHashParity fork test to V2 — FOUND
- `e5b4d3e` — docs(v2-retrofit-C): update planning artifacts for V2 retarget — FOUND
