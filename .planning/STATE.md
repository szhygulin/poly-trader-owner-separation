---
gsd_state_version: 1.0
milestone: v1.0
milestone_name: milestone
status: executing
last_updated: "2026-05-23T08:22:28.819Z"
last_activity: 2026-05-23 -- Completed quick task 260523-r29 -- V2-retrofit doc-drift cleanup (fee cap removal, USDC->PMCT, REGR-01 retirement)
progress:
  total_phases: 7
  completed_phases: 5
  total_plans: 13
  completed_plans: 16
  percent: 71
---

# Project State

## Project Reference

See: .planning/PROJECT.md (updated 2026-05-22)

**Core value:** The trading key can trade but can never withdraw funds or leak value to an attacker — the separation is a structural on-chain guarantee.
**Current focus:** Phase 05 — settlement-mechanics-spike

## Current Position

Phase: 05 (settlement-mechanics-spike) — EXECUTING
Plan: 2 of 2
Status: Ready to execute
Last activity: 2026-05-23 -- Completed quick task 260523-r29: V2-retrofit doc-drift cleanup (fee cap removal, USDC->PMCT, REGR-01 retirement)

Progress: [██████████] 100%

## Performance Metrics

**Velocity:**

- Total plans completed: 14
- Average duration: — min
- Total execution time: 0.0 hours

**By Phase:**

| Phase | Plans | Total | Avg/Plan |
|-------|-------|-------|----------|
| 01 | 3 | - | - |
| 02 | 2 | - | - |
| 03 | 3 | - | - |
| 04 | 6 | - | - |

**Recent Trend:**

- Last 5 plans: —
- Trend: —

*Updated after each plan completion*
| Phase 01 P01 | 14 | 3 tasks | 5 files |
| Phase 01 P02 | 4 min | 2 tasks | 1 files |
| Phase 01 P03 | 2 | 3 tasks | 3 files |
| Phase 02 P01 | 8 min | 2 tasks | 2 files |
| Phase 02 P02 | 1 min | 2 tasks | 3 files |
| Phase 03 P01 | 4 min | 2 tasks | 2 files |
| Phase 03 P02 | 3min | 3 tasks | 2 files |
| Phase 03 P03 | 4min | 2 tasks tasks | 3 files files |
| Phase 04 P01 | 5 min | 3 tasks | 4 files |
| Phase 04 P02 | 12 min | 2 tasks tasks | 4 files files |
| Phase 04 P03 | 6 min | 3 tasks | 4 files |
| Phase 04 V2 Wave A | ~30 min | 7 commits | 12 files (5 new, 7 modified) |
| Phase 04 V2 Wave B | ~25 min | 6 commits | 8 files (3 new, 5 modified) |
| Phase 04 V2 Wave C | ~40 min | 13 commits | 13 files (1 renamed, 12 modified) |
| Phase 05 P02 | 30min | 2 tasks | 1 files |

## Accumulated Context

### Decisions

Decisions are logged in PROJECT.md Key Decisions table.
Recent decisions affecting current work:

