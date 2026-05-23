---
phase: 05.1-loss-guardrails
verified: 2026-05-23
status: passed
score: 6/6 success criteria verified
verifier: gsd-verifier (goal-backward)
---

# Phase 05.1 Verification

**Verdict:** PHASE GOAL ACHIEVED
**Date:** 2026-05-23

## Phase Goal Restated

> On-chain economic-loss bounding for the CLOB-maker surface: every order's
> implied price is validated against an owner-configured per-market price
> band, a per-epoch net-PMCT-deployed counter caps capital at risk per
> window, and a realized-loss circuit breaker auto-pauses trading-key
> activity when cumulative losses exceed an owner-set threshold. The owner
> can reset the breaker and unpause after review.
>
> Requirements: CLOB-03, GRD-01, GRD-02, GRD-03, GRD-04.

## Success Criteria

### SC #1: Per-order price band (Side-aware)

**Status:** MET

**Evidence:**
- Implementation: `src/PolymarketVault.sol:1509-1523` — step 8c is Side-branched:
  - BUY: `impliedBps = (order.makerAmount * 10000) / order.takerAmount`
  - SELL: `impliedBps = (order.takerAmount * 10000) / order.makerAmount`
  - rejects with `bytes4(0)` when out of `[lowerBp, upperBp]`
- Tests in `test/unit/VaultLossGuardrails.t.sol`:
  - `test_Step8c_PriceBand_BuyOverCap_Rejected` (L629) — BUY over upper bound rejected
  - `test_Step8c_PriceBand_BuyUnderFloor_Rejected` (L641) — BUY under lower bound rejected
  - `test_Step8c_PriceBand_BuyInBand_Accepted` (L653) — BUY in-band accepted
  - `test_Step8c_PriceBand_SellInverted_DiscriminatesFromBuyFormula` (L671) — **load-bearing**: SELL with `maker=10M, taker=4M` and band `[1500, 8500]`. SELL formula = `4M*10000/10M = 4000` (in band → MAGIC). If BUY formula were mis-applied: `10M*10000/4M = 25000` (out of band → NOT_MAGIC). Test asserts MAGIC, so a regression that drops the Side branch fails this test cleanly.
  - `test_Step8c_PriceBand_SellInBand_Accepted` (L687) — SELL in-band accepted
  - `test_Step8c_PriceBand_Unconfigured_BypassesGate` (L620) — opt-in gate behavior
- All six step-8c tests pass; the SELL-inversion discriminator is load-bearing per Pitfall 4.

### SC #2: Per-epoch PMCT cap (N+1th order blocked)

**Status:** MET

**Evidence:**
- Implementation: `src/PolymarketVault.sol:1534-1550` — step 8d implements:
  - Lazy view-only rollover when `block.timestamp >= startTime + length`
  - BUY: `proposed = effectiveNetDeployed + order.makerAmount`
  - SELL: `proposed = max(0, effectiveNetDeployed - order.takerAmount)` (clamp at zero)
  - `if (proposed > epochCap) return bytes4(0);`
- Lazy mutating-rollover companion in `_applyFillSettlement` at `src/PolymarketVault.sol:1149-1152` — SSTOREs the boundary reset in state-changing path (D-07 paired with view-only rollover in step 8d).
- Tests:
  - `test_Step8d_EpochCap_BuyOverCap_Rejected` (L703) — primes accumulator to 80M with cap 100M; BUY of 30M (= 110M total) is rejected
  - `test_Step8d_EpochCap_BuyAtCap_Accepted` (L718) — BUY of 20M reaches 100M (=cap) accepted (strict `>` semantics)
  - `test_Step8d_EpochCap_BuyUnderCap_Accepted` (L733)
  - `test_Step8d_EpochCap_LazyViewRollover_AcceptsAfterBoundary` (L762) — D-07 lock: storage NOT SSTORE'd by the view; post-warp the cap fits
  - `test_Step8d_EpochCap_SellNetsDownClamped` (L790) — SELL nets-down clamp
  - `test_Step8d_EpochCap_Disabled_BypassesGate` (L748) — `epochCap == 0` opt-out

