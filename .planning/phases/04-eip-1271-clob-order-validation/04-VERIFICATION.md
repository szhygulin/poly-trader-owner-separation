---
phase: 04-eip-1271-clob-order-validation
verified: 2026-05-23T06:09:18Z
status: passed
score: 5/5 requirement IDs + 5/5 ROADMAP success criteria verified (V2 retarget acknowledged)
overrides_applied: 0
re_verification: false
v1_v2_retrofit_acknowledged: true
v1_v2_retrofit_summary: >
  Phase 4 went through a three-wave mid-execution retarget from Polymarket CTF
  Exchange V1 (0x4bFb…982E) to V2 (0xE111…996B, Quantstamp + Cantina audited
  March 2026). Original V1 implementation in commits 9849b9c..48090f8 was
  correct against the archived V1 source but V1's deployed bytecode lacks the
  POLY_1271 SignatureType variant. User authorized full V2 retrofit:
  Wave A (6b5d233..a3647b0) — Phase 1 collateral model: vault custodies PMCT
  via CollateralOnramp/Offramp; setExchange targets PMCT allowance.
  Wave B (7fa6dbb..aa5c4d6) — Phase 3 CTF actions: split/merge/redeem route
  through CtfCollateralAdapter.
  Wave C (448449f..480aca5) — Phase 4 V2 retarget: 11-field Order struct,
  V2 typehash 0xbb86…8589, V2 domain version "2", IExchange flipped from
  cancel/nonce to pauseUser/unpauseUser, asymmetric pause gating
  (trading-key-or-owner pause; owner-only unpause), step-7 fee cap deleted
  (V2 Order has no feeRateBps), MockExchange rewritten,
  VaultCancellation.t.sol renamed to VaultUserPause.t.sol, fork parity test
  retargeted to V2. Commit 3199431 surgically flipped [profile.integration]
  evm_version to "cancun" so V2's Cancun-era bytecode runs against the fork.
  The V1 plan files (04-01/02/03-PLAN.md) and V1 commits are retained as the
  authoritative migration trail; the post-retrofit truth lives in the three
  04-V2-RETROFIT-WAVE-{A,B,C}-SUMMARY.md files plus 04-V2-DELTA.md.
---

# Phase 4: EIP-1271 CLOB Order Validation — Verification Report

**Phase Goal:** The vault acts as a `POLY_1271` maker on the Polymarket CTF Exchange — orders are validated live against the on-chain whitelist, price/fee guards, and EIP-712 hash parity at settlement time, with no per-order on-chain registration.

**Verified:** 2026-05-23T06:09:18Z
**Status:** passed
**Re-verification:** No — initial verification (post V1→V2 retrofit close-out)

---

## V1 → V2 Retrofit Acknowledgement (Critical Context for Future Readers)

Phase 4 has TWO commit histories in this branch, both intentional and both
authoritative:

1. **V1 build** (commits 9849b9c..48090f8) — the original three-plan execution
   targeting the V1 CTF Exchange (`0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E`).
   This was correct against the V1 source in `/tmp/poly-research/ctf-exchange/`
   but the V1 mainnet bytecode panics on `signatureType = 3` (POLY_1271) —
   discovered post-build via an on-chain probe. V1 is archived and the vault
   cannot act as a POLY_1271 maker on V1 by design.

2. **V2 retrofit** (commits 6b5d233..480aca5, plus 3199431 evm_version flip) —
   user-authorized full retarget to V2 Exchange
   (`0xE111180000d2663C0091e4f400237545B87B996B`, Quantstamp + Cantina audited
   March 2026). Landed in three waves:

   | Wave | Commits | Scope |
   |------|---------|-------|
   | A | 6b5d233..a3647b0 | Phase 1 collateral retrofit (PMCT custody + wrap/unwrap entrypoints + PMCT-targeted Exchange allowance) |
   | B | 7fa6dbb..aa5c4d6 | Phase 3 CTF actions retrofit (split/merge/redeem routed through `CtfCollateralAdapter`) |
   | C | 448449f..480aca5 | Phase 4 V2 retarget proper (V2 Order, V2 typehash, V2 domain v2, IExchange pause surface, asymmetric gating, step-7 fee cap deleted, MockExchange rewrite, V2 fork parity) |

   Commit `3199431` (`fix(04): integration profile needs evm_version=cancun for V2 fork`)
   was the surgical foundry.toml change required so the fork EVM honors V2's
   Cancun-era MCOPY bytecode.

