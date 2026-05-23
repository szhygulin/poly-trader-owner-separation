# Roadmap: Polymarket Owner-Trader Vault

## Overview

This roadmap builds a custom, immutable Solidity vault on Polygon that structurally
separates a fund owner (withdrawal key) from a delegated Polymarket trader (trading
key). It is sequenced security-first: the "trading key cannot withdraw" guarantee
exists and is tested before any trading capability is added (Phase 1). The market
whitelist — the primary defense against attacker-created markets — lands before any
trading-key action that touches a market (Phase 2). On-chain CTF actions exercise the
approval and ERC-1155 hook infrastructure (Phase 3) that the EIP-1271 CLOB validation
path depends on (Phase 4). Loss guardrails wrap the trading paths once the hook
architecture exists (Phase 5). The factory makes vaults isolated and reproducible
(Phase 6). The final phase prepares the codebase for external security review with
invariant tests, fork integration coverage, NatSpec, and a threat-model document
(Phase 7). Every phase ships a working, independently testable increment.

## Phases

**Phase Numbering:**
- Integer phases (1, 2, 3): Planned milestone work
- Decimal phases (2.1, 2.2): Urgent insertions (marked with INSERTED)

Decimal phases appear between their surrounding integers in numeric order.

- [x] **Phase 1: Vault Skeleton — Custody, Withdrawal, Access Control** - Immutable vault custodies USDC + ERC-1155, owner-only withdrawal, trading-key role with rotation/revoke/pause (completed 2026-05-22)
- [x] **Phase 2: Market Whitelist** - Owner explicitly whitelists each tradeable market; every trading-key path rejects non-whitelisted markets (completed 2026-05-22)
- [x] **Phase 3: On-Chain CTF Actions** - Trading key can split/merge/redeem whitelisted positions, value-preserving, funds stay in vault (completed 2026-05-22)
- [x] **Phase 4: EIP-1271 CLOB Order Validation** - Vault acts as a POLY_1271 maker on CTF Exchange V2 with PMCT collateral and `pauseUser` as the bulk-invalidation primitive; orders validated live against the market whitelist at settlement (completed 2026-05-23, V2 retargeted 2026-05-23)
- [x] **Phase 5: Settlement-Mechanics Spike** - Fork-trace how V2 matchOrders moves PMCT and outcome tokens to/from the vault; resolves the hook-asymmetry and atomicity unknowns gating the loss-guardrails design (deferred to Phase 5.1) (completed 2026-05-23)
- [x] **Phase 5.1: Loss Guardrails** - On-chain economic-loss bounding: per-market price band, per-epoch net-PMCT-deployed cap, realized-loss tracking + circuit breaker; must ship before live CLOB activity (promoted from deferred to blocking v1 after 2026-05-23 strategy clarification) (completed 2026-05-23)
- [ ] **Phase 6: Factory & Deployment** - A CREATE2 factory deploys one isolated vault per owner with owner-configurable integration addresses
- [ ] **Phase 7: Security-Review Preparation** - Invariant tests, fork integration coverage, NatSpec, and threat-model documentation ready for external audit

## Phase Details

### Phase 1: Vault Skeleton — Custody, Withdrawal, Access Control
**Goal**: The structural guarantee exists and is proven — the vault custodies assets, only the owner can withdraw, and the trading-key role can be rotated, revoked, and paused, with no trading-key path to move assets out.
**Mode:** mvp
**Depends on**: Nothing (first phase)
**Requirements**: CUST-01, CUST-02, CUST-03, WTHD-01, WTHD-02, WTHD-03, ACCS-01, ACCS-02, ACCS-03, ACCS-04, ACCS-05, ACCS-06
**Success Criteria** (what must be TRUE):
  1. The deployed vault holds USDC and accepts incoming ERC-1155 outcome-token transfers (receiver hooks return the correct selectors); a unit test confirms deposits land in the vault balance.
  2. Only the withdrawal key (owner) can transfer USDC or outcome tokens out of the vault; a test asserts a withdrawal call from any non-owner address reverts.
  3. No trading-key-callable function moves any asset to an address outside the vault; a test enumerates every trading-key entrypoint and asserts none can reach an external recipient.
  4. The owner can rotate the trading key, revoke it, and emergency-pause all trading-key actions; a test confirms paused trading-key calls revert while owner withdrawal still succeeds.
  5. Ownership transfer is two-step; a test confirms a proposed owner gains control only after calling `acceptOwnership()`.
