# Project Research Summary

**Project:** Polymarket Owner-Trader Vault
**Domain:** EVM smart-contract vault — Polygon / Polymarket CLOB trading with structural owner-trader key separation
**Researched:** 2026-05-22
**Confidence:** HIGH (on-chain facts verified against cloned Polymarket/ctf-exchange source); MEDIUM (V2 CLOB API behavior)

## Executive Summary

This is a custom, immutable Solidity vault that custodies USDC and Polymarket ERC-1155 outcome tokens on Polygon. Its defining characteristic is structural separation between a withdrawal key (owner) and a trading key: the trading key can place Polymarket CLOB orders and perform CTF split/merge/redeem operations, but it structurally cannot move any asset to an address outside the vault. The separation is enforced by contract architecture — not by policy or a trusted off-chain component.

The vault is the Polymarket account itself. It uses the POLY_1271 signature path (SignatureType = 3), verified in Signatures.sol of the cloned Exchange source: at settlement the Exchange staticcalls vault.isValidSignature(hash, sigBlob). The primary architecture embeds the full order contents into the signature blob so the vault can validate the market whitelist, price band, fee cap, and loss circuit breaker live at settlement time — zero on-chain transactions per order placement. A pre-registration fallback exists if the V2 CLOB API rejects non-standard blobs; this is the single highest-priority unknown that must be probed before the EIP-1271 phase can be finalised.

The critical implementation risk is correctness of EIP-712 order hashing: the vault must replicate the Exchange's ORDER_TYPEHASH and hashOrder encoding exactly. Any deviation means every order is permanently rejected, with no upgrade path because the contract is immutable. This is fully mitigable with a fork test asserting hash equality against the live Exchange. A close second is the staticcall constraint on isValidSignature — no state writes are possible inside it, which shapes the entire guardrail state-update architecture.

## Key Findings

### Recommended Stack

Foundry (forge/cast/anvil) is the unambiguous choice: Polymarket's own repos use it, it supports Polygon fork tests natively, and its invariant fuzzer is required for security-review prep. Solidity 0.8.24+ (the Exchange pins 0.8.15; OrderStructs.sol permits any <0.9.0). OpenZeppelin Contracts v5 for Ownable2Step, ReentrancyGuard, ERC1155Holder, SafeERC20, and EIP712. solady for SignatureCheckerLib and ECDSA — the same libraries the Exchange uses, eliminating a class of encoding mismatches.

**Core technologies:**
- Solidity ^0.8.24: current 0.8.x for security patches; OZ5 requires >=0.8.20
- Foundry (latest stable): fork tests, fuzzer, invariant runner, deployment scripts
- OpenZeppelin Contracts ^5.x: battle-tested custody primitives
- solady (latest): SignatureCheckerLib — same dependency as CTFExchange, prevents encoding divergence

### Expected Features

**Must have (table stakes):**
- USDC + ERC-1155 CTF token custody — vault cannot function without it
- Owner-only withdrawal — the entire value proposition
- EIP-1271 isValidSignature with exact EIP-712 hash replication — required to be a POLY_1271 maker
- Trading-key ECDSA authorization inside isValidSignature — without it, any address could forge a valid order
- Market whitelist enforced at settlement — blocks attacker-created markets
- Order cancellation and nonce increment via vault — required for active trading key management
- CTF split / merge / redeem — collateral <-> outcome token conversion is integral to CLOB trading
- Emergency pause and trading-key rotation / revocation — operational safety

**Should have (competitive):**
- Live on-chain order validation (order contents in blob) — zero-latency placement for active trader
- Loss guardrails: price band + fee cap + per-epoch USDC cap + realized-loss circuit breaker — bounds in-whitelist collusion loss
- Factory with CREATE2 — deterministic vault addresses, isolated per-owner

**Defer (v2+):**
- NegRisk multi-outcome market support — separate Exchange deployment with different domain separator
- Pre-registration fallback (REGR-01) — add only if V2 API rejects non-standard blobs

### Architecture Approach