The V1 plan files (`04-01-PLAN.md`, `04-02-PLAN.md`, `04-03-PLAN.md`) and
their per-plan summaries are RETAINED as historical record. The authoritative
post-retrofit state lives in the three `04-V2-RETROFIT-WAVE-{A,B,C}-SUMMARY.md`
files plus `04-V2-DELTA.md`. The V1 plans' must_haves were superseded
in-place by the V2 retrofit; verification below maps the V2 implementation
back to the original phase goal and the ROADMAP success criteria.

`.planning/REQUIREMENTS.md` records the in-place scope amendments:
- **CLOB-04** — original "feeRateBps cap on order" → V2: defence shifts to
  off-chain monitoring of `OrderFilled` events; the vault implements every
  on-chain check the V2 Order structure permits. Treated as v1-complete.
- **CLOB-06** — original "vault can cancel its open orders and increment its
  Exchange nonce" → V2 amended: "vault can self-pause and self-unpause on
  the Exchange to invalidate all its open orders." (V2 has no per-order
  cancel and no NonceManager.)

---

## Goal Achievement

### Observable Truths (from ROADMAP Success Criteria + per-plan must_haves, V2-amended)

| # | Truth | Status | Evidence |
|---|-------|--------|----------|
| 1 | `OrderHashLib.hashOrder(order)` produces a hash identical to the live V2 Exchange's `hashOrder(order)` (ROADMAP SC1; CLOB-01 fork-parity side) | ✓ VERIFIED | Orchestrator-run fork test PASSED: `test_HashParity_StaticFixture` (gas 7704) + `testFuzz_HashParity` (257 runs, μ 7993 gas) against live V2 `0xE111…996B`. Triple-match: local lib == live V2 == pre-computed expected `0x0575b227ef94bde2dc4842fc8868fd248c3c9a23ec2ff95dc57d4d3c2f17bc40`. `test/integration/OrderHashParity.t.sol:67-90` (static), 100-129 (fuzz). V2 typehash literal asserted offline in `test/unit/OrderHashLib.t.sol:87-100` (`0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589`). |
| 2 | `isValidSignature(hash, blob)` is staticcall-safe (no state writes) and returns `0x1626ba7e` for a valid V2 order (ROADMAP SC2; CLOB-01 offline side) | ✓ VERIFIED | `src/PolymarketVault.sol:944` declares `function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4)` — compiler-enforced `view`. `test/unit/VaultEip1271.t.sol::test_IsValidSignature_StaticcallSafe` (PASS, gas 32411) performs real staticcall and asserts no revert + decoded `0x1626ba7e`. `test_IsValidSignature_HappyPath` (PASS, gas 30258) returns the magic value. `EIP1271_MAGIC_VALUE = 0x1626ba7e` at `src/PolymarketVault.sol:134`. |
| 3 | An order with non-whitelisted market, invalid trading-key ECDSA sig, wrong maker/signer/sigType, paused state, or revoked trading key causes `isValidSignature` to return `bytes4(0)` (ROADMAP SC3 — V2-amended: fee cap removed with the field; nine other rejection paths intact; CLOB-02 + CLOB-05) | ✓ VERIFIED | 12 of 14 tests in `VaultEip1271.t.sol` cover rejection paths, all PASS: `RejectHashMismatch`, `RejectWrongMaker`, `RejectWrongSigner`, `RejectWrongSigType`, `RejectWhenPaused`, `RejectWhenTradingKeyRevoked`, `RejectWrongTradingKeySig`, `RejectMalformedTradingKeySig`, `RejectUnwhitelistedToken`, `MalformedBlob_DoesNotPassMagic`, `StepOrdering_TamperedOrderRejectsBeforeStorageReads`, `TradingKeySigRecovers`. Step 7 fee-cap rejection test DELETED (V2 Order has no `feeRateBps`); the 9-step scaffolding retains step 7 as a documented gap (`src/PolymarketVault.sol:971-979`) so Phase 5 reviewers see the deliberate hole. |
| 4 | The vault can invalidate its open orders on the Exchange (ROADMAP SC4 — V2-amended from V1's per-order cancel + nonce to V2's per-user pause; CLOB-06 amended in-place) | ✓ VERIFIED | `pauseUserOnExchange()` at `src/PolymarketVault.sol:848` — `nonReentrant`, inline dual-caller gate `msg.sender != tradingKey && msg.sender != owner() → NotTradingKeyOrOwner`, `ExchangeNotSet` guard, calls `IExchange(exchange).pauseUser()`. `unpauseUserOnExchange()` at `src/PolymarketVault.sol:868` — `onlyOwner nonReentrant`, asymmetric hardening (compromised trading key cannot silently undo its own pause). 13 tests in `test/unit/VaultUserPause.t.sol` all PASS — owner/trading-key/random caller paths, vault-is-msg-sender assertion for both pause and unpause, ExchangeNotSet revert paths, NotPauseGated invariants. `IExchange` (`src/interfaces/IExchange.sol`) declares ONLY V2 surface: `pauseUser`, `unpauseUser`, `hashOrder(view)`, `isUserPaused`, `userPausedBlockAt`. V1's `cancelOrder`/`cancelOrders`/`incrementNonce` selectors are NOT in the interface (they don't exist on V2 dispatcher). |
| 5 | The V2 CLOB API probe outcome is documented and the architecture decision resolved before Phase 5 (ROADMAP SC5) | ✓ VERIFIED | Documented in `04-V2-RETROFIT-WAVE-C-SUMMARY.md` and `04-V2-DELTA.md`: V1 Exchange does not expose POLY_1271; V2 Exchange does and is fully audited. Decision: target V2 (`0xE111…996B`) for live POLY_1271 validation; REGR-01 (v2 fallback to on-chain order pre-registration) is NOT triggered. `.planning/REQUIREMENTS.md` flags REGR-01 as a v2 requirement only. |

