# Requirements: Polymarket Owner-Trader Vault

**Defined:** 2026-05-22
**Core Value:** The trading key can trade but can never withdraw funds or leak value to an attacker — the separation is a structural on-chain guarantee.

## v1 Requirements

Requirements for the initial release. Each maps to exactly one roadmap phase.

### Custody

- [x] **CUST-01**: The vault contract holds USDC and Polymarket outcome tokens (ERC-1155 CTF positions)
- [x] **CUST-02**: The vault accepts incoming ERC-1155 outcome-token transfers (implements the receiver hooks)
- [x] **CUST-03**: USDC and outcome tokens can be deposited into a vault by transferring them to its address

### Withdrawal

- [x] **WTHD-01**: Only the withdrawal key (owner) can transfer USDC out of the vault to an external address
- [x] **WTHD-02**: Only the withdrawal key can transfer outcome tokens out of the vault to an external address
- [x] **WTHD-03**: No trading-key-callable function moves any asset to an address outside the vault

### Access Control

- [x] **ACCS-01**: The vault separates a withdrawal-key (owner) role from a trading-key role
- [x] **ACCS-02**: The owner can rotate the trading key to a new address at any time
- [x] **ACCS-03**: The owner can revoke the trading key (disable all trading) at any time
- [x] **ACCS-04**: The owner can emergency-pause all trading-key actions instantly
- [x] **ACCS-05**: Ownership transfer is two-step (owner proposes, new owner accepts)
- [x] **ACCS-06**: The trading key acts only through narrow typed entrypoints — the vault exposes no generic/arbitrary external call

### Market Whitelist

- [x] **WHTL-01**: The owner can add a market (conditionId and its outcome token IDs) to the tradeable whitelist
- [x] **WHTL-02**: The owner can remove a market from the whitelist
- [x] **WHTL-03**: Any trading-key action referencing a market not on the whitelist is rejected

### CLOB Trading

- [x] **CLOB-01**: The vault implements EIP-1271 `isValidSignature` so it can act as a `POLY_1271` maker on the Polymarket CTF Exchange
- [x] **CLOB-02**: Each CLOB order is validated against the market whitelist before it can settle
- [ ] **CLOB-03**: Each CLOB order's implied price is validated against the configured price band before it can settle
- [x] **CLOB-04**: Each CLOB order's `feeRateBps` is validated against the configured fee cap before it can settle
  - V2 retarget note (2026-05-23): the V2 Order struct has no `feeRateBps` field — the operator supplies the fee at `matchOrders` time, capped Exchange-globally via the admin-set `maxFeeRateBps`. The on-order fee-cap check the vault could perform under V1 has no V2 analogue; the defence shifts to off-chain monitoring of `OrderFilled` events. See `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md` §9.4. Phase 5 may add a "max-realized-fee-per-fill" event-monitoring check; this requirement is treated as v1-complete because the vault implements every on-chain check the V2 Order structure permits.
- [x] **CLOB-05**: A CLOB order settles only if it carries a valid trading-key authorization
- [x] **CLOB-06**: The vault can cancel its open orders (V2 retarget: self-pause all open orders + self-unpause) on the Exchange
  - Original V1 wording: "cancel its open orders and increment its Exchange nonce (bulk-cancel)". V2 retarget (2026-05-23): V2 has no per-order `cancelOrder` / `cancelOrders` and no `incrementNonce` — the V2 defensive primitive is per-user pause (`UserPausable.pauseUser` / `unpauseUser` — `ctf-exchange-v2/src/exchange/mixins/UserPausable.sol:27-38`). The vault exposes `pauseUserOnExchange` (tradingKey-or-owner) and `unpauseUserOnExchange` (owner-only — asymmetric hardening). All the vault's open orders stop validating at the Exchange after the pause becomes effective (`userPauseBlockInterval` blocks ≈ 3 min on Polygon). The economic guarantee shifts from selective per-order cancel to global self-pause; the trade-off is documented in `04-V2-DELTA.md` §7.

### On-Chain CTF Actions

- [x] **CTFA-01**: The trading key can split USDC into a complete set of outcome tokens for a whitelisted market
- [x] **CTFA-02**: The trading key can merge a complete set of outcome tokens back into USDC
- [x] **CTFA-03**: The trading key or owner can redeem resolved positions for USDC

### Loss Guardrails

- [ ] **GRD-01**: The vault enforces a per-epoch cap on net PMCT deployed into trades
- [ ] **GRD-02**: The vault tracks cumulative realized PMCT loss and auto-pauses trading-key signing when it exceeds an owner-set threshold (owner withdrawal continues to function during the pause)
- [ ] **GRD-03**: The owner can configure the per-market price band (lower + upper bound), per-epoch net-PMCT cap, realized-loss threshold, and epoch length (fee cap dropped — V2 Orders have no `feeRateBps`; fee defense moved to off-chain monitoring per Phase 4 V2 delta §9.4)
- [ ] **GRD-04**: The owner can reset the loss circuit breaker and unpause trading after review

