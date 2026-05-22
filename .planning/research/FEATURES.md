# Feature Research

**Domain:** EVM smart-contract vault — Polygon / Polymarket CLOB trading with owner-trader separation
**Researched:** 2026-05-22
**Confidence:** HIGH (on-chain features verified against cloned source; CLOB API features MEDIUM)

## Feature Landscape

### Table Stakes (Integrators / Owners Expect These)

Features the vault must have or it does not function as a Polymarket account at all.

| Feature | Why Expected | Complexity | Notes |
|---------|--------------|------------|-------|
| USDC and ERC-1155 CTF token custody | A vault that can't hold assets is not a vault | LOW | `ERC1155Holder` + USDC balance; vault address is the Polymarket account |
| Owner-only withdrawal | The entire value proposition; missing this = no security model | LOW | Single `onlyOwner` guard on all `transfer*` functions; structurally enforced, not policy |
| EIP-1271 `isValidSignature` | Required to act as a `POLY_1271` maker on the CTF Exchange; verified in `Signatures.sol` | HIGH | Must return `0x1626ba7e`; is called via staticcall — no state writes allowed in the implementation |
| EIP-712 order hash replication | Exchange validates the hash internally; a mismatch means every order is rejected | HIGH | Must replicate domain name "Polymarket CTF Exchange", version "1", `ORDER_TYPEHASH` with exact field order (verified in `Hashing.sol` + `OrderStructs.sol`) |
| Trading-key signature check inside `isValidSignature` | Without this, anyone who knows the vault address can forge a valid order | HIGH | Trading key EOA signs the 32-byte EIP-712 order hash; vault verifies the ECDSA sig inside `isValidSignature` |
| `cancelOrder` / `incrementNonce` pass-through | Required for the trading key (or owner) to cancel open orders or bulk-cancel via nonce bump; `cancelOrder` requires `msg.sender == order.maker` | MEDIUM | Vault must call Exchange's `cancelOrder` passing the order struct with vault as maker; `incrementNonce` requires `msg.sender == vault` |
| On-chain CTF split / merge / redeem | Trading requires collateral ↔ outcome-token conversion; redeem is how profits are collected | MEDIUM | All three are permissionless CTF primitives; value stays inside vault |
| Owner whitelist management | Without it, the trading key can trade attacker-created markets | LOW | Add/remove (conditionId, YES tokenId, NO tokenId) entries; trading key cannot touch this |
| Emergency pause | Owner must be able to freeze trading instantly without revoking the trading key permanently | LOW | Pausable pattern; pause blocks `isValidSignature` returning magic value |
| Trading key rotation / revocation | Key compromise must be recoverable without migrating the vault | LOW | Single `address` state variable; `setTradingKey(address)` onlyOwner |

### Differentiators (Competitive Advantage)

Features that make this vault genuinely novel vs. Polymarket's built-in proxy wallets.

| Feature | Value Proposition | Complexity | Notes |
|---------|-------------------|------------|-------|
| Structural trading/withdrawal key separation | Polymarket's own proxy and Gnosis Safe paths use a single signer with full power; this vault is the only approach where the trading key structurally cannot withdraw | HIGH | The entire vault design; no comparable on-chain primitive exists in the Polymarket ecosystem |
| Live on-chain order validation inside `isValidSignature` | Zero-latency order placement (no pre-registration tx); guardrails enforced at settlement time by decoding order contents from the signature blob | HIGH | Depends on V2 CLOB API accepting non-standard blob; MEDIUM confidence on API behaviour |
| Oracle-free loss guardrails | Price band + per-epoch USDC cap + realized-loss circuit breaker with auto-pause; all computable on-chain from trade amounts without an external price feed | HIGH | Bounded, not eliminated; documented residual risk for in-whitelist collusion |
| Market whitelist enforced at settlement | Even if the trading key tries to submit a non-whitelisted order, `isValidSignature` rejects it before Exchange settlement can proceed | MEDIUM | Re-checked at settlement time (live validation) — stale de-whitelist is safe |
| Per-epoch net-USDC-deployed cap | Bounds total capital at risk within an owner-defined time window; resets automatically | MEDIUM | Requires epoch bookkeeping in `isValidSignature` context (staticcall-safe read) |
| Immutable logic, owner-configurable integration addresses | Owner can point to a new Exchange or CTF deployment if Polymarket upgrades, without migrating the vault | LOW | Only integration addresses are mutable; no logic upgrades |