**Score:** 5/5 ROADMAP success criteria verified (SC3 verified with the V2-documented amendment to drop the fee-cap rejection; SC4 verified against the V2-amended CLOB-06 wording).

### Required Artifacts (Three-Level + Data Flow)

| Artifact | Expected | Status | Details |
|----------|----------|--------|---------|
| `src/libraries/OrderStructs.sol` | V2 11-field Order struct + V2 ORDER_TYPEHASH | ✓ VERIFIED | Exists, substantive (120 lines), imported by `OrderHashLib`, `IExchange`, `PolymarketVault`, and all relevant tests. ORDER_TYPEHASH at line 48-50 is the V2 11-field literal string; cross-checked by test to equal hardcoded `0xbb86…8589`. Side / SignatureType enums (POLY_1271 = 3) byte-identical to V2 upstream. Wired via 6 callers (Read-checked via grep on the relevant test/src files). |
| `src/libraries/OrderHashLib.sol` | Pure library + V2 typehash + V2 domain version "2" | ✓ VERIFIED | Exists, substantive (95 lines). `VERSION_HASH = keccak256(bytes("2"))` at line 42. `_structHash` at line 64-81 encodes the 11 V2 fields in canonical order. `address(this)` count = 0 (Pitfall 2 guard intact). `hashOrder` parameterised by `(order, exchange, chainId)` — never `address(this)`. Wired into `PolymarketVault.isValidSignature` step 2 (line 951) and the fork parity test. |
| `src/interfaces/IExchange.sol` | V2 surface only (pauseUser/unpauseUser/hashOrder + view helpers) | ✓ VERIFIED | Exists, substantive (63 lines). Declares `pauseUser`, `unpauseUser`, `hashOrder` view, `isUserPaused`, `userPausedBlockAt`. V1's `cancelOrder` / `cancelOrders` / `incrementNonce` are NOT declared (only mentioned in NatSpec explaining the V2 retrofit). Wired into `PolymarketVault.pauseUserOnExchange` (line 851), `unpauseUserOnExchange` (line 870), and `OrderHashParity.t.sol`. |
| `src/PolymarketVault.sol` | V2 isValidSignature + V2 pauseUser passthroughs + setExchange targets PMCT allowance | ✓ VERIFIED | Exists, substantive (986 lines). `isValidSignature` at line 944 is `external view` returning `bytes4`. 9-step structure preserved (`Step 8: [Phase 5 - price band + guardrails - insertion point; DO NOT add code here in Phase 4]` at line 981; step 7 retained as documented V2-deletion comment at lines 971-979). `setExchange` at line 502 targets `IERC20(pmct).forceApprove(...)` (V2 retrofit — Wave A) with revoke-then-grant. `pauseUserOnExchange` (line 848, tradingKey-or-owner) + `unpauseUserOnExchange` (line 868, owner-only) — asymmetric gating. NO `cancelOrders`, NO `incrementNonce`, NO `maxFeeRateBps` / `setMaxFeeRateBps` / `MaxFeeRateBpsSet` / `FeeCapExceedsExchangeMax` (all confirmed absent via grep). |
| `test/unit/VaultEip1271.t.sol` | V2 Order shape + happy path + all rejection paths (minus deleted fee cap) | ✓ VERIFIED | 14 tests, all PASS. `_buildOrder` helper rebuilt for V2 shape (timestamp/metadata/builder; no taker/expiration/nonce/feeRateBps). Fee-cap rejection test correctly deleted. Staticcall-safety test exercises real low-level staticcall. |
| `test/unit/VaultUserPause.t.sol` | Asymmetric pause/unpause gating coverage (renamed from VaultCancellation.t.sol) | ✓ VERIFIED | 13 tests, all PASS. Owner/tradingKey/random callers for pause; owner-only for unpause; trading-key revert assertion for unpause (`OwnableUnauthorizedAccount`); vault-is-msg-sender assertions; ExchangeNotSet revert paths; NotPauseGated invariants. File renamed via `git mv` (commit `aa9bae5`) preserving history. |
| `test/unit/VaultAccessControl.t.sol` | WTHD-03 enumeration extended with V2 mutators; trading-key asset-exfil test covers Phase 4 mutators | ✓ VERIFIED | Enumeration table (lines 242-271) lists `setExchange` (onlyOwner), `pauseUserOnExchange` (tradingKey-or-owner), `unpauseUserOnExchange` (onlyOwner), `isValidSignature` (external view), plus all Wave A / Wave B mutators. Phase 4 commentary paragraph (lines 285-316) explains asymmetric gating, V2 fee-cap deletion, and structural recipient-freeness. `test_NoTradingKeyAssetExfil_Phase4` (line 686) exercises THREE Phase 4 mutators (`setExchange`, `pauseUserOnExchange`, `unpauseUserOnExchange`) under tradingKey + attacker, asserts balances exactly preserved. `test_NoGenericCallSurface` + `test_NoTradingKeyEntrypoint` extended with Phase 4 selectors. |
| `test/unit/VaultExchangeConfig.t.sol` | setExchange access + allowance grant + V2 PmctNotSet guard | ✓ VERIFIED | 7 setExchange tests (access control, emits event, grants allowances, revokes old, deferred grant when CTF unset, reverts when PMCT unset, zero-address clears integration) — all PASS. The three V1 `setMaxFeeRateBps` tests correctly deleted with the field (line 207-211 documents the deletion). |
| `test/unit/mocks/MockExchange.sol` | V2 surface: pauseUser / unpauseUser recorders + hashOrder | ✓ VERIFIED | Exists, substantive (72 lines). `pauseUserSenders[]`, `unpauseUserSenders[]`, counters, helper length getters, `hashOrder` delegating to `OrderHashLib`. V1 cancel/nonce recorders correctly removed. |
| `test/integration/OrderHashParity.t.sol` | V2-retargeted fork parity test (subagents do NOT run; orchestrator runs) | ✓ VERIFIED | Exists, substantive (130 lines). `POLYGON_CTF_EXCHANGE = 0xE111180000d2663C0091e4f400237545B87B996B` (V2). `V2_STATIC_FIXTURE_EXPECTED_HASH = 0x0575b227ef94bde2dc4842fc8868fd248c3c9a23ec2ff95dc57d4d3c2f17bc40`. Static fixture triple-asserts (local == live, local == expected, live == expected). Fuzz over V2-shaped Order. Compiles cleanly under `forge build`; orchestrator confirmed both tests PASS against the live V2 fork. |
| `foundry.toml` | `[profile.integration]` evm_version = "cancun" (V2 Cancun-era MCOPY support) | ✓ VERIFIED | Confirmed at `foundry.toml:37-40`. Surgical Wave-C closeout fix in commit `3199431` enabled the orchestrator's integration-profile fork run to succeed. |

