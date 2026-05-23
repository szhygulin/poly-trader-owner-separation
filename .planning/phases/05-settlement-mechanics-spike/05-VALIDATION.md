---
phase: 5
slug: settlement-mechanics-spike
status: draft
nyquist_compliant: false
wave_0_complete: false
created: 2026-05-23
---

# Phase 5 — Validation Strategy

> Per-phase validation contract for feedback sampling during execution.

---

## Test Infrastructure

| Property | Value |
|----------|-------|
| **Framework** | Foundry (forge 1.2.2) + forge-std v1.16.1 |
| **Config file** | `foundry.toml` (existing) |
| **Quick run command** | `forge test` (default profile excludes `test/integration/**`; subagent-safe, fully offline) |
| **Full suite command** | `FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL"` (orchestrator-only — needs Polygon RPC) |
| **Estimated runtime** | ~15s offline default profile; ~30–60s integration profile against fork |

---

## Sampling Rate

- **After every task commit:** Run `forge test` — offline suite runs; the new integration file is auto-skipped. Confirms the spike's `TracingVault` subclass compiles and doesn't break offline coverage.
- **After every plan wave:** Same offline suite + orchestrator-run fork suite at session boundaries (`FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL"`).
- **Before `/gsd-verify-work`:** Full integration suite must be green; the spike's findings must be reflected in `05-SPIKE-NOTES.md` with cloned-source citations.
- **Max feedback latency:** ~15s offline; orchestrator gates the integration run.

---

## Per-Task Verification Map

> Spike phase has no v1 requirement IDs — phase requirements `(none — research phase)`. Verification anchors on the spike's three ROADMAP success criteria (SC1–SC3) rather than on CUST/WTHD/CLOB/GRD IDs.

| Task ID | Plan | Wave | Anchor | Threat Ref | Secure Behavior | Test Type | Automated Command | File Exists | Status |
|---------|------|------|--------|------------|-----------------|-----------|-------------------|-------------|--------|
| 05-01-01 | 01 | 1 | SC #1 (buy hook) | — | Buy fill fires `onERC1155Received` exactly once with vault as `to`; trace records caller, callee, selector, from/to/id/amount | fork-integration | `FOUNDRY_PROFILE=integration forge test --match-test test_BuyFill_FiresHookOnce --fork-url "$POLYGON_RPC_URL"` | ❌ Wave 0 | ⬜ pending |
| 05-01-02 | 01 | 1 | SC #1 (sell hook asymmetry) | — | Sell fill fires ZERO `onERC1155Received` hooks on vault; PMCT balance delta is positive; trace confirms ERC-20 path has no vault-side callback | fork-integration | `FOUNDRY_PROFILE=integration forge test --match-test test_SellFill_FiresNoHook --fork-url "$POLYGON_RPC_URL"` | ❌ Wave 0 | ⬜ pending |
| 05-01-03 | 01 | 1 | SC #1(c) (atomicity) | — | Multi-maker batch is atomic — revert at fill N causes fills 0..N-1 to unwind in the same tx; counter primitives can rely on tx-granularity, not per-fill | fork-integration | `FOUNDRY_PROFILE=integration forge test --match-test test_BatchAtomicity --fork-url "$POLYGON_RPC_URL"` | ❌ Wave 0 | ⬜ pending |
| 05-01-04 | 01 | 1 | SC #1 (universal observable) | — | `OrderFilled` event fires per maker-fill regardless of side or routing; topic-0 matches Events.sol literal | fork-integration | `FOUNDRY_PROFILE=integration forge test --match-test test_OrderFilledIsUniversal --fork-url "$POLYGON_RPC_URL"` | ❌ Wave 0 | ⬜ pending |
| 05-02-01 | 02 | 2 | SC #2 (decision doc) | — | `05-SPIKE-NOTES.md` exists with call-graph diagrams (buy + sell), hook-fire matrix, atomicity verdict, storage-shape sketches for `_epochNetUsdcDeployed` and `_realizedLossUsdc`, and concrete amendment text for Phase 5.1 SC #2 | doc | `test -f .planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md && grep -q '## Hook-Fire Matrix' .planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md` | ❌ Wave 0 | ⬜ pending |
| 05-02-02 | 02 | 2 | SC #3 (no prod code) | — | `git diff --name-only origin/master...HEAD` shows zero touches to `src/**`; new files limited to `test/integration/**` and `.planning/**`. (Base is `origin/master` — repo's default branch is `master`, not `main`.) | infra | `git diff --name-only origin/master...HEAD \| grep -E '^src/' \| wc -l` returns 0 | ❌ Wave 0 | ⬜ pending |

