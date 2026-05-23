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
- [ ] CLOB orders are constrained on-chain to owner-whitelisted markets, a price band, and a fee cap
- [ ] Trading key can perform on-chain CTF actions (split / merge / redeem) — value-preserving, funds stay in vault
- [ ] Owner explicitly whitelists each tradeable market (conditionId / token pair)
- [ ] On-chain economic-loss guardrails: per-epoch net-USDC-deployed cap + realized-loss circuit breaker with auto-pause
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
*full* order — market in whitelist, price in band, fee capped — either (A) live,
with the order contents carried inside the order's `signature` field and decoded
during validation, or (B) via on-chain pre-registration of validated order
hashes. Both are fully on-chain and trustless. v1 targets (A) with (B) as a
fallback; the choice depends on whether Polymarket's V2 CLOB API accepts a
non-standard signature blob — an undocumented behavior to be probed early.

**Why withdrawal/trading separation holds structurally.** The vault has no
asset-to-arbitrary-address function callable by the trading key, and no generic
"execute arbitrary call." It grants token allowances only to the configured
Polymarket Exchange/CTF contracts, which can only ever return a maker's assets to
that same maker. The trading key can shuffle value between USDC and whitelisted
outcome tokens inside the vault — and nothing else.

**The shady-market / value-leak threat.** The owner's market whitelist blocks
attacker-created markets. Within whitelisted markets, a malicious trading key
colluding with a CLOB counterparty can still leak *bounded* value via bad-priced
trades (the CLOB picks the counterparty, not the trader). Price band + fee cap +
per-epoch net-USDC cap + a realized-loss circuit breaker bound this loss. On-chain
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
- **Trader profile**: active but not HFT (hundreds-to-thousands of orders/day, frequent re-pricing) — favors live validation over per-batch on-chain registration

## Key Decisions

| Decision | Rationale | Outcome |
|----------|-----------|---------|
| Off-chain orders validated by live on-chain validation (pre-registration as fallback) | Both are trustless; live validation gives zero-latency placement for an active trader. Fallback decided by a V2 API probe | — Pending |
| Custom, immutable purpose-built Solidity vault | POLY_1271 + EIP-712 order-hash + market/price validation logic is too specific for Safe/Zodiac or ERC-4337 to host cleanly | — Pending |
| Owner explicitly whitelists each market (conditionId) | Strongest defense against attacker-created "shady" markets | — Pending |
| v1 scope = binary CLOB + CTF redeem/split/merge | Covers the core use case; multi-outcome (NegRisk) deferred | — Pending |
| Loss guardrails = whitelist + price band + fee cap + per-epoch net-USDC cap + realized-loss circuit breaker | Oracle-free, low-maintenance bound on collusion loss | — Pending |
| Immutable logic; integration addresses owner-configurable | Smallest attack surface; owner can exit/migrate if a bug is found; Polymarket may redeploy Exchanges | — Pending |
| No on-chain trader payout, ever | Keeps the "trader can't withdraw" guarantee absolute | — Pending |
| One vault per owner, deployed via a minimal factory | Isolation — one bug cannot drain multiple owners | — Pending |
| The trading key acts only through narrow typed entrypoints (no generic call) | Makes "can't leak funds" airtight | — Pending |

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
*Last updated: 2026-05-22 after initialization*