### Key Link Verification

| From | To | Via | Status | Details |
|------|----|----|--------|---------|
| `PolymarketVault.isValidSignature::step 2` | `OrderHashLib.hashOrder` | direct call w/ stored `exchange` + `block.chainid` | ✓ WIRED | `src/PolymarketVault.sol:951`: `if (OrderHashLib.hashOrder(order, exchange, block.chainid) != hash) return bytes4(0);` — uses the configured `exchange`, NOT `address(this)`. |
| `PolymarketVault.isValidSignature::step 5` | `ECDSA.recover` | `ECDSA.recover(hash, tradingKeySig) != tk` | ✓ WIRED | `src/PolymarketVault.sol:966`. Zero-check `if (tk == address(0)) return bytes4(0);` precedes the recover comparison (line 965 — Pitfall 5 / T-04-05 guard intact). |
| `PolymarketVault.isValidSignature::step 6` | `isTokenWhitelisted` | reverse-index lookup | ✓ WIRED | `src/PolymarketVault.sol:969`: `if (!isTokenWhitelisted(order.tokenId)) return bytes4(0);` — Phase 2 whitelist gate extended to CLOB path (CLOB-02 + T-04-11). |
| `PolymarketVault.setExchange` | `IERC20(pmct).forceApprove + IERC1155.setApprovalForAll` (PMCT, not USDC) | revoke-then-grant scoped to Exchange | ✓ WIRED | `src/PolymarketVault.sol:508-528`. Targets PMCT allowance (V2 retrofit Wave A). Reverts `PmctNotSet` if `newExchange != address(0) && pmct == address(0)`. |
| `PolymarketVault.pauseUserOnExchange` | `IExchange(exchange).pauseUser()` | external call w/ vault as msg.sender + dual-caller inline gate | ✓ WIRED | `src/PolymarketVault.sol:849-851`. Mock-test confirms `mockExchange.pauseUserSenders(0) == address(vault)` (Pitfall 8 / T-04-16 invariant preserved across V1→V2). |
| `PolymarketVault.unpauseUserOnExchange` | `IExchange(exchange).unpauseUser()` | external call w/ owner-only gate | ✓ WIRED | `src/PolymarketVault.sol:868-871`. Asymmetric hardening over V1: only owner may resume. |
| `test/integration/OrderHashParity.t.sol` | `OrderHashLib.hashOrder` + `IExchange.hashOrder` on Polygon V2 fork | `assertEq(local, live)` + `assertEq(local, V2_STATIC_FIXTURE_EXPECTED_HASH)` triple-match | ✓ WIRED | Orchestrator-run: `test_HashParity_StaticFixture` PASSED (gas 7704); `testFuzz_HashParity` PASSED (257 runs, μ 7993 gas). |

