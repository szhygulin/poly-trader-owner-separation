---
type: quick
quick_id: 260523-qmw
date: 2026-05-23
slug: lock-latency-immutability-stance-kill-re
---

# Quick Task 260523-qmw: PROJECT.md strategic-decision lock

## Description

Capture strategic decisions reached in the 2026-05-23 planning session (post Phase 5 closure, post external-reviewer feedback) directly into `.planning/PROJECT.md`. Six deterministic edits, content fully specified by the user. No tests (markdown only).

## Tasks

1. **Constraints — split "Trader profile" into Latency budget + Trader profile.** Adds the <200ms sign→book-ack constraint as a hard requirement; clarifies that live validation is the only viable path within that budget.
2. **Context — rewrite "EIP-1271 limitation and the fix".** Removes the "fallback" framing for on-chain pre-registration (REGR-01); states live validation is the sole path.
3. **Out of Scope — add three trader-side responsibility bullets.** Polymarket API onboarding, signer infrastructure, off-chain bot logic — all explicitly outside project scope.
4. **Key Decisions table — update three rows + add Signer architecture row.** Move three rows from "Pending" to "Decided 2026-05-23"; add a new row documenting the signer-architecture trader-side requirement.
5. **New "Open Risks" section.** Inserted between Key Decisions and Evolution. Two bullets: CLOB maker-allowlist (untested), bounded value leak via bad-priced trades within whitelisted markets.
6. **Footer — update Last updated date.**

## Verification

- File diff against HEAD shows only `.planning/PROJECT.md` changed
- All six edit groups land successfully (verified via Edit tool success messages)
- Markdown remains well-formed (no broken tables, all sections present)