**Plans**: 3 plans
- [x] 01-01-PLAN.md — Build the PolymarketVault contract, test mocks, deploy script, and deposit-to-withdrawal smoke test (walking skeleton)
- [x] 01-02-PLAN.md — Custody (CUST-01/02/03) and owner-withdrawal (WTHD-01/02) unit tests
- [x] 01-03-PLAN.md — Access-control unit tests (ACCS-01..06, WTHD-03) and the custody invariant suite

### Phase 2: Market Whitelist
**Goal**: The owner controls exactly which markets are tradeable — every market the trading key can touch must be explicitly whitelisted by the owner first.
**Mode:** mvp
**Depends on**: Phase 1
**Requirements**: WHTL-01, WHTL-02, WHTL-03
**Success Criteria** (what must be TRUE):
  1. The owner can add a market by `conditionId` and its outcome token IDs to the tradeable whitelist; a test confirms the market is queryable as whitelisted afterward.
  2. The owner can remove a market from the whitelist; a test confirms it is no longer queryable as whitelisted.
  3. The whitelist exposes a query helper that any trading-key path can call to reject markets not on the list; a test confirms a non-whitelisted `conditionId` returns false.
  4. The de-whitelist + cancel flow is documented (open orders on a removed market must be cancelled), recording the requirement that Phase 4/5 enforce.
**Plans**: 2 plans
- [x] 02-01-PLAN.md — Extend PolymarketVault with the owner-governed market whitelist (storage, addMarket/removeMarket, query helpers) + whitelist unit suite (TDD)
- [x] 02-02-PLAN.md — Extend the WTHD-03 enumeration guard for the whitelist selectors + handler-based whitelist invariant

### Phase 3: On-Chain CTF Actions
**Goal**: The trading key can convert collateral and outcome tokens through the Conditional Tokens Framework — split, merge, redeem — for whitelisted markets only, with all value remaining inside the vault.
**Mode:** mvp
**Depends on**: Phase 2
**Requirements**: CTFA-01, CTFA-02, CTFA-03
**Success Criteria** (what must be TRUE):
  1. The trading key can split USDC into a complete set of outcome tokens for a whitelisted market; a test confirms the vault's USDC decreases and outcome-token balances increase by the expected amounts.
  2. The trading key can merge a complete set of outcome tokens back into USDC; a test confirms the inverse balance change.
  3. The trading key (or owner) can redeem resolved positions for USDC; a test confirms redeemed value lands in the vault.
  4. A `splitPosition` or `mergePositions` call referencing a non-whitelisted `conditionId` reverts; a unit test asserts the trading key cannot bypass the whitelist via the CTF path.
  5. The vault holds the necessary USDC and ERC-1155 approvals to the CTF contract; an integration test confirms `isApprovedForAll` and allowance are set after construction.
**Plans**: 3 plans
- [x] 03-01-PLAN.md — Wave 0 infrastructure: the project IConditionalTokens interface and the offline MockConditionalTokens
- [x] 03-02-PLAN.md — Extend PolymarketVault with owner-only CTF/collateral setters (scoped allowance) and the split/merge/redeem trading-key entrypoints + CTFA unit suite
- [x] 03-03-PLAN.md — Extend the WTHD-03 enumeration guard for the five CTF mutators + the split/merge value-conservation invariant

### Phase 4: EIP-1271 CLOB Order Validation
**Goal**: The vault acts as a POLY_1271 maker on the Polymarket CTF Exchange — it validates each CLOB order's hash, trading-key authorization, market whitelist, and fee cap live at settlement, and can cancel its open orders.
**Mode:** mvp
**Depends on**: Phase 3
**Requirements**: CLOB-01, CLOB-02, CLOB-04, CLOB-05, CLOB-06
**Success Criteria** (what must be TRUE):
  1. `OrderHashLib.hashOrder(order)` produces a hash identical to the live Exchange's `hashOrder(order)`; a Polygon-fork test asserts `assertEq` against the real Exchange.
  2. `isValidSignature(hash, blob)` is staticcall-safe (no state writes) and returns the EIP-1271 magic value `0x1626ba7e` for a valid order; a fork test calls it via staticcall and asserts no revert.
  3. An order whose decoded contents reference a non-whitelisted market, exceed the fee cap, or carry an invalid trading-key ECDSA signature causes `isValidSignature` to return `bytes4(0)`; unit tests cover each rejection path.
  4. The vault can cancel its open orders and increment its Exchange nonce with the vault as the Exchange `msg.sender`; a fork test confirms `cancelOrder` emits the Exchange's `OrderCancelled` event.
  5. The V2 CLOB API non-standard signature blob probe is performed and its result documented; the architecture branch (live validation vs. pre-registration fallback) is resolved before Phase 5 begins.