### Data-Flow Trace (Level 4)

| Artifact | Data Variable | Source | Produces Real Data | Status |
|----------|---------------|--------|--------------------|--------|
| `isValidSignature` | `Order memory order` | `abi.decode(signature, (Order, bytes))` from staticcall input | Yes — signature blob is the Exchange's verifier input | ✓ FLOWING |
| `isValidSignature` step 2 | `hash` (recomputed) | `OrderHashLib.hashOrder(order, exchange, block.chainid)` | Yes — uses stored `exchange`, `block.chainid` | ✓ FLOWING |
| `pauseUserOnExchange` | call routed to `IExchange(exchange).pauseUser()` | stored `exchange` (set via owner-only `setExchange`) | Yes — verified by MockExchange recording `address(vault)` as msg.sender | ✓ FLOWING |
| Fork parity test | live V2 `hashOrder` output | RPC call against `0xE111…996B` | Yes — orchestrator confirmed live calls return real hash data matching offline lib + expected literal | ✓ FLOWING |

### Behavioral Spot-Checks

| Behavior | Command | Result | Status |
|----------|---------|--------|--------|
| Build clean | `forge build` | "Compiler run successful!" zero warnings | ✓ PASS |
| Offline test suite | `forge test` | 126/126 tests pass; 3 invariants (256×64 = 16384 calls) zero reverts; 13 test suites in 2.17s | ✓ PASS |
| `isValidSignature` returns 0x1626ba7e on valid V2 order | `test_IsValidSignature_HappyPath` | PASS (gas 30258) | ✓ PASS |
| `isValidSignature` is staticcall-safe | `test_IsValidSignature_StaticcallSafe` | PASS (gas 32411) — real low-level staticcall returns magic value | ✓ PASS |
| `pauseUserOnExchange` routes with vault as msg.sender | `test_PauseUserOnExchange_VaultIsMsgSender` | PASS — Pitfall 8 / T-04-16 invariant preserved | ✓ PASS |
| `unpauseUserOnExchange` rejects trading key | `test_UnpauseUserOnExchange_TradingKeyCannotCall` | PASS — asymmetric gating proven | ✓ PASS |
| WTHD-03 — no Phase 4 mutator moves value to attacker | `test_NoTradingKeyAssetExfil_Phase4` | PASS — all balances preserved | ✓ PASS |
| Fork parity static fixture | (orchestrator-run) `test_HashParity_StaticFixture` | PASS (gas 7704) — triple-match local == live == expected `0x0575…bc40` | ✓ PASS |
| Fork parity fuzz | (orchestrator-run) `testFuzz_HashParity` | PASS — 257 runs, μ 7993 gas | ✓ PASS |
| `address(this)` not in `OrderHashLib` (Pitfall 2 guard) | `grep -c 'address(this)' src/libraries/OrderHashLib.sol` | 0 | ✓ PASS |
| V2 typehash literal matches V2 hardcoded value | `test_OrderTypehash_LiteralStringMatches` | PASS — cross-checks `0xbb86…8589` | ✓ PASS |
| `VERSION_HASH == keccak256("2")` (V2 domain) | `test_NameAndVersionHashes_Match` | PASS | ✓ PASS |
| V1 surface absent from V2 IExchange | `grep -cE 'function (cancelOrder|cancelOrders|incrementNonce) ' src/interfaces/IExchange.sol` | 0 (only NatSpec mentions remain) | ✓ PASS |
| V2 fee-cap deletion clean | `grep -cE '(maxFeeRateBps|setMaxFeeRateBps|MaxFeeRateBpsSet|FeeCapExceedsExchangeMax)' src/PolymarketVault.sol` | 1 (only the NatSpec deletion-rationale block on line 974) — storage / setter / event / error all confirmed deleted | ✓ PASS |