The vault is a single non-upgradeable contract inheriting Ownable2Step, ReentrancyGuard, and ERC1155Holder. All EIP-712 order hashing lives in a pure library (OrderHashLib) with no storage, making it independently auditable. A minimal VaultFactory deploys isolated vaults via CREATE2. isValidSignature is a pure view function — all guardrail state updates happen through ERC-1155 receiver hooks and an explicit post-settlement recording call, not inside the staticcall path.

**Major components:**
1. PolymarketVault — custody, access control, EIP-1271 validation, guardrails, CTF actions, owner admin
2. OrderHashLib — pure library replicating CTFExchange EIP-712 domain + ORDER_TYPEHASH + hashOrder
3. VaultFactory — CREATE2 deployment; stateless after deployVault(owner)
4. ICTFExchange / IConditionalTokens — thin interfaces (only functions the vault calls)

### Critical Pitfalls

1. **Writing state inside isValidSignature** — the Exchange calls it via staticcall; any SSTORE silently kills every order. All guardrail writes go through ERC-1155 hooks only.
2. **EIP-712 hash mismatch** — wrong field order, wrong enum encoding, or wrong domain string makes every order permanently invalid. Fork test against live Exchange is mandatory.
3. **signer != maker for POLY_1271** — verifyPoly1271Signature requires signer == maker == vault. The trading key EOA is authorized internally, not in the Exchange-level signer field.
4. **Trading key bypasses whitelist via splitPosition** — the whitelist check must be applied inside splitPosition and mergePositions, not only inside isValidSignature.
5. **V2 CLOB API rejecting non-standard blob** — the live-validation path uses a ~465-byte signature blob; if the API rejects it, the entire EIP-1271 implementation must pivot to pre-registration. Probe this in Phase 4 before writing guardrail code.

## Implications for Roadmap

Based on research, suggested phase structure (Vertical MVP, 7 phases):

### Phase 1: Vault Skeleton — Custody + Withdrawal + Access Control
**Rationale:** The structural guarantee (trading key cannot withdraw) must be the first thing that exists and is tested. Everything else is built on top of it. nonReentrant applied from day one — cheaper than retrofitting.
**Delivers:** PolymarketVault with USDC + ERC-1155 custody, onlyOwner withdrawal, trading-key role (set/rotate/revoke), emergency pause (blocks trading key, not owner), two-step ownership transfer, ERC1155Holder hooks, ReentrancyGuard on all entry points.
**Addresses:** CUST-01/02/03, WTHD-01/02/03, ACCS-01/02/03/04/05/06
**Avoids:** Reentrancy pitfall (guard applied from start); pause-blocks-withdrawal pitfall (pause scoped to trading key only).

### Phase 2: Market Whitelist + Owner Admin
**Rationale:** The whitelist is the primary defense against attacker-created markets and must exist before any trading-key action that touches a market is implemented. De-whitelist + cancel flow is designed here before orders exist.
**Delivers:** addMarket(conditionId, yesTokenId, noTokenId), removeMarket(conditionId) (owner-only), whitelist query helpers, de-whitelist atomically cancels open orders (documented flow even if not yet automated).
**Addresses:** WHTL-01/02/03
**Avoids:** Stale order after de-whitelist pitfall; trading key bypassing whitelist.

### Phase 3: On-Chain CTF Actions for the Trading Key
**Rationale:** Split / merge / redeem are the on-chain primitives the trading key needs independently of CLOB trading. They are simpler to implement and test than EIP-1271, and they exercise USDC + ERC-1155 approvals and CTF integration before the complex validation path is added.
**Delivers:** splitPosition(conditionId, amount) (whitelist-gated), mergePositions(conditionId, amount) (whitelist-gated), redeemPositions(conditionId, indexSets) (callable by anyone), USDC and ERC-1155 approvals to Exchange and CTF set in constructor.
**Addresses:** CTFA-01/02/03
**Avoids:** Missing CTF approvals pitfall; trading key splitting into non-whitelisted market.

