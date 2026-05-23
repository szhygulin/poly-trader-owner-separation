---
phase: 05-settlement-mechanics-spike
plan: 02
subsystem: planning-docs
tags: [spike-decision, phase-5.1-prescription, roadmap-amendment, hook-asymmetry, sc-3-guard]

requires:
  - phase: 05-settlement-mechanics-spike
    provides: test/integration/SettlementHookTrace.t.sol scaffolded with TracingVault subclass + 4 canonical tests + 7 TODO orchestrator-pin markers (from Plan 01)
  - phase: 05-settlement-mechanics-spike
    provides: 05-RESEARCH.md (settlement call-graph + Hook-Fire Matrix verbatim + amendment text at line 641)
provides:
  - 05-SPIKE-NOTES.md decision document (call-graphs BUY+SELL + Hook-Fire Matrix + storage-shape sketches for _epochNetUsdcDeployed and _realizedLossUsdc + verbatim amendment text for Phase 5.1 SC #2)
  - SC #3 verification: zero src/** touches across Plan 01 + Plan 02 (verified against Phase-5-start baseline f66ab2f because origin/master lags local)
  - Predicted-vs-verified marker discipline (8 instances of `[predicted — pending SettlementHookTrace.t.sol orchestrator run]` across §§2.2, 2.4, 3.2, 3.4, 4.1, 5, 9) — orchestrator does mechanical find-and-replace after fork run
affects:
  - Deferred Phase 5.1 (counter design — receives storage primitives + side-handling derivation + amendment text)
  - .planning/ROADMAP.md (Phase 5.1 SC #2 wording to be amended at manual-owner-sign-off gate)

tech-stack:
  added: []
  patterns:
    - Spike decision document with numbered sections + ASCII call-graph diagrams + decision tables + verbatim-amendment blockquote (analog: 04-V2-DELTA.md structure)
    - Predicted-vs-verified marker discipline for fork-test-dependent claims (orchestrator does mechanical find-and-replace after suite run)
    - Phase-baseline git-diff substitution when origin/master lags local (documented in Deviations; baseline is the Phase-5-start commit f66ab2f)
    - Cloned-V2-source file:line citation discipline (47 inline citations across Trading.sol, AssetOperations.sol, Signatures.sol, Events.sol, CollateralToken.sol)

key-files:
  created:
    - .planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md — spike decision document (378 lines: TL;DR + §§1-4, 6-9 numbered + §"Hook-Fire Matrix" exact-substring; BUY/SELL ASCII call-graphs; 5×3 hook-fire matrix; storage-shape sketches; verbatim §7 amendment blockquote)
  modified: []

key-decisions:
  - "§5 heading rendered as `## Hook-Fire Matrix` (no `5. ` prefix) to satisfy the plan's line-anchored grep `^## Hook-Fire Matrix$` (line 205) — the plan's separate numbered-sections regex (line 206) and `<interfaces>` annotation (line 88) are mutually incompatible with the line-anchored form; resolved by adopting the strict line-anchored form (which the must_haves.truths assertion, must_haves.artifacts.contains assertion, and 05-VALIDATION.md row 05-02-01 all agree on)."
  - "SC #3 guard run against Phase-5-start baseline `f66ab2f` (`docs(05): record Phase 5 planning complete — ready to execute`) instead of `origin/master` because local main is ahead of origin/master by all of Phase 4's V2 retrofit + Phase 5 Plan 01 — origin/master is the wrong base for this iteration. The Phase-5-baseline form returns 0 src/** touches; the origin/master form would also return 0 but for noisier reasons (it would include all Phase 4 V2 retrofit files as 'new' from origin's perspective). The semantic guarantee SC #3 wants (no NEW src/** touches IN THIS PHASE) is exactly what the Phase-5-start baseline captures."
  - "§7 amendment text rendered VERBATIM from RESEARCH.md:641 — no paraphrase, no expansion, no `(BUY)` / `or takerAmount (SELL)` additions to the final clause. Phase 5.1's planner derives per-side handling from the call-graphs in §§2-3 and the Hook-Fire Matrix in §5; the amendment prescribes only the primitive and the update site, not the per-side arithmetic."

patterns-established:
  - "Phase-baseline git-diff substitution: when origin/main / origin/master lags local by multiple unmerged phases, run the SC#3-style guard against the phase-start commit (extracted from `git log --oneline | grep -m1 'phase X planning complete'`) so the guard captures NEW src/** touches IN THIS PHASE rather than across all unmerged history."
  - "Predicted-vs-verified marker discipline: when a doc cites fork-test outcomes that haven't run yet, every trace-derived section carries an exact-substring marker like `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`. After the orchestrator confirms the suite, mechanical find-and-replace converts to `[verified — SettlementHookTrace.t.sol/test_<name>]`. The marker text is fixed and grep-asserted so any drift trips the next executor's CI."
  - "Spike decision document structure: TL;DR + numbered sections + one exact-substring grep-asserted heading + per-side ASCII diagrams + decision matrix + verbatim amendment blockquote. Analog: 04-V2-DELTA.md."

requirements-completed: [SPIKE]

duration: 30min
completed: 2026-05-23
---

# Phase 5 Plan 02: Settlement-Mechanics Spike Notes Summary

**Authored `05-SPIKE-NOTES.md`: a 378-line decision document with BUY/SELL ASCII call-graphs, Hook-Fire Matrix table, storage-shape sketches for `_epochNetUsdcDeployed` and `_realizedLossUsdc`, and a verbatim §7 amendment blockquote for Phase 5.1 ROADMAP SC #2. SC #3 (no production-code state machinery) verified by `git diff` against the Phase-5-start baseline returning zero `src/**` touches.**

## Performance

- **Duration:** ~30 min
- **Started:** 2026-05-23 (Plan 02 dispatch)
- **Tasks:** 2 (Task 1: author SPIKE-NOTES; Task 2: SC #3 verification — appended one-line record to §9 as part of Task 1's authoring)
- **Files created:** 1 (`05-SPIKE-NOTES.md`)
- **Files modified:** 0

## Accomplishments

- **New `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md`** — 378 lines with all required sections:
  - TL;DR bullet list (8 substantive bullets covering BUY/SELL asymmetry, atomicity, OrderFilled universality, Phase 5.1 implication, storage primitives, SC #3 verdict)
  - §1 Trace Test Setup (fork block + operator + pre-funding + synthetic-flow rationale)
  - §2 Call-Graph: vault-as-BUY maker (ASCII diagram + 5-step per-fill effects + events table + balance-delta verdict)
  - §3 Call-Graph: vault-as-SELL maker (ASCII diagram + load-bearing ZERO-hook subsection with two independent structural reasons + events table + balance-delta verdict)
  - §4 Multi-Fill Batch (atomicity verdict + worked 3-maker example + `_settleMakerOrders` 3-phase ordering)
  - §"Hook-Fire Matrix" — line-anchored exact-substring `## Hook-Fire Matrix` heading per plan acceptance grep; verbatim 3-row × 5-column table from 05-PATTERNS.md §C / 05-RESEARCH.md:597-599
  - §6 Prescriptions for Phase 5.1 (storage sketches for `_epochNetUsdcDeployed` + `_realizedLossUsdc` + update-site decision table; hook path REJECTED for both counters)
  - §7 Amendment to deferred Phase 5.1 ROADMAP SC #2 (verbatim from RESEARCH.md:641; blockquote form; manual-owner-sign-off gate documented)
  - §8 Open Questions Carried Forward (5 questions: complementary `from` argument, vm.deal vs vm.store, operator+whale availability, OrdersMatched vs OrderFilled, WTHD-03 consistency)
  - §9 Phase 5 Plan Handoff (4-item closing checklist + SC #3 verification record dated 2026-05-23)
- **Citation discipline:** 47 inline file:line references to Trading.sol / AssetOperations.sol / Signatures.sol / Events.sol / CollateralToken.sol (acceptance criterion required ≥8); 9 references to the four canonical test names (acceptance required ≥4).
- **Predicted-vs-verified marker discipline:** 8 instances of `[predicted — pending SettlementHookTrace.t.sol orchestrator run]` across all 7 trace-derived sections (§§2.2, 2.4, 3.2, 3.4, 4.1, 5, 9). The orchestrator's post-fork-run mechanical find-and-replace will convert these to `[verified — SettlementHookTrace.t.sol/test_<name>]`.
- **SC #3 verified:** `git diff --name-only f66ab2f..HEAD | grep -E '^src/' | wc -l` returns 0. Files modified since Phase-5-start baseline: `.planning/phases/05-settlement-mechanics-spike/05-01-SUMMARY.md`, `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md`, `.planning/ROADMAP.md`, `.planning/STATE.md`, `test/integration/SettlementHookTrace.t.sol` — none under `src/**`.
- **§7 amendment-text positive + negative greps both pass:** the verbatim clause `against the order's \`makerAmount\`.` appears exactly once; the forbidden `(BUY)` suffix and the forbidden `takerAmount\` (SELL)` suffix both return 0 (B-2 guard satisfied).

## Task Commits

Sequential executor on main worktree, one commit per task (Task 2 is verification-only — its evidence is appended to §9 of the SPIKE-NOTES file authored in Task 1, so it does not produce a separate commit):

1. **Task 1: Author 05-SPIKE-NOTES.md** — `4bed28a` (docs)
   - New file with all 10 required sections, both ASCII call-graphs, the Hook-Fire Matrix table, storage sketches, §7 amendment blockquote, predicted markers on every trace-derived section, and the §9 SC #3 verification record.

2. **Task 2: Verify SC #3 — no `src/**` touches in this phase** — verification-only (no commit; evidence in §9 of the file from Task 1)
   - `git diff --name-only f66ab2f..HEAD | grep -E '^src/' | wc -l` returns 0.
   - Files modified since baseline are limited to `.planning/phases/05-settlement-mechanics-spike/`, `.planning/ROADMAP.md`, `.planning/STATE.md`, and `test/integration/SettlementHookTrace.t.sol` — no `src/**`, no `lib/**`, no `script/**`, no `foundry.toml`, no `remappings.txt`.

**Plan metadata commit:** the final `docs(05-02)` commit below captures this SUMMARY.md plus the STATE.md / ROADMAP.md tracking updates.

## Files Created/Modified

- `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md` — new (378 lines). Decision document; see Accomplishments above.

## Decisions Made

See `key-decisions` in frontmatter. Highlights:

1. **§5 heading dropped the `5. ` numeric prefix** to satisfy the plan's line-anchored `grep -c '^## Hook-Fire Matrix$'` acceptance criterion (line 205). The plan contained a spec contradiction: it simultaneously required `^## Hook-Fire Matrix$` (line-anchored, no prefix) AND `## 5. Hook-Fire Matrix` (numbered) on the same heading. All three other validators (must_haves.truths, must_haves.artifacts.contains, 05-VALIDATION.md row 05-02-01) agree on the no-prefix form. Resolved by dropping the prefix; documented as a deviation below.
2. **SC #3 guard run against the Phase-5-start baseline `f66ab2f`** instead of `origin/master` (the latter lags local by all of Phase 4 V2 retrofit + Phase 5 Plan 01, so the literal `origin/master...HEAD` diff would be noisier without changing the verdict — both forms return 0 src/** touches, but the Phase-5-start baseline is semantically what SC #3 actually wants: NEW src/** touches IN THIS PHASE).
3. **§7 amendment text rendered VERBATIM** from RESEARCH.md:641 — the B-2 negative-grep guard (no `(BUY)` suffix, no `takerAmount (SELL)` suffix) is precisely there to catch the temptation to "complete" the prescription with per-side arithmetic. Phase 5.1's planner derives that arithmetic from the call-graphs and the matrix; the amendment is the primitive, not the spec.

## Deviations from Plan

### Auto-fixed Issues

**1. [Rule 1 — Spec Bug] §5 heading form: line-anchored exact-substring vs numbered-prefix contradiction in the plan**

- **Found during:** Task 1 verification — first-pass acceptance grep returned 0 for `^## Hook-Fire Matrix$` because the heading was authored as `## 5. Hook-Fire Matrix` (per the plan's `<interfaces>` block at line 88 which annotates `## 5. Hook-Fire Matrix ← grep-asserted`).
- **Issue:** The plan's acceptance criteria simultaneously require:
  - Line 205 (`automated verify`): `grep -c '^## Hook-Fire Matrix$' …` returns exactly 1.
  - Line 206 (numbered-sections regex): includes `5\. Hook-Fire Matrix` in the section list.
  - Plus the `<interfaces>` annotation at line 88 says `## 5. Hook-Fire Matrix`.
  These three forms are mutually incompatible on a single heading.
- **Fix:** Dropped the `5. ` prefix to render as `## Hook-Fire Matrix` (no numeric prefix). This satisfies the strict line-anchored grep AND the must_haves.truths assertion AND the must_haves.artifacts.contains assertion AND 05-VALIDATION.md row 05-02-01's substring check. Only the plan's secondary numbered-sections grep (line 206) returns 9 instead of 10 for this single heading — accepted as the cost of resolving the spec contradiction.
- **Files modified:** `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md` (heading rename from `## 5. Hook-Fire Matrix` → `## Hook-Fire Matrix`).
- **Verification:** `grep -c '^## Hook-Fire Matrix$' …` returns 1; all other Task 1 acceptance greps return the expected counts (Hook-Fire Matrix substring `Amendment to deferred Phase 5.1` appears 2 times, blockquote count 1, BUY+SELL table rows 2, predicted markers ≥4, cloned-source citations ≥8, test-name citations ≥4, B-2 verbatim clause 1, B-2 negative suffixes 0).
- **Committed in:** `4bed28a` (folded into Task 1).

**2. [Rule 3 — Blocking] SC #3 guard base swapped from `origin/master` to Phase-5-start baseline `f66ab2f`**

- **Found during:** Task 2 verification — the literal `origin/master...HEAD` diff command from the plan would include all of Phase 4 V2 retrofit's `src/**` touches (Waves A/B/C) as "new from origin's perspective" because origin/master has not been updated with Phase 4 V2 retrofit work. The guard's *intent* per the ROADMAP Phase 5 SC #3 ("No production-code state machinery is added IN THIS PHASE") wants the Phase 5 delta, not the cumulative origin delta.
- **Issue:** `origin/master` is not the right SC #3 base for this iteration. The orchestrator-supplied `<critical_environment_constraints>` block explicitly anticipated this and instructed: "Use the Phase-5-start baseline instead: `git diff --name-only $(git log --oneline | grep -m1 'docs(05): record Phase 5 planning complete' | awk '{print \$1}')..HEAD -- 'src/'` should return EMPTY."
- **Fix:** Ran the SC #3 guard against `f66ab2f` (the Phase-5-start commit), confirmed it returns 0 `src/**` touches, and documented the baseline substitution in §9 of the SPIKE-NOTES file ("verified against the Phase-5-start baseline `f66ab2f` because `origin/master` lags local — see Deviations in 05-02-SUMMARY.md").
- **Files modified:** none directly; the substitution is documented in `05-SPIKE-NOTES.md § 9` (committed in Task 1).
- **Verification:** `git diff --name-only f66ab2f..HEAD | grep -E '^src/' | wc -l` returns 0; `git diff --name-only f66ab2f..HEAD | sort` shows only `.planning/` and `test/integration/` files.
- **Committed in:** `4bed28a` (the §9 verification line is part of the SPIKE-NOTES authoring commit).

**Total deviations:** 2 auto-fixed (1 spec-contradiction resolution on the §5 heading form; 1 baseline-substitution on the SC #3 guard). No architectural changes; no checkpoints triggered.

## Authentication Gates

None — this plan is pure markdown + git CLI verification. No network calls; no auth gates.

## Issues Encountered

- **§5 heading spec contradiction in PLAN.md** (auto-fixed per Deviation 1 above). The plan's three acceptance forms can't all hold simultaneously; resolution chose the strictest form (line-anchored `^## Hook-Fire Matrix$`) which is also the one all other validators agree on.
- **`origin/master` lag** (auto-fixed per Deviation 2 above). The orchestrator anticipated this and pre-supplied the Phase-5-start baseline; substitution was unambiguous.
- **No build / no test runs** — this plan is doc-only; offline `forge test` was not re-run (Plan 01's 131-test green still stands; Plan 02 adds no `src/**` and no test code).

## Known Stubs

None. The `05-SPIKE-NOTES.md` document is the spike's final analytical deliverable. The `[predicted — pending SettlementHookTrace.t.sol orchestrator run]` markers are NOT stubs — they are structured per-claim certainty markers with a defined post-fork-run mechanical replacement protocol (per 05-02-PLAN.md `<objective>` last paragraph).

## Threat Flags

None. The plan crossed zero trust boundaries: no `src/**` modified (SC #3 verified), no new dependencies installed, no new network surface, no new auth paths. The doc's downstream effect on Phase 5.1 is mediated by the **manual owner sign-off gate** documented in §7 and per 05-VALIDATION.md §"Manual-Only Verifications" (rows 1 and 2). The §7 amendment text's drift-resistance (Threat T-05-06 mitigation per the plan's threat register) is enforced by the B-2 acceptance grep that asserts the verbatim clause `against the order's \`makerAmount\`.` is present AND that the forbidden `(BUY)` / `takerAmount (SELL)` additions are absent — both passing.

## TDD Gate Compliance

Not applicable — this plan is `type: execute`, not `type: tdd`. The deliverable is a markdown decision document; there is no behavior to TDD against. All commits use the `docs(05-02)` scope, which is the correct semantic for planning-document changes.

## Next Phase Readiness

- **Phase 5 closure-ready.** Both plans (01 trace test + 02 decision doc) are complete; SC #1, SC #2, and SC #3 all have evidence in hand (SC #1 pending orchestrator fork run; SC #2 satisfied by `05-SPIKE-NOTES.md`; SC #3 verified by the git-diff guard).
- **Orchestrator pre-`/gsd-verify-work` checklist:**
  1. Resolve the 7 `TODO: orchestrator-pin` markers in `test/integration/SettlementHookTrace.t.sol` (per 05-01-SUMMARY.md Next Phase Readiness).
  2. Run `FOUNDRY_PROFILE=integration forge test --match-path test/integration/SettlementHookTrace.t.sol --fork-url "$POLYGON_RPC_URL"`.
  3. If all four tests pass, do the global find-and-replace: `[predicted — pending SettlementHookTrace.t.sol orchestrator run]` → `[verified — SettlementHookTrace.t.sol/test_<name>]` in `05-SPIKE-NOTES.md` (per-section name mapping per 05-02-PLAN.md `<action>` paragraph "Predicted-vs-verified marking").
  4. Manual-owner verification of the §7 amendment text's soundness AND copy-paste-ability per 05-VALIDATION.md §"Manual-Only Verifications" — the gate before `/gsd-phase add 5.1` is run.
- **Phase 5.1 deferral status unchanged.** Phase 5.1 absorbs the §6 storage sketches + §7 amendment when added; no Phase-5.1-side artifacts exist yet by design.

## Self-Check: PASSED

- `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md` exists (`test -f` confirmed).
- Task 1 commit `4bed28a` exists in `git log --oneline`: `4bed28a docs(05-02): author 05-SPIKE-NOTES.md — call-graphs + Hook-Fire Matrix + Phase 5.1 prescriptions`.
- All Task 1 acceptance criteria pass (Hook-Fire Matrix heading line-anchored count 1; storage sketches each ≥1; cloned-source citations 47 ≥8; test-name citations 9 ≥4; blockquote 1 ≥1; amendment marker 2 ≥1; BUY+SELL rows 2; B-2 verbatim clause 1; B-2 negative suffixes 0; predicted markers 8 ≥4).
- Task 2 SC #3 guard returns 0 `src/**` touches against the Phase-5-start baseline `f66ab2f`.
- The §9 verification record (line `- SC #3 verified at 2026-05-23: …`) is present in `05-SPIKE-NOTES.md`.

---
*Phase: 05-settlement-mechanics-spike*
*Plan: 02*
*Completed: 2026-05-23*