### Probe Execution

| Probe | Command | Result | Status |
|-------|---------|--------|--------|
| (no PROBES declared in this phase — Foundry test suite is the canonical verification primitive) | — | — | SKIPPED (no probe scripts) |

### Requirements Coverage

| Requirement | Source Plan | Description | Status | Evidence |
|-------------|-------------|-------------|--------|----------|
| CLOB-01 | 04-01, 04-02, 04-03 (V2-retargeted by Wave C) | Vault implements EIP-1271 `isValidSignature` so it can act as `POLY_1271` maker on the Polymarket CTF Exchange (V2) | ✓ SATISFIED | `isValidSignature` at `src/PolymarketVault.sol:944` (`external view returns (bytes4)`); returns `EIP1271_MAGIC_VALUE = 0x1626ba7e` on the happy path. Offline + fork parity (triple-matched) confirms byte-for-byte hash equality with live V2 Exchange `0xE111…996B`. |
| CLOB-02 | 04-02 | Each CLOB order validated against market whitelist before settle | ✓ SATISFIED | Step 6 of `isValidSignature` (`src/PolymarketVault.sol:969`): `if (!isTokenWhitelisted(order.tokenId)) return bytes4(0);`. Tested by `test_IsValidSignature_RejectUnwhitelistedToken`. |
| CLOB-04 | 04-02 (V2 retarget note) | Original V1: feeRateBps cap. V2: defence shifts to off-chain monitoring (V2 Order has no `feeRateBps` field). | ✓ SATISFIED (V2-amended in `.planning/REQUIREMENTS.md`) | The vault implements every on-chain check the V2 Order structure permits. `maxFeeRateBps` storage + setter deleted with the field. Step 7 retained as documented gap comment at `src/PolymarketVault.sol:971-979` so Phase 5 reviewers see the deliberate hole. Phase 5 may add an event-monitoring "max-realized-fee-per-fill" backstop (threat flag carried in Wave-C SUMMARY). |
| CLOB-05 | 04-02 | A CLOB order settles only if it carries a valid trading-key authorisation | ✓ SATISFIED | Step 5 of `isValidSignature` (`src/PolymarketVault.sol:964-966`): `tk = tradingKey; if (tk == address(0)) return bytes4(0); if (ECDSA.recover(hash, tradingKeySig) != tk) return bytes4(0);` — zero-check BEFORE recover (Pitfall 5 / T-04-05 guard). Tested by `test_IsValidSignature_TradingKeySigRecovers`, `RejectWhenTradingKeyRevoked`, `RejectWrongTradingKeySig`, `RejectMalformedTradingKeySig`. |
| CLOB-06 | 04-03 (V2 retarget — original V1 cancel/nonce wording amended in-place) | Vault can invalidate its open orders (V2 amendment: self-pause + self-unpause; original V1 wording: cancel + incrementNonce — V2 has neither surface) | ✓ SATISFIED (V2-amended in `.planning/REQUIREMENTS.md`) | `pauseUserOnExchange` (tradingKey-or-owner, `nonReentrant`) and `unpauseUserOnExchange` (owner-only, `nonReentrant`) at `src/PolymarketVault.sol:848` and `:868`. 13 tests in `VaultUserPause.t.sol` confirm the asymmetric gating, vault-is-msg-sender invariant, `ExchangeNotSet` reverts, and `NotPauseGated` invariants. The amendment is documented in `.planning/REQUIREMENTS.md` CLOB-06 entry. |