### Phase 4: EIP-1271 CLOB Order Validation (Live Validation Path)
**Rationale:** The most complex and highest-risk phase. OrderHashLib + exact EIP-712 replication + fork test asserting hash equality against the live Exchange. V2 CLOB API probe gates whether live validation or pre-registration is the primary path. cancelOrder and incrementNonce pass-throughs implemented here because they require the vault to be the Exchange msg.sender.
**Delivers:** OrderHashLib.sol (pure library, fork-tested), isValidSignature(hash, blob) (view, staticcall-verified), trading-key ECDSA sig check, whitelist + basic fee-cap check inside isValidSignature, cancelOrder(Order) and incrementNonce() vault pass-throughs, V2 API probe result documented.
**Addresses:** CLOB-01/02/04/05/06
**Avoids:** EIP-712 hash mismatch (fork test gate), staticcall violation (view-only gate), signer != maker (unit test gate), taker-field non-zero (documented convention).
**Research flag:** V2 API blob-size probe is a hard gate here. If the API rejects non-standard blobs, REGR-01 pre-registration must be designed and added before Phase 5 proceeds.

### Phase 5: Loss Guardrails
**Rationale:** Price band, fee cap, per-epoch net-USDC-deployed cap, and realized-loss circuit breaker are all reads inside isValidSignature (staticcall-safe). Their state is updated via ERC-1155 hooks and post-settlement recording. This phase is sequenced after Phase 4 so the hook architecture is already in place.
**Delivers:** Price band check in isValidSignature (makerAmount / takerAmount ratio), fee cap check (owner-configurable, hard max 1000 bps from Exchange), per-epoch USDC counter (read in isValidSignature, written in onERC1155Received), realized-loss tracker + circuit breaker auto-pause, owner configuration for all guardrail params, resetCircuitBreaker() owner function.
**Addresses:** CLOB-03, GRD-01/02/03/04
**Avoids:** Fee drain (T4), bounded collusion loss (T3 residual risk documented).

### Phase 6: Factory + Deployment Scripts
**Rationale:** Factory is functionally independent of the vault's internal logic and is fastest to build once the vault is feature-complete. CREATE2 gives deterministic addresses. Deployment scripts exercise the full construction path.
**Delivers:** VaultFactory.sol (CREATE2 deployVault(owner)), DeployFactory.s.sol, DeployVault.s.sol, Polygon mainnet deployment configuration.
**Addresses:** DEPL-01/02
**Avoids:** Non-isolated vault state (each deployment is independent).

### Phase 7: Security-Review Prep — Invariant Tests, Fork Integration, Threat-Model Doc
**Rationale:** External audit requires invariant tests, NatSpec, and a threat-model document. Fork integration tests exercise the full CLOB settlement flow against real Polygon contracts. This phase gates the handoff to an auditor.
**Delivers:** Invariant test suite (vault balance invariants, guardrail monotonicity), fork integration test exercising matchOrders with a real POLY_1271 vault on a Polygon fork, NatSpec on all public/external functions, THREAT_MODEL.md (T1-T9 with mitigations), slither run with findings triaged.
**Addresses:** QUAL-01/02/03
**Avoids:** All pitfalls — this phase is the verification layer, not the prevention layer.

### Phase Ordering Rationale

- Phases 1-2 before any trading: the "cannot withdraw" guarantee and market whitelist are the core security properties; they must exist before any trading-key action that touches markets.
- Phase 3 before Phase 4: CTF actions exercise the approval infrastructure and ERC-1155 hooks that Phase 4's guardrail state-update architecture depends on.
- Phase 4 is the architecture branch point: the V2 API probe result determines whether live validation or pre-registration is primary. This must be resolved before guardrail counters are built in Phase 5.
- Phase 5 after Phase 4: guardrail reads in isValidSignature depend on the hook architecture established in Phase 4; building them in order avoids redesign.
- Factory last (Phase 6): vault must be complete before wrapping in a factory; factory is thin and adds no vault logic.
- Security prep last (Phase 7): invariant tests and auditor prep are most valuable after the full feature set is locked.