### SC #3: Realized-loss tracking + auto-pause

**Status:** MET

**Evidence:**
- Implementation: `_applyFillSettlement` at `src/PolymarketVault.sol:1139-1169` advances both counters atomically:
  - Replay guard: `if (recordedFills[h]) revert FillAlreadyRecorded(h);`
  - State advance: `ls.realizedLoss += l;` (Solidity 0.8.24 checked, reverts on overflow per Pitfall 3)
  - Trip detection: `if (ls.threshold != 0 && ls.realizedLoss >= ls.threshold && !lossBreakerTripped) { lossBreakerTripped = true; emit LossBreakerTripped(...); }`
- Trip is checked in step 8a at `src/PolymarketVault.sol:1503`: `if (lossBreakerTripped) return bytes4(0);`
- The trigger mechanism (owner-only `recordFillSettlement`/`recordFillSettlements`) is the LOCKED design (CONTEXT D-01) — V2 SELL fills fire zero `onERC1155Received` callbacks (Phase 5 spike finding), so a hook-based trigger is structurally impossible. The owner-attested setter is the sole on-chain sink for SELL-side loss data.
- Tests:
  - `test_RecordFillSettlement_AdvancesCounters` (L343) — both `netDeployed` and `realizedLoss` advance
  - `test_RecordFillSettlement_ReplayReverts` (L363) — `FillAlreadyRecorded` replay guard
  - `test_RecordFillSettlement_LazyMutatingRollover` (L372) — mutating rollover zeroes accumulator before adding the new delta (50, not 150 = 100+50, after warp)
  - `test_RecordFillSettlements_AdvancesPerElement` (L421) — batch variant
  - `test_RecordFillSettlements_IntraBatchDuplicateReverts` (L444) — intra-batch replay protection
  - `test_ResetLossBreaker_CanReTrip` (L509) — accumulating loss → trip → reset → fresh loss → re-trip emits `LossBreakerTripped` again
  - `test_Step8a_BreakerTripped_RejectsAllSigs` (L535) — atomic trip is checked in step 8a (proves the gating path is wired)

### SC #4: resetLossBreaker preserves threshold (D-04 lock)

**Status:** MET

**Evidence:**
- Implementation: `src/PolymarketVault.sol:1113-1118` — `resetLossBreaker()`:
  ```solidity
  uint128 lossBefore = _lossState.realizedLoss;
  _lossState.realizedLoss = 0;
  lossBreakerTripped = false;
  emit LossBreakerReset(...);
  ```
  Threshold (`_lossState.threshold`) is intentionally NOT touched.
- Test `test_ResetLossBreaker_ClearsState_PreservesThreshold` at `test/unit/VaultLossGuardrails.t.sol:475`:
  - Trips breaker with threshold 100, loss 200
  - Calls `resetLossBreaker()`
  - Asserts `realizedLoss == 0`, `lossBreakerTripped == false`, and **`thresholdAfter == 100`** ("threshold was modified by reset")
- Owner-recovery during tripped state confirmed by `test_Step8a_BreakerTripped_OwnerWithdrawSucceeds` (L553) — `withdrawERC20` succeeds with breaker tripped, proving SC #4's "redemption and owner withdrawal continue to function" clause.

### SC #5: All setters onlyOwner + emit events (8 new setters)

**Status:** MET

**Evidence:**
- 8 new owner-only setters in `src/PolymarketVault.sol`:
  1. `setEpochCap(uint128)` L956 → emits `EpochCapSet`
  2. `setEpochLength(uint64)` L972 → emits `EpochReset`
  3. `setLossThreshold(uint128)` L988 → emits `LossThresholdSet`
  4. `setPriceBand(uint256, uint64, uint64)` L1002 → emits `PriceBandSet`
  5. `setMarketBand(bytes32, uint64, uint64, uint64, uint64)` L1028 → emits two `PriceBandSet` (YES then NO)
  6. `recordFillSettlement(uint256, uint256, bytes32)` L1073 → via `_applyFillSettlement` emits `FillSettlementRecorded` (+ `LossBreakerTripped` on trip)
  7. `recordFillSettlements(uint256[], uint256[], bytes32[])` L1092 → loops `_applyFillSettlement`
  8. `resetLossBreaker()` L1113 → emits `LossBreakerReset`