**Orphaned requirements:** None. All five Phase 4 requirement IDs appear in plan frontmatter (04-01 declares CLOB-01; 04-02 declares CLOB-01, 02, 04, 05; 04-03 declares CLOB-01, 06) and all five are evidenced in the codebase under the V2-amended wording captured in `.planning/REQUIREMENTS.md`.

### Anti-Patterns Found

| File | Line | Pattern | Severity | Impact |
|------|------|---------|----------|--------|
| (none) | — | No `TBD` / `FIXME` / `XXX` markers in any Phase 4 modified file | — | Clean |
| `src/PolymarketVault.sol` | 934 | NatSpec comment marks step 8 as `[Phase 5 insertion point — DO NOT add code here in Phase 4]` | ℹ Info | Intentional scaffolding — referenced by Phase 5 plan author. Not a stub: it's a documented deferred-work hand-off pinned to the next phase's roadmap entry. |
| `src/PolymarketVault.sol` | 971-979 | NatSpec comment block marks step 7 as DELETED in V2 retarget | ℹ Info | Intentional deletion-rationale documentation per Wave-C SUMMARY decision 1. Not a stub: the V2 Order has no `feeRateBps` field so the line could not compile; the comment block exists so Phase 5 reviewers do not silently recycle the step-7 number. |
| `src/PolymarketVault.sol` | 410-415, 810-828 | NatSpec mentions V1's `cancelOrder` / `cancelOrders` / `incrementNonce` | ℹ Info | Historical reference in NatSpec only (not active code). Confirmed by line-by-line read: no live cancellation code path remains. |
| `src/interfaces/IExchange.sol` | 23 | NatSpec mentions V1's removed surface | ℹ Info | Historical reference in NatSpec only — explains why V2 only declares pauseUser / unpauseUser / hashOrder. |
| `test/unit/VaultExchangeConfig.t.sol` | 207-211 | Comment block documents the deleted V1 `setMaxFeeRateBps` tests | ℹ Info | Intentional deletion record so future readers do not look for them. |