*Status: ⬜ pending · ✅ green · ❌ red · ⚠️ flaky*

> Task IDs are illustrative — gsd-planner owns the final breakdown. The shape (1 plan for the trace test + 1 plan for the decision doc + no-prod-code guard, in waves 1 and 2) reflects the natural seam between fork-test artifact and analysis derivative.

---

## Wave 0 Requirements

- [ ] `test/integration/SettlementHookTrace.t.sol` — the trace test (this phase's load-bearing artifact)
- [ ] `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md` — the decision doc derived from the trace
- [ ] Operator-discovery: `cast call $EX "isOperator(addr)"` against the current V2 Exchange; result feeds the synthetic-flow test setup (orchestrator pre-research; not a code artifact)
- [ ] No framework install needed; no shared fixture needed (test is single-file)
- [ ] No new dependencies — Foundry + forge-std v1.16.1 + OZ v5.1.0 + solady v0.1.26 already installed

---

## Manual-Only Verifications

| Behavior | Anchor | Why Manual | Test Instructions |
|----------|--------|------------|-------------------|
| The Phase 5.1 SC #2 amendment text is sound on its merits (not just present) | SC #2 derivative | Architectural judgement: does the proposed replacement primitive (e.g., `OrderFilled` consumed via off-chain monitor + owner-only `recordRealizedLoss` setter, OR pre-trade delta in `isValidSignature` step 8) preserve the trust-source the hook-based design was supposed to provide? | Owner reads `05-SPIKE-NOTES.md` § "Prescriptions for Phase 5.1" and signs off in a follow-up commit before `/gsd-phase add 5.1` is run. |
| The amendment text is copy-pasteable into the ROADMAP Phase 5.1 entry without further editing | SC #2 derivative | Format check; only the human knows what the final 5.1 entry will read like. | Owner inspects `05-SPIKE-NOTES.md` § "Phase 5.1 SC #2 Amendment Text" and confirms it's drop-in. |

---

## Validation Sign-Off

- [ ] All tasks have `<automated>` verify or Wave 0 dependencies
- [ ] Sampling continuity: no 3 consecutive tasks without automated verify
- [ ] Wave 0 covers all MISSING references (integration test file, decision doc)
- [ ] No watch-mode flags
- [ ] Feedback latency < 30s for fork-test sampling
- [ ] `nyquist_compliant: true` set in frontmatter (after planner finalizes task IDs and the orchestrator runs the integration suite once)

**Approval:** pending

---

## Notes

- This validation strategy treats the **fork-trace test itself as the verifier**: every assumption in `05-RESEARCH.md`'s Assumptions Log is either runtime-checkable in `setUp` or asserted by one of the four `test_*` cases above.
- No production-code state machinery is added in this phase (SC #3); the validation map therefore has no `src/**` files-modified entries.
- `05-RESEARCH.md` § "Validation Architecture" (line 667) is the upstream source for this file. Sampling commands and Wave 0 gaps are copied verbatim from there; per-task rows are derived from the research file's Phase Requirements → Test Map plus the SC #2/SC #3 doc tasks.
- **SC #3 guard base is `origin/master`** — the repo's default branch is `master` (`git branch -a` shows `* master` + `remotes/origin/HEAD -> origin/master`). The earlier `main...HEAD` form had two silent-failure modes — see Plan 02 Task 2 narrative for the BLOCKER B-1 audit trail.