- All 8 are `external onlyOwner`; none carry `nonReentrant` (matches existing setter precedent — no external calls).
- Non-owner reverts covered in unit suite: `test_SetEpochCap_NonOwner_Reverts` (L111), `test_SetEpochLength_NonOwner_Reverts` (L134), `test_SetLossThreshold_NonOwner_Reverts` (L175), `test_SetPriceBand_NonOwner_Reverts` (L213), `test_SetMarketBand_NonOwner_Reverts` (L267), `test_RecordFillSettlement_NonOwner_Reverts` (L337), `test_RecordFillSettlements_NonOwner_Reverts` (L400), `test_ResetLossBreaker_NonOwner_Reverts` (L469) — all 8 covered.
- Event-emission tests covered: `test_SetEpochCap_EmitsEvent` (L123), `test_SetEpochLength_EmitsEvent` (L164), `test_SetLossThreshold_EmitsEvent` (L188), `test_SetPriceBand_EmitsEvent` (L256), `test_SetMarketBand_EmitsTwoEvents_YesFirst` (L294), `test_RecordFillSettlement_EmitsEvent` (L355), `test_ResetLossBreaker_EmitsEvent` (L497).
- "Configuration changes take effect on next isValidSignature call" — verified through the integrated cap/band/breaker tests that prime state via setter then call `isValidSignature`.

### SC #6: Handler-based invariants (256x64, 5 invariants, PMCT balance never negative)

**Status:** MET

**Evidence:**
- `foundry.toml` confirms default invariant profile: `runs = 256`, `depth = 64`, `fail_on_revert = false` (lines 23-26).
- `test/invariant/LossGuardrailInvariant.t.sol` registers ONLY `LossGuardrailHandler` via `targetContract` (L115) — handler-based per RESEARCH §11.
- 5 invariants present:
  1. `invariant_1_LossMonotonicity` (L127) — `realizedLoss` non-decreasing except after reset
  2. `invariant_2_EpochCapNotExceeded` (L150) — `netDeployed <= epochCap` (per-epoch counter never exceeds cap)
  3. `invariant_3_BreakerStateMachine` (L172) — threshold-crossed → tripped + post-reset clear
  4. `invariant_4_VaultBalanceUnchangedBySetters` (L203) — no guardrail setter changes PMCT or USDC balance (covers "vault PMCT balance never goes negative" — stronger: balance is byte-equal before/after every setter)
  5. `invariant_5_OwnerWithdrawalNeverFails` (L223) — owner withdrawal succeeds even with breaker tripped (WTHD-01 regression sentinel inside the fuzz loop)
- Live run output:
  ```
  Ran 5 tests for test/invariant/LossGuardrailInvariant.t.sol:LossGuardrailInvariant
  [PASS] invariant_1_LossMonotonicity()               (runs: 256, calls: 16384, reverts: 0)
  [PASS] invariant_2_EpochCapNotExceeded()            (runs: 256, calls: 16384, reverts: 0)
  [PASS] invariant_3_BreakerStateMachine()            (runs: 256, calls: 16384, reverts: 0)
  [PASS] invariant_4_VaultBalanceUnchangedBySetters() (runs: 256, calls: 16384, reverts: 0)
  [PASS] invariant_5_OwnerWithdrawalNeverFails()      (runs: 256, calls: 16384, reverts: 0)
  ```
  `calls: 16384 = 256 * 64` confirms 256x64.