### Deployment & Configuration

- [ ] **DEPL-01**: A factory contract deploys one isolated vault per owner
- [ ] **DEPL-02**: The owner can configure the integration addresses (CTF Exchange, Conditional Tokens, USDC collateral)

### Quality & Assurance

- [ ] **QUAL-01**: Unit tests cover access control, order validation, and every guardrail
- [ ] **QUAL-02**: Fork-based integration tests exercise real Polymarket contracts on a Polygon fork
- [ ] **QUAL-03**: The codebase is prepared for external security review (NatSpec, threat-model doc, invariant tests)

## v2 Requirements

Deferred to a future release. Tracked but not in the current roadmap.

### Multi-Outcome Markets

- **NEGR-01**: The vault can trade multi-outcome (NegRisk) markets via the NegRiskCtfExchange
- **NEGR-02**: The vault can convert positions through the NegRiskAdapter

### Trading Throughput

- **REGR-01**: On-chain order pre-registration path as an alternative to live validation (if the V2 CLOB API rejects non-standard signature blobs)

## Out of Scope

Explicitly excluded. Documented to prevent scope creep.

| Feature | Reason |
|---------|--------|
| Off-chain co-signer / policy engine | On-chain live validation is already trustless; a co-signer adds a trusted component for no security gain |
| On-chain trader payout / performance fee | Any trader withdrawal path weakens the core guarantee; compensation handled off-chain |
| Upgradeable contract logic | Immutable by design — owner can exit and migrate; an upgrade slot is pure added attack surface |
| Legacy Polymarket AMM (FixedProductMarketMaker) | Deprecated and illiquid |
| Non-Polygon chains | Polymarket is Polygon-only |
| Eliminating economic loss from in-whitelist collusion | On-chain cannot price an unresolved market; loss is bounded by guardrails, not eliminated — documented residual risk |

## Traceability

Which phases cover which requirements. Populated during roadmap creation.

| Requirement | Phase | Status |
|-------------|-------|--------|
| CUST-01 | Phase 1 | Complete |
| CUST-02 | Phase 1 | Complete |
| CUST-03 | Phase 1 | Complete |
| WTHD-01 | Phase 1 | Complete |
| WTHD-02 | Phase 1 | Complete |
| WTHD-03 | Phase 1 | Complete |
| ACCS-01 | Phase 1 | Complete |
| ACCS-02 | Phase 1 | Complete |
| ACCS-03 | Phase 1 | Complete |
| ACCS-04 | Phase 1 | Complete |
| ACCS-05 | Phase 1 | Complete |
| ACCS-06 | Phase 1 | Complete |
| WHTL-01 | Phase 2 | Complete |
| WHTL-02 | Phase 2 | Complete |
| WHTL-03 | Phase 2 | Complete |
| CTFA-01 | Phase 3 | Complete |
| CTFA-02 | Phase 3 | Complete |
| CTFA-03 | Phase 3 | Complete |
| CLOB-01 | Phase 4 | Complete |
| CLOB-02 | Phase 4 | Complete |
| CLOB-04 | Phase 4 | Complete |
| CLOB-05 | Phase 4 | Complete |
| CLOB-06 | Phase 4 | Complete |
| CLOB-03 | Phase 5.1 | Pending |
| GRD-01 | Phase 5.1 | Pending |
| GRD-02 | Phase 5.1 | Pending |
| GRD-03 | Phase 5.1 | Pending |
| GRD-04 | Phase 5.1 | Pending |
| DEPL-01 | Phase 6 | Pending |
| DEPL-02 | Phase 6 | Pending |
| QUAL-01 | Phase 7 | Pending |
| QUAL-02 | Phase 7 | Pending |
| QUAL-03 | Phase 7 | Pending |
| NEGR-01 | v2 milestone | Deferred (multi-outcome / NegRiskCtfExchangeV2 — out of v1 scope) |
| NEGR-02 | v2 milestone | Deferred (NegRiskAdapter — out of v1 scope) |
| REGR-01 | killed | Killed 2026-05-23 — on-chain order pre-registration cannot fit the <200ms latency budget; live validation is the sole path |

**Coverage:**
- v1 requirements: 33 total (the itemized list contains 33; the earlier "27" header count was inaccurate — categories sum to CUST 3 + WTHD 3 + ACCS 6 + WHTL 3 + CLOB 6 + CTFA 3 + GRD 4 + DEPL 2 + QUAL 3 = 33)
- Mapped to phases: 33 ✓
- Unmapped: 0 ✓
- Duplicates: 0 ✓

---
*Requirements defined: 2026-05-22*
*Last updated: 2026-05-22 after roadmap creation*
