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
- [x] **CLOB-05**: A CLOB order settles only if it carries a valid trading-key authorization
- [x] **CLOB-06**: The vault can cancel its open orders and increment its Exchange nonce (bulk-cancel)

### On-Chain CTF Actions

- [x] **CTFA-01**: The trading key can split USDC into a complete set of outcome tokens for a whitelisted market
- [x] **CTFA-02**: The trading key can merge a complete set of outcome tokens back into USDC
- [x] **CTFA-03**: The trading key or owner can redeem resolved positions for USDC

### Loss Guardrails

- [ ] **GRD-01**: The vault enforces a per-epoch cap on net USDC deployed into trades
- [ ] **GRD-02**: The vault tracks cumulative realized USDC loss and auto-pauses trading when it exceeds an owner-set threshold
- [ ] **GRD-03**: The owner can configure the price band, fee cap, per-epoch net-USDC cap, and realized-loss threshold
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
| CLOB-03 | Phase 5 | Pending |
| GRD-01 | Phase 5 | Pending |
| GRD-02 | Phase 5 | Pending |
| GRD-03 | Phase 5 | Pending |
| GRD-04 | Phase 5 | Pending |
| DEPL-01 | Phase 6 | Pending |
| DEPL-02 | Phase 6 | Pending |
| QUAL-01 | Phase 7 | Pending |
| QUAL-02 | Phase 7 | Pending |
| QUAL-03 | Phase 7 | Pending |

**Coverage:**
- v1 requirements: 33 total (the itemized list contains 33; the earlier "27" header count was inaccurate — categories sum to CUST 3 + WTHD 3 + ACCS 6 + WHTL 3 + CLOB 6 + CTFA 3 + GRD 4 + DEPL 2 + QUAL 3 = 33)
- Mapped to phases: 33 ✓
- Unmapped: 0 ✓
- Duplicates: 0 ✓

---
*Requirements defined: 2026-05-22*
*Last updated: 2026-05-22 after roadmap creation*