### Research Flags

Phases requiring deeper technical investigation during planning:
- **Phase 4:** V2 CLOB API non-standard blob probe — undocumented behavior; must be tested against the live API before finalising the isValidSignature signature blob format. MEDIUM confidence.
- **Phase 4:** USDC native vs. bridged (USDC.e) on Polygon at deploy time — token address may differ; verify at implementation time. MEDIUM confidence.
- **Phase 5:** Guardrail counter atomicity in batch settlements — fork-test a batch matchOrders call that fills multiple vault orders and verify the per-epoch counter is updated correctly for all fills before the circuit breaker check fires.

Phases with standard, well-understood patterns (skip additional research):
- **Phase 1:** Ownable2Step, ReentrancyGuard, ERC1155Holder — established OZ patterns.
- **Phase 2:** Mapping-based whitelist — trivial.
- **Phase 6:** CREATE2 factory — standard pattern.

## Confidence Assessment

| Area | Confidence | Notes |
|------|------------|-------|
| Stack | HIGH | Verified against cloned Exchange foundry.toml and dependency imports |
| On-chain features | HIGH | Verified against OrderStructs.sol, Signatures.sol, Trading.sol, Fees.sol, NonceManager.sol, CTFExchange.sol |
| Architecture | HIGH | EIP-712 hash, staticcall constraint, signer==maker requirement — all source-verified |
| Pitfalls | HIGH (on-chain) / MEDIUM (API) | On-chain pitfalls verified in source; V2 API blob behavior is operationally unverified |
| V2 CLOB API behavior | MEDIUM | POLY_1271 flow documented; non-standard blob tolerance is undocumented |
| USDC address | MEDIUM | Historically USDC.e on Polygon; native USDC migration status verified at deploy time |

**Overall confidence:** HIGH for the build plan; MEDIUM for the live-validation path pending the V2 API probe.

### Gaps to Address

- **V2 API blob-size tolerance:** Probe with a minimal POLY_1271 order using a non-standard blob at the start of Phase 4. If rejected, scope REGR-01 into Phase 4 or as a Phase 4.1.
- **USDC contract address on Polygon at deploy time:** Verify whether the Exchange's configured collateral is USDC.e (bridged) or native USDC before running deployment scripts. The vault's DEPL-02 owner-configurable addresses accommodate either.
- **Guardrail counter atomicity in batch settlements:** In Phase 5, fork-test a batch matchOrders call that fills multiple vault orders and verify the per-epoch counter is updated correctly for all fills before the circuit breaker check in the next call.

## Sources

### Primary (HIGH confidence)
- Cloned Polymarket/ctf-exchange at /tmp/poly-research/ctf-exchange/src/ — OrderStructs.sol (ORDER_TYPEHASH, SignatureType enum, Side enum), Signatures.sol (verifyPoly1271Signature), Hashing.sol (EIP-712 domain constructor args), CTFExchange.sol (domain name/version, onlyOperator trading functions), Trading.sol (_validateTaker, _cancelOrder, asset transfer flow), Fees.sol (MAX_FEE_RATE_BIPS = 1000), NonceManager.sol (incrementNonce), Assets.sol (CTF approval on construction), ERC1271Mock.sol (magic value 0x1626ba7e)
- PROJECT.md + REQUIREMENTS.md — locked decisions, v1 scope, threat model T1-T9

### Secondary (MEDIUM confidence)
- Polymarket developer documentation (V2 CLOB API, deposit wallet onboarding, POLY_1271 support) — operational behavior not verifiable from source alone
- Cloned Polymarket/neg-risk-ctf-adapter — confirmed NegRisk uses a separate NegRiskCtfExchange with its own domain separator; v2 scope boundary verified

### Tertiary (LOW confidence)
- USDC migration status on Polygon (native USDC vs. USDC.e) — must be verified against live chain state at deploy time

---
*Research completed: 2026-05-22*
*Ready for roadmap: yes*