### Anti-Features (Commonly Requested, Often Problematic)

| Feature | Why Requested | Why Problematic | Alternative |
|---------|---------------|-----------------|-------------|
| Generic `execute(address target, bytes calldata data)` for trading key | Seems convenient for calling any Polymarket function | Lets the trading key call arbitrary contracts; a colluding trader could call a token `transfer` or a malicious contract | Narrow typed entrypoints: `placeOrder` (signs order hash), `splitPosition`, `mergePositions`, `redeemPositions`, `cancelOrder`, `incrementNonce` |
| Upgradeable proxy (owner can upgrade logic) | Future-proofing | An upgrade path is a withdrawal-key bypass; a compromised owner upgrades the vault to a drain contract | Immutable logic; migrate to a new vault if needed |
| On-chain trader payout / performance-fee withdrawal | Incentive alignment | Any trader-callable path to move USDC out of the vault weakens the core guarantee, even if gated on a formula | Compensation handled off-chain entirely |
| Taker address pinning in orders | Seems like it could reduce MEV / counterparty risk | `_validateTaker` in Trading.sol enforces `taker == address(0) || taker == msg.sender (operator)`; pinning a specific counterparty is not supported by the Exchange | Set `taker = address(0)` (public order); counterparty selection is off-chain CLOB matching |
| Multi-owner / multisig withdrawal key built into the vault | Shared ownership | Adds complexity and failure modes; if the owner wants multisig, they can make the owner address a Gnosis Safe externally | Set the vault owner to a Gnosis Safe address |

## Feature Dependencies

```
[EIP-1271 isValidSignature]
    └──requires──> [EIP-712 order hash replication]
    └──requires──> [Trading-key signature check]
    └──requires──> [Market whitelist]
    └──requires──> [Price band + fee cap guardrails]
    └──requires──> [Staticcall-safe read of circuit-breaker state]

[CTF split / merge]
    └──requires──> [USDC and ERC-1155 custody]
    └──requires──> [Market whitelist] (trading key must only split into whitelisted markets)

[cancelOrder / incrementNonce]
    └──requires──> [USDC and ERC-1155 custody] (vault is maker — must be deployed)

[Loss circuit breaker auto-pause]
    └──requires──> [Realized-loss tracking]
    └──requires──> [Emergency pause]

[Factory deployment]
    └──requires──> [Complete vault implementation]
```

### Dependency Notes

- **EIP-1271 requires EIP-712 replication:** The Exchange hashes the order with its own domain separator and passes the resulting hash to `isValidSignature`; the vault must recompute the same hash from the order contents embedded in the signature blob.
- **isValidSignature is staticcall-safe:** The Exchange calls it via `SignatureCheckerLib.isValidSignatureNow`, which uses staticcall. Any guardrail state reads inside `isValidSignature` must be reads only — writes to the circuit breaker must happen via a separate `onERC1155Received` or `afterSettle` hook, not inside `isValidSignature`.
- **Market whitelist blocks CTF split:** The trading key should only be able to `splitPosition` into markets on the whitelist; otherwise it could accumulate outcome tokens in an unresolvable market.

## MVP Definition

### Launch With (v1)