- The "vault PMCT balance never goes negative" clause is covered by invariant 4 (stronger guarantee: balance is *unchanged* by any guardrail setter; ERC-20 cannot underflow because `MockERC20` reverts and `withdrawERC20` uses `SafeERC20`).

## Requirement Coverage

| Requirement | Code (file:line) | Test (file:test_name) | Status |
|---|---|---|---|
| CLOB-03 | `src/PolymarketVault.sol:1509-1523` (step 8c Side-branched) | `test/unit/VaultLossGuardrails.t.sol:test_Step8c_PriceBand_*` (6 tests) | SATISFIED |
| GRD-01 | `src/PolymarketVault.sol:1534-1550` (step 8d cap + lazy view rollover) + `:1149-1152` (lazy mutating rollover companion) | `test/unit/VaultLossGuardrails.t.sol:test_Step8d_EpochCap_*` (6 tests) + `invariant_2_EpochCapNotExceeded` | SATISFIED |
| GRD-02 | `src/PolymarketVault.sol:1503` (step 8a breaker gate) + `:1165-1168` (trip detection in `_applyFillSettlement`) | `test_Step8a_BreakerTripped_RejectsAllSigs`, `test_Step8a_BreakerTripped_OwnerWithdrawSucceeds`, `test_RecordFillSettlement_AdvancesCounters` + `invariant_3_BreakerStateMachine` | SATISFIED |
| GRD-03 | 8 owner-only setters at `src/PolymarketVault.sol:956-1118` | 8 `*_NonOwner_Reverts` + 7 `*_EmitsEvent` tests in `VaultLossGuardrails.t.sol` | SATISFIED |
| GRD-04 | `src/PolymarketVault.sol:1113-1118` (`resetLossBreaker`) | `test_ResetLossBreaker_ClearsState_PreservesThreshold`, `test_ResetLossBreaker_CanReTrip`, `test_Step8a_BreakerTripped_OwnerWithdrawSucceeds` | SATISFIED |

All 5 planned requirements satisfied. REQUIREMENTS.md still lists these as `[ ]` Pending in the source-of-truth checklist; this is a documentation-update task (not a verification gap — the implementation evidence is conclusive).

## Structural Guarantees Survived

- [x] `isValidSignature` still `external view returns (bytes4)` — confirmed at `src/PolymarketVault.sol:1455` (signature byte-unchanged; compiler-enforced staticcall safety from Phase 4).
- [x] No new trading-key entrypoint added — `test_NoNewTradingKeyEntrypoint_Phase5_1` (load-bearing sentinel at `test/unit/VaultAccessControl.t.sol:753`) hardcodes the frozen trading-key surface as of Phase 5.1 close: `{splitPosition, mergePositions, redeemPositions, pauseUserOnExchange}` (4 selectors, unchanged from Phase 4). Test asserts by negation: every Phase 5.1 setter reverts `OwnableUnauthorizedAccount` when called by the trading key.
- [x] WTHD-03 enumeration extended for all 8 new owner setters — `test_NoTradingKeyEntrypoint` at `test/unit/VaultAccessControl.t.sol:651-690` includes all 8: `setEpochCap`, `setEpochLength`, `setLossThreshold`, `setPriceBand`, `setMarketBand`, `recordFillSettlement`, `recordFillSettlements`, `resetLossBreaker`. The enumeration-table NatSpec (L268-275) also lists all 8.
- [x] Owner withdrawal succeeds when breaker tripped — `test_Step8a_BreakerTripped_OwnerWithdrawSucceeds` (L553) explicitly verifies; `invariant_5_OwnerWithdrawalNeverFails` re-verifies inside the fuzz loop across 16,384 calls.
- [x] Step 8 contains no SSTORE / emit / non-view external call — verified by grep against the step-8 block (lines 1500-1550): no `emit`, no `.transfer(`, no `.call(`, no `setApproval`, no `forceApprove`.
- [x] Steps 1-7 and step 9 byte-unchanged — `Step 1: decode` comment intact at L1456; step 9 at L1553 still returns `EIP1271_MAGIC_VALUE`.
- [x] Storage layout: Phase 5.1 slots APPEND after Phase 4 slots (slots 13-18 per SUMMARY); `_epochState` and `_lossState` each pack into a single 32-byte slot.