**Threat flags carried from Wave-C SUMMARY (informational — Phase 5 follow-up):**

| Flag | File | Description |
|------|------|-------------|
| `defence-regression` | `src/PolymarketVault.sol` | Step-7 fee-cap check was DELETED with the `feeRateBps` field. Under V1 the vault could reject an order whose maker-side fee exceeded an owner-set cap; under V2 the fee is operator-supplied at `matchOrders` time and the vault has no on-order visibility. Defence shifts to off-chain monitoring of `OrderFilled` events per `04-V2-DELTA.md` §9.4. Phase 5 should consider adding an event-monitoring "max-realized-fee-per-fill" backstop. |
| `defence-trade-off` | `src/PolymarketVault.sol` | Cancellation surface shifted from V1 per-order selective revocation to V2 global self-pause. Open-order economic recall is coarser — a maker cannot revoke a single bad order while keeping others live. Deliberate trade-off (V2 Exchange has no per-order cancel path); documented in REQUIREMENTS.md CLOB-06 amendment and `04-V2-DELTA.md` §7. |

These flags do NOT block Phase 4 verification — they are documented Phase-5 inputs.

### Human Verification Required

None. Every truth is verified by either an offline test (run in this verification), an orchestrator-run fork test (PASSED, evidence captured in this report), or a direct codebase grep / Read inspection. The V1→V2 retrofit decisions were already user-authorized before execution.

### Gaps Summary

None. Phase 4's goal — "the vault acts as a POLY_1271 maker on the V2 Polymarket CTF Exchange, with live validation, EIP-712 hash parity at settlement, and a defensive invalidation primitive" — is achieved.

The V2 retrofit's two documented defence trade-offs (step-7 fee-cap deletion and per-order-cancel → self-pause shift) are NOT gaps against the V2-amended requirements. They are the intentional, user-approved trade-offs of targeting the audited V2 Exchange instead of the archived V1 Exchange that does not support POLY_1271 on its deployed bytecode.

---

_Verified: 2026-05-23T06:09:18Z_
_Verifier: Claude (gsd-verifier, goal-backward)_
_Verification scope: Phase 4 goal achievement under the V1→V2 retrofit; all five CLOB requirement IDs accounted for; ROADMAP SC1-5 satisfied against the V2-amended wording captured in `.planning/REQUIREMENTS.md`._