- [x] USDC + ERC-1155 CTF token custody (CUST-01 to CUST-03)
- [x] Owner-only withdrawal (WTHD-01 to WTHD-03)
- [x] Access control: owner vs trading key, rotation, revocation, emergency pause, two-step ownership transfer (ACCS-01 to ACCS-06)
- [x] Market whitelist: add/remove by owner, enforced on all trading-key actions (WHTL-01 to WHTL-03)
- [x] EIP-1271 CLOB order validation: `isValidSignature` + EIP-712 hash replication + trading-key sig check (CLOB-01 to CLOB-05)
- [x] Order cancellation and nonce increment via vault (CLOB-06)
- [x] On-chain CTF split / merge / redeem for trading key (CTFA-01 to CTFA-03)
- [x] Loss guardrails: price band, fee cap, per-epoch net-USDC cap, realized-loss circuit breaker (GRD-01 to GRD-04)
- [x] Factory deployment (DEPL-01 to DEPL-02)
- [x] Automated test suite + security-review prep (QUAL-01 to QUAL-03)

### Add After Validation (v1.x)

- [ ] On-chain order pre-registration path (REGR-01) — add if V2 CLOB API rejects non-standard signature blobs; probe during Phase 4

### Future Consideration (v2+)

- [ ] NegRisk (multi-outcome markets) — NegRiskCtfExchange is a separate contract with its own EIP-712 domain separator; adds a second Exchange integration + NegRiskAdapter split/merge; deferred until binary CLOB is validated
- [ ] Batch order submission helpers — convenience scripts for the trading key; not a contract feature

## Feature Prioritization Matrix

| Feature | Owner Value | Implementation Cost | Priority |
|---------|-------------|---------------------|----------|
| Owner-only withdrawal | HIGH | LOW | P1 |
| EIP-1271 / POLY_1271 trading | HIGH | HIGH | P1 |
| EIP-712 order hash replication | HIGH | HIGH | P1 |
| Market whitelist | HIGH | LOW | P1 |
| Access control (rotation, revocation, pause) | HIGH | LOW | P1 |
| CTF split / merge / redeem | HIGH | MEDIUM | P1 |
| Loss guardrails (price band, fee cap) | HIGH | MEDIUM | P1 |
| Per-epoch USDC cap + realized-loss circuit breaker | HIGH | MEDIUM | P1 |
| Order cancellation / nonce increment | MEDIUM | LOW | P1 |
| Factory deployment | MEDIUM | LOW | P1 |
| Invariant tests + NatSpec + threat-model doc | MEDIUM | MEDIUM | P1 |
| Pre-registration fallback (REGR-01) | MEDIUM | MEDIUM | P2 |
| NegRisk multi-outcome trading | LOW | HIGH | P3 |

**Priority key:** P1 = v1 launch; P2 = add after V2 API probe; P3 = v2+

## Competitor Feature Analysis

| Feature | Polymarket Proxy Wallet | Gnosis Safe (POLY_GNOSIS_SAFE) | This Vault |
|---------|------------------------|-------------------------------|------------|
| Separate withdrawal and trading keys | No — single signer controls both | No — Safe signers control all actions | Yes — structural separation |
| On-chain guardrails against trading loss | None | None | Price band + fee cap + per-epoch cap + circuit breaker |
| Market whitelist | None | None | Owner-managed, enforced at settlement |
| Key rotation without funds migration | No (proxy is tied to an EOA) | Yes (add/remove owners) | Yes (single state variable) |
| Smart-contract wallet CLOB trading | POLY_PROXY path | POLY_GNOSIS_SAFE path | POLY_1271 path |

## Sources

- Cloned `Polymarket/ctf-exchange` — `OrderStructs.sol` (SignatureType enum, POLY_1271 comment), `Signatures.sol` (`verifyPoly1271Signature`), `Trading.sol` (`_validateTaker`, `_cancelOrder`), `NonceManager.sol` (`incrementNonce`), `CTFExchange.sol` (onlyOperator trading functions)
- PROJECT.md + REQUIREMENTS.md — locked decisions, v1 vs v2 scope

---
*Feature research for: EVM smart-contract vault / Polymarket CLOB owner-trader separation*
*Researched: 2026-05-22*