- [Roadmap]: Adopted the research-suggested 7-phase Vertical-MVP structure — security-first ordering (guarantee → whitelist → CTF → CLOB → guardrails → factory → audit prep).
- [Roadmap]: REQUIREMENTS.md header states "27 v1 requirements" but the itemized list contains 33 (CUST 3, WTHD 3, ACCS 6, WHTL 3, CLOB 6, CTFA 3, GRD 4, DEPL 2, QUAL 3). All 33 are mapped; the header count is corrected in the traceability section.
- [Phase ?]: Phase 1: custom bool paused flag instead of OZ Pausable — pause gates only onlyTradingKey, so owner withdrawal succeeds during an incident.
- [Phase ?]: Phase 1: withdrawERC1155 is generic over IERC1155 token (no hardcoded CTF address) — the CTF address is not pinned until Phase 6 / DEPL-02.
- [Phase 01]: Phase 1 plan 02: custody + withdrawal unit tests (VaultCustody.t.sol) — both tasks landed in one shared test file and one test(01-02) commit; all task-level acceptance criteria verified independently.
- [Phase ?]: Phase 01 plan 03: access-control unit suite + custody invariant (handler-based, 256x64) - no non-owner sequence drains the vault; no-generic-call test is a runtime no-fallback assertion plus an inline extensible WTHD-03 enumeration guard.
- [Phase 02]: Phase 02 plan 01: market whitelist on PolymarketVault — conditionId-keyed Market record + tokenId->conditionId reverse index (mirrors Polymarket Registry mixin); delete-based presence over explicit active bool.
- [Phase 02]: Phase 02: WHTL-03 scope split — Phase 2 ships only the whitelist query surface (impossible for trading key to influence, safe default false); consuming trading-path enforcement is Phase 3 (CTF) and Phase 4 (CLOB).
- [Phase 03]: Phase 03 plan 02: trading-key CTF entrypoints — split/merge onlyTradingKey+nonReentrant, redeem dual-caller (trading key OR owner) with trading-key-only pause; collateral->CTF allowance self-managed by owner-only setters, no trading-key approve path.
- [Phase ?]: Phase 03 plan 03: extended the WTHD-03 enumeration guard + test_NoTradingKeyEntrypoint with the five Phase 3 mutators (split/merge/redeem entrypoints proven recipient-free via a real round trip), and added the CtfValueConservation invariant — total economic value conserved exactly across 256x64 fuzzed trading-key split/merge sequences.
- [Phase ?]: [Phase 04]: Phase 04 plan 01: scaffolded EIP-712 primitives (OrderStructs verbatim from cloned Exchange, OrderHashLib pure with no address(this), IExchange minimal four-function surface); type-string parity locked offline by 4 unit tests so a byte-shift trips before Plan 03 Polygon-fork test.
- [Phase ?]: [Phase 04]: Phase 04 plan 02: isValidSignature 9-step external view (Pitfall 3 staticcall-safe by compiler enforcement), step-5 zero-check before ECDSA.recover (Pitfall 5), setExchange revoke-then-grant scoped allowances (Pitfall 6), setMaxFeeRateBps cap-of-cap at 1000 bps (Exchange MAX_FEE_RATE_BIPS); Phase 5 inserts at step 8.
- [Phase ?]: Phase 04 plan 03: cancelOrders + incrementNonce defensive passthrough (owner OR trading key, NOT pause-gated); Polygon-fork OrderHashParity test (executor writes, orchestrator runs) closes byte-for-byte side of CLOB-01; WTHD-03 enumeration extended with 4 Phase 4 mutators + new test_NoTradingKeyAssetExfil_Phase4 load-bearing guard.
- [Phase 04 V2 Retrofit Wave A]: Vault now holds PMCT (V2 trading collateral, 0xC011…2DFB) — setExchange grants Exchange allowance on PMCT (not USDC), reverts PmctNotSet without configured PMCT. Five new owner-only mutators (setPmct, setCollateralOnramp, setCollateralOfframp, wrapCollateral, unwrapCollateral); wrap/unwrap are owner-only because asset-form conversion is a custody decision. WTHD-03 enumeration extended; 122/122 offline tests pass. Order struct / OrderHashLib / cancellation surface unchanged this wave — Wave C handles those.
- [Phase 04 V2 Retrofit Wave B]: Phase 3 CTF entrypoints (split/merge/redeem) now route through CtfCollateralAdapter (0xADa1…9718) per delta §9.3 Option A — vault holds PMCT, adapter pulls PMCT and ships standard Gnosis CTF outcome tokens back. New owner-only setCtfAdapter mutator with revoke-then-grant on TWO allowances (PMCT ERC-20 + CTF ERC-1155 setApprovalForAll); reverts PmctNotSet without configured PMCT. New AdapterNotSet typed error on each entrypoint. Legacy conditionalTokens storage RETAINED (adapter is a SECOND integration target, not replacement). WTHD-03 enumeration + invariant retargeted (PMCT + adapter); 130/130 offline tests pass; invariant 256x64 sequences show ZERO reverts (real adapter-path exercise). Order struct / OrderHashLib / cancellation surface unchanged — Wave C.
- [Phase 04 V2 Retrofit Wave C]: Phase 4 surface fully V2-retargeted. Order struct flipped V1 12-field → V2 11-field (drop taker/expiration/nonce/feeRateBps; add timestamp/metadata/builder; ORDER_TYPEHASH = 0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589). OrderHashLib VERSION_HASH bumped "1"→"2"; _structHash rebuilt for V2 field set. IExchange surface replaced cancelOrder/cancelOrders/incrementNonce with pauseUser/unpauseUser (V2 has no NonceManager, no per-order cancel). Vault cancelOrders/incrementNonce passthroughs replaced with pauseUserOnExchange (tradingKey-or-owner) and unpauseUserOnExchange (owner-only — asymmetric hardening: compromised trading key may pause but not resume). step-7 fee cap DELETED — V2 Order has no feeRateBps; maxFeeRateBps storage + setter + MaxFeeRateBpsSet event + FeeCapExceedsExchangeMax error all removed (defence shifts to off-chain monitoring per delta §9.4). MockExchange rewritten. VaultCancellation.t.sol → VaultUserPause.t.sol (git mv + rewrite for asymmetric gating). VaultEip1271 + VaultExchangeConfig + VaultAccessControl WTHD-03 updated. OrderHashParity fork test retargeted to V2 (0xE111…996B) with orchestrator-pre-computed expected hash. 126/126 offline tests pass; fork test orchestrator-run.
- [Phase ?]: [Phase 05]: Phase 5 plan 02 — 05-SPIKE-NOTES.md decision document shipped with BUY/SELL ASCII call-graphs + Hook-Fire Matrix + storage-shape sketches for _epochNetUsdcDeployed (pre-trade isValidSignature step 8) and _realizedLossUsdc (off-chain OrderFilled monitor + owner-only setter); verbatim §7 amendment text for Phase 5.1 SC #2; SC #3 verified zero src/** touches against Phase-5-start baseline f66ab2f.

