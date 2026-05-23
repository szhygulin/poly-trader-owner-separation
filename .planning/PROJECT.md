# Polymarket Owner-Trader Vault

## What This Is

A smart-contract vault on Polygon that lets a fund owner delegate Polymarket
trading to a separate party — without giving that party any ability to withdraw
funds. The vault custodies the USDC and Polymarket outcome tokens; a restricted
"trading key" can place trades within owner-set guardrails, while a separate
"withdrawal key" is the only key that can move value out. It is for owners who
want a trader to operate their Polymarket capital with a structural, on-chain
guarantee against theft.

## Core Value

The trading key can trade but can **never** withdraw funds or leak value to an
attacker. The withdrawal/trading separation must be a structural on-chain
guarantee — not a policy, not a trusted off-chain component.

## Requirements

### Validated

<!-- Shipped and confirmed valuable. -->

(None yet — ship to validate)

### Active

<!-- Current scope. Building toward these. -->

- [ ] Vault custodies USDC and Polymarket outcome tokens (ERC-1155 CTF positions) on Polygon
- [ ] Only the withdrawal key (owner) can transfer assets out of the vault
- [ ] Trading key can place Polymarket CLOB orders via the `POLY_1271` signature path
- [ ] CLOB orders are constrained on-chain to owner-whitelisted markets and a price band (fee cap removed in V2 retrofit — V2 Orders have no `feeRateBps` field; fee defense shifted to off-chain monitoring per Phase 4 V2 delta §9.4)
- [ ] Trading key can perform on-chain CTF actions (split / merge / redeem) — value-preserving, funds stay in vault
- [ ] Owner explicitly whitelists each tradeable market (conditionId / token pair)
- [ ] On-chain economic-loss guardrails: per-epoch net-PMCT-deployed cap + realized-loss circuit breaker with auto-pause
- [ ] Owner can rotate/revoke the trading key and emergency-pause all trading instantly
- [ ] A factory deploys one isolated vault per owner
- [ ] Comprehensive automated test suite and security-review preparation

### Out of Scope

<!-- Explicit boundaries. Includes reasoning to prevent re-adding. -->

- Multi-outcome (NegRisk) markets — deferred to v2; binary CLOB covers the core use case, NegRisk adds a second Exchange + adapter
- Off-chain co-signer / policy engine — unnecessary; on-chain live validation is already trustless
- On-chain trader payout / performance fee — the trader withdraws nothing from the vault, ever; compensation is handled off-chain
- Upgradeable contract logic — immutable by design; the owner can always exit and migrate, so an upgrade slot is pure added attack surface
- Legacy Polymarket AMM (FixedProductMarketMaker) — deprecated and illiquid
- Non-Polygon chains — Polymarket is Polygon-only
- Polymarket API onboarding (KYB/KYC, account provisioning, deposit-wallet registration) — trader's responsibility
- Signer infrastructure (HSM/KMS selection, key custody, co-location, latency engineering) — trader's responsibility; the contract verifies whichever signature the trading key produces
- Off-chain bot logic (order generation, signal pipeline, market-data feeds, monitoring) — trader's responsibility

## Context

**Polymarket architecture (verified against cloned `Polymarket/ctf-exchange` source).**
Polymarket is a hybrid CLOB: orders are matched off-chain by Polymarket's operator
and settled on-chain on Polygon via the CTF Exchange contract. There is no
operator-free on-chain *trading* mode — the only permissionless on-chain actions
are the Conditional Tokens Framework (CTF) primitives `split` / `merge` / `redeem`,
which mint/redeem complete outcome-token sets at a fixed $1-per-set.

**Why a smart-contract vault can trade off-chain.** The CTF Exchange supports
`SignatureType.POLY_1271` (enum value 3), documented in source as "to be used by
smart contract wallets or vaults." The vault is the Polymarket account itself —
it is both `maker` and `signer` on every order. At settlement the Exchange calls
`vault.isValidSignature(hash, signature)` (EIP-1271).

**The EIP-1271 limitation and the fix.** `isValidSignature` receives only a
32-byte order hash, not the order contents. The vault therefore validates the
*full* order — market in whitelist, price in band — live, with the
order contents carried inside the order's `signature` field and decoded during
validation. This is fully on-chain and trustless. Pre-registration of validated
order hashes was considered as a fallback but ruled out: per-order on-chain
writes cannot fit the <200ms sign→book-ack budget. Live validation is the only
path. Acceptance of the carried-order-contents signature blob by Polymarket's V2
CLOB off-chain API is a trader-side prerequisite (see Open Risks).

**Why withdrawal/trading separation holds structurally.** The vault has no
asset-to-arbitrary-address function callable by the trading key, and no generic
"execute arbitrary call." It grants token allowances only to the configured
Polymarket Exchange/CTF contracts, which can only ever return a maker's assets to
that same maker. The trading key can shuffle value between USDC and whitelisted
outcome tokens inside the vault — and nothing else.

**The shady-market / value-leak threat.** The owner's market whitelist blocks
attacker-created markets. Within whitelisted markets, a malicious trading key
colluding with a CLOB counterparty can still leak *bounded* value via bad-priced
trades (the CLOB picks the counterparty, not the trader). Price band +
per-epoch net-PMCT cap + a realized-loss circuit breaker bound this loss. On-chain
the vault cannot know the fair price of an unresolved market, so this economic
loss is bounded, not eliminated — a documented residual risk. The "trader can
never withdraw" guarantee holds unconditionally regardless.

