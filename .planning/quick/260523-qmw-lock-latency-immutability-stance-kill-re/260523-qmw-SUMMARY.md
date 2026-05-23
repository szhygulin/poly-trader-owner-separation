---
status: complete
quick_id: 260523-qmw
date: 2026-05-23
---

# Quick Task 260523-qmw: PROJECT.md strategic-decision lock — SUMMARY

## What changed

Six edits to `.planning/PROJECT.md` capturing strategic decisions reached during the 2026-05-23 planning session (post Phase 5 closure, after external reviewer feedback prompted re-baselining):

1. **Constraints** — added Latency budget (<200ms sign→book-ack, contract-side <1ms); rewrote Trader profile line.
2. **Context — "EIP-1271 limitation and the fix"** — removed (B) pre-registration fallback framing; states live validation is the sole path; flags CLOB-filter acceptance as trader-side prerequisite.
3. **Out of Scope** — added three trader-side responsibility bullets (Polymarket API onboarding, signer infrastructure, off-chain bot logic).
4. **Key Decisions table** — three rows moved from Pending → Decided 2026-05-23 (live validation only; custom immutable vault; immutable + parametrized); added new row documenting Signer architecture as trader-side requirement.
5. **New "Open Risks" section** — inserted between Key Decisions and Evolution. Two bullets: CLOB maker-allowlist (untested, trader probes pre-capital), bounded value leak via bad-priced trades within whitelisted markets.
6. **Footer** — Last updated → 2026-05-23.

Diff: 24 insertions, 11 deletions. Single file touched.

## Adjacent drift noticed (NOT fixed — user decides separately)

While editing PROJECT.md I noticed two pieces of V2-retrofit drift in the document that I deliberately left alone (user explicitly scoped this task to the six edits above):

- **Active list line 34** (and similar mentions in Context section line 88, Key Decisions line 112): mentions "fee cap" as part of CLOB order constraints / loss guardrails. Phase 4 V2 retrofit Wave C **deleted** the fee cap because V2 Orders have no `feeRateBps` field — `maxFeeRateBps` storage, the setter, and the `FeeCapExceedsExchangeMax` error were all removed. PROJECT.md still references it as a live constraint. STATE.md records this in the Wave C decision: *"step-7 fee cap DELETED — V2 Order has no feeRateBps; maxFeeRateBps storage + setter + MaxFeeRateBpsSet event + FeeCapExceedsExchangeMax error all removed (defence shifts to off-chain monitoring per delta §9.4)."*
- **Context section line 81, Active list line 37**: counter referred to as "per-epoch net-USDC" / "per-epoch net-USDC-deployed cap" / "per-epoch net-USDC cap." Phase 4 V2 retrofit made the trading collateral PMCT, not USDC — the counter naming should follow ("per-epoch net-PMCT" or just "per-epoch net-collateral"). I used "per-epoch net-PMCT cap" in the new Open Risks bullet I added in this task to model the corrected naming, but did NOT propagate the fix backward through Active list / Context section.

Both are doc-only stale; the implementation (`src/PolymarketVault.sol`) and STATE.md are accurate. Fix in a follow-up `/gsd-quick` when convenient, or roll into Phase 5.1 planning when it picks up the loss-guardrails design.

A third piece of drift is now created by THIS edit (the strategic shift to "REGR-01 killed, CLOB filter is trader-side Open Risk"):

- **STATE.md Blockers/Concerns line 108** — *"[Phase 4]: V2 CLOB API non-standard signature blob tolerance is undocumented (MEDIUM confidence). The probe gates whether live validation or the pre-registration fallback (REGR-01) is the primary path — must be resolved before Phase 5."* This blocker is now stale: REGR-01 is dead, the probe is no longer a project blocker (it's a trader-side prerequisite documented in PROJECT.md Open Risks), and Phase 5 was already executed.
- **STATE.md Deferred Items line 119** — *"REGR-01 — on-chain order pre-registration fallback | Conditional on Phase 4 probe | v1 scoping"* — status should be "Killed (incompatible with <200ms latency budget)" instead of "Conditional on Phase 4 probe."

Same call as the other drift items: doc-only stale. Fix when convenient (a 2-edit `/gsd-quick` would handle both Blockers + Deferred at once), or roll into the next planning session.

## Verification

- `forge build`: not run (markdown-only change, no compile impact)
- `forge test`: not run (markdown-only)
- File diff confirmed via `git diff --stat .planning/PROJECT.md` (24 insertions, 11 deletions, single file)
- All six edit anchors grep-confirmed exactly once

## Self-Check: PASSED