**Plans**: 3 plans
- [x] 04-01-PLAN.md — Wave 1 scaffolding: OrderStructs (verbatim), OrderHashLib (pure library), IExchange (narrow interface) + OrderHashLib offline parity unit tests
- [x] 04-02-PLAN.md — Vault EIP-1271: isValidSignature (9-step view) + setExchange (scoped-allowance) + setMaxFeeRateBps + MockExchange + VaultEip1271/VaultExchangeConfig unit suites
- [x] 04-03-PLAN.md — cancelOrders/incrementNonce passthrough + Polygon-fork OrderHashParity test + WTHD-03 enumeration extension (4 new mutators)

### Phase 5: Settlement-Mechanics Spike
**Goal**: As a fund owner, I want to know how V2 matchOrders settles PMCT and outcome tokens to/from the vault, so that the epoch-cap and realized-loss counters can be designed against verified settlement primitives.
**Mode:** mvp
**Depends on**: Phase 4
**Requirements**: (none — research phase; CLOB-03 and GRD-01..04 move to deferred Phase 5.1)
**Success Criteria** (what must be TRUE):
  1. A Polygon-fork test traces a real V2 matchOrders settlement against the vault as POLY_1271 maker, recording: (a) which counterparty calls fire `onERC1155Received` / `onERC1155BatchReceived` on the vault for buys, (b) whether sells produce any vault-side hook given PMCT is ERC-20, (c) atomicity of multi-fill settlement (one tx, N inner calls), (d) the exact `from`/`to`/`amount` arguments the vault sees on each hook.
  2. A decision document (`05-SPIKE-NOTES.md`) records the trace findings and prescribes: the storage primitive for the per-epoch net-USDC counter, the storage primitive for cumulative realized USDC loss, and any amendments the deferred guardrails phase must apply to its success criteria (especially the worded-as-"ERC-1155 hooks" SC #2).
  3. No production-code state machinery is added in this phase; any new code lives in `test/integration/` or in planning docs.
**Plans:** 2/2 plans complete
  - [x] 05-01-PLAN.md — Settlement-hook trace fork test (test/integration/SettlementHookTrace.t.sol with TracingVault subclass + four canonical tests)
  - [x] 05-02-PLAN.md — Spike decision doc (05-SPIKE-NOTES.md) + SC #3 no-prod-code git-diff guard

### Phase 5.1: Loss Guardrails
**Goal**: On-chain economic-loss bounding for the CLOB-maker surface: every order's implied price is validated against an owner-configured per-market price band, a per-epoch net-PMCT-deployed counter caps capital at risk per window, and a realized-loss circuit breaker auto-pauses trading-key activity when cumulative losses exceed an owner-set threshold. The owner can reset the breaker and unpause after review.
**Mode:** mvp
**Depends on**: Phase 5 (settlement-spike findings — Hook-Fire Matrix + storage-primitive prescriptions in `05-SPIKE-NOTES.md`)
**Requirements**: CLOB-03, GRD-01, GRD-02, GRD-03, GRD-04
**Success Criteria** (what must be TRUE):
  1. `isValidSignature` validates each order's implied price (`takerAmount / makerAmount` for BUY; inverse for SELL) against the configured per-market price band; orders outside the band cause the function to return `bytes4(0)`. A unit test covers BUY-side over-the-cap, SELL-side under-the-floor, and in-band acceptance for both sides.
  2. `isValidSignature` updates a per-epoch net-PMCT-deployed counter on BUY-side validation; orders that would push the counter past the owner-set cap cause the function to return `bytes4(0)`. The counter resets at epoch boundaries (epoch length owner-configurable). A unit test asserts the cap blocks the (N+1)th order in an epoch.
  3. The vault tracks cumulative realized loss across all closed positions (or, per the SPIKE-NOTES prescription, the chosen proxy). The trigger mechanism for SELL-side accounting is resolved per the Phase 5 settlement-trace finding that V2 SELL fills fire zero `onERC1155Received` callbacks on the vault. A unit test asserts loss tracking accumulates correctly across a BUY → SELL round-trip at a loss.
  4. When cumulative realized loss crosses the owner-set threshold, `isValidSignature` returns `bytes4(0)` for all subsequent trading-key orders until the owner calls a `resetLossBreaker()` function; redemption and owner withdrawal continue to function (the breaker pauses trading-key signing only, not owner asset recovery). A unit test asserts the auto-pause + owner-reset cycle.
  5. The owner can configure: per-market price band (lower + upper bounds, in basis-points or fixed-point), per-epoch PMCT cap, realized-loss threshold, epoch length. All setters are `onlyOwner` + emit events. A unit test asserts non-owner setter calls revert and that configuration changes take effect on the next `isValidSignature` call.
  6. Loss-guardrail invariants hold across fuzzed sequences (handler-based, 256x64): per-epoch counter never exceeds cap; realized-loss counter is monotonically non-decreasing; reset only happens via owner action; vault PMCT balance never goes negative.
**Plans:** 3/3 plans complete
  - [x] 05.1-01-PLAN.md — Storage, owner setters, step-8 sub-steps 8a/8b/8c/8d (production code, compile-only)
  - [x] 05.1-02-PLAN.md — Unit tests: every setter + step-8 gate + replay protection + breaker auto-trip/reset (test/unit/VaultLossGuardrails.t.sol)
  - [x] 05.1-03-PLAN.md — Handler-based invariant suite (256x64, 5 invariants) + WTHD-03 enumeration extension + load-bearing no-new-trading-key-entrypoint sentinel

### Phase 6: Factory & Deployment
**Goal**: An owner can deploy their own isolated vault through a minimal factory, with all Polymarket integration addresses owner-configurable so the vault survives Exchange redeployment.
**Mode:** mvp
**Depends on**: Phase 5
**Requirements**: DEPL-01, DEPL-02
**Success Criteria** (what must be TRUE):
  1. The `VaultFactory` deploys one isolated `PolymarketVault` per owner via CREATE2; a test confirms two deployments produce independent contracts with no shared state.
  2. The deployed vault's owner can configure the CTF Exchange, Conditional Tokens, and USDC collateral addresses; a test confirms reconfiguration updates approvals to the new contracts.
  3. Deployment scripts (`DeployFactory.s.sol`, `DeployVault.s.sol`) execute the full construction path against a Polygon fork without reverting.
**Plans**: TBD

### Phase 7: Security-Review Preparation
**Goal**: The codebase is ready to hand to an external auditor — invariant tests hold, fork integration exercises the real CLOB settlement flow, every public function has NatSpec, and the threat model is documented.
**Mode:** mvp
**Depends on**: Phase 6
**Requirements**: QUAL-01, QUAL-02, QUAL-03
**Success Criteria** (what must be TRUE):
  1. Unit tests cover access control, order validation, and every guardrail; `forge test` passes with no failures.
  2. Fork-based integration tests exercise real Polymarket contracts on a Polygon fork, including a full `matchOrders` settlement against a real POLY_1271 vault.
  3. An invariant test suite holds across fuzzed sequences (vault balance invariants, guardrail monotonicity) with no counterexamples found.
  4. Every public/external function carries NatSpec, `THREAT_MODEL.md` documents T1–T9 with mitigations and the bounded-collusion residual risk, and a static-analysis run (slither) has all findings triaged.
**Plans**: TBD

## Progress

**Execution Order:**
Phases execute in numeric order: 1 → 2 → 3 → 4 → 5 → 6 → 7

| Phase | Plans Complete | Status | Completed |
|-------|----------------|--------|-----------|
| 1. Vault Skeleton — Custody, Withdrawal, Access Control | 3/3 | Complete    | 2026-05-22 |
| 2. Market Whitelist | 2/2 | Complete    | 2026-05-22 |
| 3. On-Chain CTF Actions | 3/3 | Complete    | 2026-05-22 |
| 4. EIP-1271 CLOB Order Validation | 6/3 | Complete    | 2026-05-23 |
| 5. Settlement-Mechanics Spike | 2/2 | Complete   | 2026-05-23 |
| 5.1. Loss Guardrails | 3/3 | Complete   | 2026-05-23 |
| 6. Factory & Deployment | 0/TBD | Not started | - |
| 7. Security-Review Preparation | 0/TBD | Not started | - |