**Polymarket's own proxy wallets do not separate keys** — a single signer holds
full power including withdrawal — so this vault is genuinely new.

## Constraints

- **Tech stack**: Solidity + Foundry; Polygon mainnet — integrates the Polymarket CTF Exchange V2 (`0xE111…996B`, March 2026 audits), the V2 `CollateralOnramp` / `CollateralOfframp` / `CtfCollateralAdapter`, and the Gnosis Conditional Tokens Framework. Trading collateral is **PMCT** (`0xC011…2DFB`), not raw USDC — the vault wraps USDC.e → PMCT via the V2 onramp before trading and unwraps on withdrawal.
- **Security**: a funds-custody contract — immutable logic, narrow typed trading-key entrypoints, no generic external call, allowances scoped to Polymarket contracts only
- **Dependency**: contract-wallet (`POLY_1271`) CLOB trading requires Polymarket's V2 CLOB API and a "deposit wallet" onboarding flow — must be probed against the live API
- **Environment**: subagent web access is denied in this environment; domain research was performed by the orchestrator directly against cloned Polymarket source
- **Latency budget (trader-side, contract-impacting)**: trader operates under a <200ms sign→book-ack budget. The contract is designed so verification is a single staticcall pure view, keeping the contract-side latency contribution under 1ms. Signer architecture (HSM, in-memory PK, etc.) is the trader's choice.
- **Trader profile**: hundreds-to-thousands of orders/day with frequent re-pricing — live validation (no per-batch on-chain registration) is the only viable path within the latency budget.

## Key Decisions

| Decision | Rationale | Outcome |
|----------|-----------|---------|
| Live on-chain validation only (no pre-registration fallback) | Pre-registration cannot fit the <200ms latency budget; live validation is the sole path. CLOB-filter acceptance is a trader-side prerequisite (see Open Risks). | — Decided 2026-05-23 |
| Custom, immutable purpose-built Solidity vault | POLY_1271 + EIP-712 order-hash + market/price validation logic is too specific for Safe/Zodiac or ERC-4337 to host cleanly | — Decided: immutable, parametrized via owner setters only, never upgradable |
| Owner explicitly whitelists each market (conditionId) | Strongest defense against attacker-created "shady" markets | — Pending |
| v1 scope = binary CLOB + CTF redeem/split/merge | Covers the core use case; multi-outcome (NegRisk) deferred | — Pending |
| Loss guardrails = whitelist + price band + per-epoch net-PMCT cap + realized-loss circuit breaker | Oracle-free, low-maintenance bound on collusion loss (fee cap removed in V2 retrofit — V2 Orders have no `feeRateBps`; fee defense moved to off-chain monitoring) | — Pending (Phase 5.1) |
| Immutable logic; integration addresses owner-configurable | Smallest attack surface; owner can exit/migrate if a bug is found; Polymarket may redeploy Exchanges | — Decided 2026-05-23: confirmed; bug → drain + redeploy + re-onboard; no UUPS |
| No on-chain trader payout, ever | Keeps the "trader can't withdraw" guarantee absolute | — Pending |
| One vault per owner, deployed via a minimal factory | Isolation — one bug cannot drain multiple owners | — Pending |
| The trading key acts only through narrow typed entrypoints (no generic call) | Makes "can't leak funds" airtight | — Pending |
| Signer architecture (trader-side requirement) | Sub-200ms total sign→book-ack budget rules out cloud-MPC custodians like Turnkey (200-400ms); trader picks in-memory hardened PK or sub-50ms HSM/KMS in the CLOB's region | — Trader-side; documented as Open Risk |

## Open Risks

Risks the contract design does not eliminate, borne by the eventual operator:

- **CLOB maker-allowlist (untested).** Polymarket's V2 CLOB off-chain API may reject signed orders from any non-Polymarket-deployed contract regardless of correct EIP-1271 implementation. The contract's EIP-1271 surface is byte-correct against the cloned V2 Exchange source (`/tmp/poly-research/ctf-exchange-v2/`), but acceptance by the off-chain API is unverified. The trader must probe this against a deployed vault instance before committing capital. If rejected, the EIP-1271 maker plumbing (Phase 4) and the Phase 5 / 5.1 loss guardrails for CLOB activity become dead surface; the contract remains correct for CTF set arb, redemption, and custody.
- **Bounded value leak via bad-priced trades within whitelisted markets.** A malicious trading key colluding with a CLOB counterparty can leak bounded value via off-price fills. Price band + per-epoch net-PMCT cap + realized-loss circuit breaker (Phase 5.1) bound this loss; the contract cannot know fair prices on unresolved markets, so this is a residual risk, not eliminated. The "trader can never withdraw" guarantee holds unconditionally regardless.

## Evolution

This document evolves at phase transitions and milestone boundaries.

**After each phase transition** (via `/gsd-transition`):
1. Requirements invalidated? → Move to Out of Scope with reason
2. Requirements validated? → Move to Validated with phase reference
3. New requirements emerged? → Add to Active
4. Decisions to log? → Add to Key Decisions
5. "What This Is" still accurate? → Update if drifted

**After each milestone** (via `/gsd-complete-milestone`):
1. Full review of all sections
2. Core Value check — still the right priority?
3. Audit Out of Scope — reasons still valid?
4. Update Context with current state

---
*Last updated: 2026-05-23 after Phase 5 closure + strategy clarification*