## Test Results

Default profile (`forge test`):

```
Ran 15 test suites in 4.63s: 192 tests passed, 0 failed, 0 skipped (192 total tests)
```

Key suite breakdowns:

| Suite | Passed | Notes |
|---|---|---|
| `VaultLossGuardrails` (unit) | 55/55 | Every setter, every step-8 sub-step, replay protection, breaker cycle |
| `LossGuardrailInvariant` | 5/5 at 256x64 | 16384 calls per invariant, 0 reverts |
| `VaultEip1271` | 14/14 | Phase 4 regression — happy path + every rejection branch |
| `VaultAccessControl` | 9/9 | Including `test_NoNewTradingKeyEntrypoint_Phase5_1` sentinel |
| `VaultCustodyInvariant` | 1/1 | WTHD-01/02 regression at 256x64 |
| `CtfValueConservationInvariant` | 2/2 | Phase 3 regression at 256x64 |
| `WhitelistInvariant` | 2/2 | Phase 2 regression at 256x64 |

Build: `forge build` exit 0 (compilation cached, no changes since last build).

Fork/integration tests not run (no Polygon RPC in this environment, per `CLAUDE.md` constraints; integration tests are orchestrator-run only).

## Concerns / Deviations

1. **REQUIREMENTS.md checklist update pending.** REQUIREMENTS.md lines 41, 56-59 still show `[ ]` for CLOB-03, GRD-01..04 even though all are now satisfied. The Traceability table at L127-131 also shows them as "Pending." This is a documentation-update task for the orchestrator and does not affect Phase 5.1 correctness — implementation evidence above is conclusive. (Per output_contract: "Do NOT modify STATE.md or ROADMAP.md" — and by extension REQUIREMENTS.md is also under orchestrator control.)

2. **Owner-attested counter advance is the design (not a gap).** Per CONTEXT D-01 and Phase 5 SPIKE-NOTES §6.2, V2 SELL fills fire zero `onERC1155Received` callbacks on the vault, so hook-based counter advancement is structurally impossible. The owner-only `recordFillSettlement[s]` setter is the LOCKED design with documented trust trade-off: owner lying about deltas is strictly weaker than direct `withdrawERC20` theft. This is correctly documented in NatSpec at `src/PolymarketVault.sol:1050-1056`. The off-chain `OrderFilled` monitor is explicitly OUT OF Phase 5.1 scope and tracked in PROJECT.md Open Risks.

3. **Five typed errors are reserved (declared but never thrown in this phase).** Per Plan 01 SUMMARY: `LossBreakerActive`, `OrderAmountZero`, `PriceBandUnconfigured`, `PriceOutOfBand`, `EpochCapExceeded` are declared but never reverted — step 8 returns `bytes4(0)` on these conditions per the EIP-1271 contract (never reverts). The errors are preserved as canonical names for any future mutator that wants typed reverts on the same conditions. Not a defect — intentional surface preservation.

4. **Audit-prep follow-ups for Phase 7.** Slither suppression for the lazy-rollover `block.timestamp` read (Pitfall 10), formal threat-model writeup including T-05.1-01..10 from the plan, and a fork-test smoke for `recordFillSettlement` against live V2 `OrderFilled` events. All explicitly deferred to Phase 7 per CONTEXT `<deferred>` section.

## Sign-off

Phase 5.1 is ready. All six ROADMAP success criteria are met with codebase evidence, the load-bearing structural guarantees (no new trading-key entrypoint, `isValidSignature` still external view, WTHD-03 enumeration extended, owner withdrawal succeeds when breaker tripped) are preserved and tested, and the 192-test offline suite passes 100% green with the 5 loss-guardrail invariants holding at 256x64.

---

*Verified: 2026-05-23*
*Verifier: gsd-verifier (goal-backward methodology)*