### Pending Todos

[From .planning/todos/pending/ — ideas captured during sessions]

None yet.

### Blockers/Concerns

[Issues that affect future work]

- [Phase 4 — resolved 2026-05-23]: V2 CLOB API maker-filter acceptance is undocumented, but the project pivoted: REGR-01 fallback is killed (cannot fit <200ms latency budget), live validation is the sole path, and the probe itself is now a trader-side prerequisite documented in PROJECT.md "Open Risks" — no longer a project blocker.
- [Phase 4]: USDC native vs. bridged (USDC.e) address on Polygon must be verified at deploy time; DEPL-02 owner-configurable addresses accommodate either.
- [Phase 5]: Guardrail counter atomicity in batch `matchOrders` settlements must be fork-tested before the circuit breaker is relied upon.

### Quick Tasks Completed

| # | Description | Date | Commit | Directory |
|---|-------------|------|--------|-----------|
| 260523-qmw | Lock latency + immutability stance, kill REGR-01, document trader-side scope boundary in PROJECT.md | 2026-05-23 | 6059f1c | [260523-qmw-lock-latency-immutability-stance-kill-re](./quick/260523-qmw-lock-latency-immutability-stance-kill-re/) |
| 260523-r29 | Clean V2-retrofit doc drift — remove stale fee cap + USDC->PMCT in PROJECT.md + retire REGR-01 references in STATE.md | 2026-05-23 | (pending) | [260523-r29-clean-v2-retrofit-doc-drift-remove-stale](./quick/260523-r29-clean-v2-retrofit-doc-drift-remove-stale/) |

## Deferred Items

Items acknowledged and carried forward from previous milestone close:

| Category | Item | Status | Deferred At |
|----------|------|--------|-------------|
| v2 | NEGR-01/02 — NegRisk multi-outcome markets | Deferred | v1 scoping |
| killed | REGR-01 — on-chain order pre-registration fallback | Killed 2026-05-23 (incompatible with <200ms latency budget; live validation is sole path) | v1 scoping |

## Session Continuity

Last session: 2026-05-23T08:21:53.324Z
Stopped at: Completed V2 retrofit Wave C (Phase 4 V2 retarget) — Phase 4 ready for verification; orchestrator must run the fork parity test against V2
Resume file: None
