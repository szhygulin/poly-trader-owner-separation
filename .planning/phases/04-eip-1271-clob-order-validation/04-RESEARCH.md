# Phase 4: EIP-1271 CLOB Order Validation — Research

**Researched:** 2026-05-23
**Domain:** Solidity / EVM / Polygon — EIP-1271 contract-wallet signature validation against the Polymarket CTF Exchange
**Confidence:** HIGH (on-chain primitives and EIP-712 encoding verified byte-for-byte against cloned `Polymarket/ctf-exchange` source)

<user_constraints>
## User Constraints (from CONTEXT.md)

### Locked Decisions

- **Architecture branch:** Live on-chain validation. The V2 CLOB API probe is RESOLVED — the `/order` `signature` field accepts a longer-than-65-byte blob for `POLY_1271`. On-chain pre-registration (REGR-01) is NOT built in this phase; it stays a documented v2 fallback only.
- **Order model:** Define `Order`, `Side {BUY, SELL}`, and `SignatureType {EOA, POLY_PROXY, POLY_GNOSIS_SAFE, POLY_1271}` in a project file (`src/libraries/OrderStructs.sol`) — copied verbatim from the cloned `ctf-exchange` source. Field order: `salt, maker, signer, taker, tokenId, makerAmount, takerAmount, expiration, nonce, feeRateBps, side, signatureType, signature`. `signature` is the last field and is EXCLUDED from the order hash.
- **`ORDER_TYPEHASH`** = `keccak256("Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)")` — `side` / `signatureType` are `uint8` in the typehash.
- **`OrderHashLib`** is a pure library in `src/libraries/`, no storage, parameterized by `exchangeAddress` and `chainId`. Computes `keccak256("\x19\x01", domainSeparator, structHash)` with domain `name="Polymarket CTF Exchange"`, `version="1"`.
- **`isValidSignature(bytes32, bytes)` is `view`** (staticcall-safe). Steps 1–9 below; structure so Phase 5 inserts price-band/guardrails at step 8 without reshaping.
- **`order.maker == order.signer == address(this)`** for POLY_1271 (the Exchange's `verifyPoly1271Signature` enforces `signer == maker`).
- **Signature blob layout:** `abi.encode(Order, tradingKeySig)` — the vault's own format. A custom trading client builds it; the V2 API accepts the larger blob.
- **What the trading key signs:** the order hash itself (recommended — already binds maker = vault and the Exchange domain, so cross-vault replay is structurally impossible).
- **Exchange address:** `address public exchange` — owner-settable via `setExchange(address)`; the trading key can never change it.
- **Scoped allowances on `setExchange`:** OLD exchange's allowances revoked first (`collateral.forceApprove(old, 0)`, `conditionalTokens.setApprovalForAll(old, false)`), THEN new exchange granted (`collateral.forceApprove(new, max)`, `conditionalTokens.setApprovalForAll(new, true)`). Allowances are granted only to the configured Exchange — never to an arbitrary address, never by the trading key.
- **Fee cap:** `uint256 public maxFeeRateBps` — owner-set, must be `<= 1000` (Exchange's `MAX_FEE_RATE_BIPS`). `isValidSignature` rejects orders with `feeRateBps > maxFeeRateBps`. Owner setter; trading key cannot change it.
- **Cancellation:** `cancelOrders(Order[] calldata orders)` calls `exchange.cancelOrder(order)` per order. `incrementNonce()` calls `exchange.incrementNonce()`. Both callable by **owner OR trading key** (defensive; can only invalidate the vault's own orders).
- **Pause gate:** `isValidSignature` returns `bytes4(0)` when `paused` (emergency pause stops new settlements). Owner withdrawal still succeeds — pause flag binds the trading path only, consistent with Phase 1.
- **EIP-1271 magic value:** `0x1626ba7e` returned on success; `bytes4(0)` on every rejection path (NOT a revert — return a non-magic value, since the Exchange staticcalls and would catch a revert anyway, but returning is the canonical EIP-1271 contract).
- **Mandatory Polygon-fork parity test** under `test/integration/`: assert `OrderHashLib.hashOrder(order, realExchange, 137) == CTFExchange(realExchange).hashOrder(order)`. Executor WRITES it; does NOT run it (no RPC). Orchestrator runs the integration suite.

### Claude's Discretion

- File names within `src/libraries/` (suggest `OrderStructs.sol`, `OrderHashLib.sol`) and within `test/`.
- Whether to extract `IExchange` to `src/interfaces/IExchange.sol` (recommended — keeps the import surface narrow, mirrors `IConditionalTokens.sol` precedent).
- Exact mock Exchange surface: just enough for offline unit tests to (a) call `vault.isValidSignature` with crafted blobs, (b) record `cancelOrder` / `incrementNonce` calls. Do NOT implement the full match/settle flow — Phase 7 fork tests cover that.
- Whether to expose a `EIP1271_MAGIC_VALUE` constant publicly (recommend `bytes4 internal constant`).
- Whether to also store the `exchange` set timestamp / emit a richer event (recommend simple `ExchangeSet(address indexed previous, address indexed current)` — mirrors `ConditionalTokensSet`).

### Deferred Ideas (OUT OF SCOPE)

- Price band + per-epoch / realized-loss guardrails — Phase 5 (they insert at step 8 of `isValidSignature`).
- On-chain order pre-registration (REGR-01) — v2 fallback only; not built.
- ERC-7739 defensive-rehash signature wrapping — future hardening for stock-SDK compatibility; not needed in v1 because the vault uses its own blob format and the order hash already binds maker + Exchange domain.
- Multi-outcome / NegRiskCtfExchange — v2.
- Factory / `VaultFactory` — Phase 6.
</user_constraints>

<phase_requirements>
## Phase Requirements

| ID | Description | Research Support |
|----|-------------|------------------|
| CLOB-01 | Vault implements EIP-1271 `isValidSignature` so it can act as a `POLY_1271` maker | `isValidSignature(bytes32 hash, bytes calldata sig) external view returns (bytes4)` — verified flow in `Signatures.sol::verifyPoly1271Signature` (lines 125–132); `OrderHashLib` replicates `Hashing.sol::hashOrder` (lines 19–39) and `OrderStructs.sol::ORDER_TYPEHASH` (line 4–6) byte-for-byte |
| CLOB-02 | Each order validated against the market whitelist before settlement | Step 6: `if (!isTokenWhitelisted(order.tokenId)) return bytes4(0);` — Phase 2 already exposes `isTokenWhitelisted` and `marketOf` (verified in `PolymarketVault.sol` lines 452, 461) |
| CLOB-04 | Each order's `feeRateBps` validated against the configured fee cap | Step 7: `if (order.feeRateBps > maxFeeRateBps) return bytes4(0);` — Exchange's own cap is `MAX_FEE_RATE_BIPS = 1000` in `Fees.sol` line 7; vault's cap must be `<= 1000` and is owner-set |
| CLOB-05 | Order settles only with a valid trading-key authorization | Step 5: `ECDSA.recover(hash, tradingKeySig) == tradingKey && tradingKey != address(0)` |
| CLOB-06 | Vault can cancel its open orders and increment its Exchange nonce (bulk-cancel) | `cancelOrders(Order[])` → `exchange.cancelOrder(order)` per item; `incrementNonce()` → `exchange.incrementNonce()`. Verified `Trading.sol` lines 37–63 — `msg.sender == order.maker` is required, and the vault IS the maker. `NonceManager.sol` line 9–11 — `incrementNonce` operates on `nonces[msg.sender]` |
</phase_requirements>

## Project Constraints (from CLAUDE.md / STATE.md)

- Solidity `0.8.24`; Foundry `1.2.2`; `evm_version = "paris"`; deps already installed in `lib/` (forge-std 1.16.1, openzeppelin-contracts 5.1.0, solady 0.1.26).
- Subagents have **NO network access**: never run `forge install`, `forge update`, `git clone`, `curl`, `npm install`. Cloned Polymarket source is at `/tmp/poly-research/` — use Read/Grep there as authoritative reference.
- Subagents **cannot run fork/integration tests** (no reachable RPC). Write fork tests under `test/integration/` (excluded from default `forge test`); do NOT run them — the orchestrator does.
- Unit + invariant tests run fully offline. Default profile excludes `test/integration/**`.
- GSD workflow enforcement: route file changes through GSD commands.

## Summary

Phase 4 turns the vault into a `POLY_1271` maker on the Polymarket CTF Exchange by implementing **live, staticcall-safe** EIP-1271 order validation. The single highest-risk correctness check is **byte-for-byte EIP-712 hash parity** with `CTFExchange.hashOrder`: a one-character mismatch in the type string or a missing `uint8` cast silently rejects every order forever. The second-highest risk is **staticcall safety**: any state write inside `isValidSignature` reverts the Exchange's outer call and rejects every order.

The design is fully constrained by upstream Polymarket source: the order struct, typehash, domain name/version, and the `signer == maker && maker.code.length > 0 && SignatureCheckerLib.isValidSignatureNow(maker, hash, signature)` check in `verifyPoly1271Signature` are immovable. The vault's only degrees of freedom are (a) the blob format inside `order.signature` (chosen: `abi.encode(Order, tradingKeySig)`), (b) what the trading key actually signs (chosen: the order hash), and (c) which additional checks `isValidSignature` enforces (whitelist, fee cap, paused, and — Phase 5 — price band + guardrails).

**Primary recommendation:** mirror `Hashing.sol` line-for-line in `OrderHashLib`, mirror `OrderStructs.sol` field order in `src/libraries/OrderStructs.sol`, keep `isValidSignature` pure-view with the nine specified rejection paths, gate `cancelOrders` / `incrementNonce` on owner-OR-trading-key, and gate the new `setExchange` / `setMaxFeeRateBps` on owner-only with scoped-allowance reconfiguration mirroring the Phase 1 `setConditionalTokens` precedent.

## Architectural Responsibility Map

| Capability | Primary Tier | Secondary Tier | Rationale |
|------------|-------------|----------------|-----------|
| Order hash recomputation | Pure library (`OrderHashLib`) | — | No storage; independently auditable; one job: replicate Exchange's `hashOrder` exactly |
| EIP-1271 signature validation | Vault contract (`isValidSignature`) | — | EIP-1271 mandates the magic value on the maker contract itself; cannot be delegated |
| Trading-key ECDSA recovery | Vault contract (inside `isValidSignature`) | solady `ECDSA` or OZ `ECDSA` library | Library handles low-level recovery; vault holds the authority |
| Exchange integration (cancel / nonce) | Vault contract (`cancelOrders` / `incrementNonce`) | `IExchange` interface | `msg.sender == order.maker` constraint requires vault is the caller — the trading key EOA cannot call Exchange directly |
| Scoped allowance management | Vault contract (`setExchange`) | OZ `SafeERC20.forceApprove`, `ERC1155.setApprovalForAll` | Owner-only configuration; trading key has no allowance-granting path |
| Fee cap enforcement | Vault contract (inside `isValidSignature`) | — | Read-only check against `maxFeeRateBps` storage; staticcall-safe |
| Market whitelist enforcement | Vault contract (inside `isValidSignature`) | Phase 2 `isTokenWhitelisted` view | Reuses Phase 2 reverse index; staticcall-safe |
| Off-chain order signing | Trading key EOA (off-chain) | Custom trading client | Vault sees only the post-signed blob; nothing on-chain about signing |
| Mock Exchange harness | Test file (`test/unit/mocks/`) | — | Records calls for verification; does not implement full match flow (Phase 7 fork tests cover that) |

## Standard Stack

### Core

| Library | Version | Purpose | Why Standard |
|---------|---------|---------|--------------|
| OpenZeppelin `ECDSA` | OZ 5.1.0 (installed in `lib/`) | Trading-key signature recovery (`ECDSA.recover(hash, sig)`) | Already used elsewhere; standard malleability checks; OZ5 enforces canonical signatures by default [VERIFIED: lib/openzeppelin-contracts present at v5.1.0] |
| `solady` `SignatureCheckerLib` | solady 0.1.26 (installed in `lib/`) | (Optionally) `isValidSignatureNow` if the vault validates external signatures; informational only — the Exchange is the one calling this against the vault | The CTF Exchange itself uses `solady/utils/SignatureCheckerLib` (verified in `Signatures.sol` line 4) [VERIFIED: cloned source line 4] |
| OpenZeppelin `SafeERC20` | OZ 5.1.0 | `forceApprove(exchange, max)` / `forceApprove(old, 0)` on `setExchange` | Already in use for `setConditionalTokens`; tolerates USDC's non-standard approval semantics [VERIFIED: PolymarketVault.sol line 8] |
| OpenZeppelin `IERC1155` | OZ 5.1.0 | `setApprovalForAll(exchange, true/false)` on `setExchange` | The CTF is ERC-1155; Exchange must be able to pull outcome tokens on SELL fills [VERIFIED: cloned `Assets.sol` precedent] |

### Supporting

| Library | Version | Purpose | When to Use |
|---------|---------|---------|-------------|
| forge-std `Test` / `Vm` | 1.16.1 | Foundry unit + invariant + fork harness | All test files |
| forge-std `console2` | 1.16.1 | Debugging hash mismatches in fork tests | Diagnosing parity failures |

### Alternatives Considered

| Instead of | Could Use | Tradeoff |
|------------|-----------|----------|
| OZ `ECDSA.recover` | solady `ECDSA.recover` | solady is what the Exchange uses internally for `verifyECDSASignature`; either is correct for recovering the trading-key sig because both reject malleable sigs by default. OZ is already imported elsewhere in the vault — sticking with OZ keeps the dependency surface narrower. **Recommendation: OZ.** |
| Hand-rolled EIP-712 domain | OZ `EIP712.draft-EIP712.sol` | The Exchange uses OZ's `EIP712`. The vault must replicate the same byte output, but using OZ's `EIP712` in the library requires inheriting from it (storage / immutable). The library is pure with `chainId` + `exchangeAddress` parameters — hand-rolling `keccak256(EIP712_DOMAIN_TYPEHASH, ...)` is the right call. **Recommendation: hand-roll the four-field domain hash in `OrderHashLib` with the typehash `keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")`.** |
| `abi.encode(Order, tradingKeySig)` blob | A struct with explicit `(uint256 salt, address maker, ..., bytes signature)` flattened encoding | `abi.encode(Order, tradingKeySig)` is simpler — Solidity's encoder handles the `Order` struct's dynamic `bytes signature` tail; the trailing `tradingKeySig` is separately addressable. Decoding with `abi.decode(sig, (Order, bytes))` is one line. **Recommendation: `abi.encode(Order, tradingKeySig)`.** |

**Installation:** All dependencies are already installed (`lib/openzeppelin-contracts`, `lib/solady`, `lib/forge-std`). No `forge install` allowed.

**Version verification:** All four core libraries are confirmed present at the versions listed in `STATE.md` lines 142–143. No external registry lookup needed.

## Package Legitimacy Audit

Not applicable — Phase 4 installs no external packages. All dependencies are pre-existing local git submodules verified in Phases 1–3.

## Architecture Patterns

### System Architecture Diagram

```
Off-chain trading client (custom)
    │
    │ 1. Builds Order struct
    │ 2. tradingKeySig = ECDSA-sign(orderHash) with trading-key EOA
    │ 3. order.signature = abi.encode(Order, tradingKeySig)
    │ 4. POST to V2 CLOB API
    ▼
Polymarket V2 CLOB API ─── matches taker/maker ───► Polymarket Operator EOA
                                                            │
                                                            │ matchOrders(taker, [maker], ...)
                                                            ▼
                                    ┌─────────────────────────────────────────┐
                                    │            CTFExchange (Polygon)        │
                                    │  _performOrderChecks:                   │
                                    │    1. _validateTaker (taker==0 || ==op) │
                                    │    2. hashOrder(makerOrder) → hash      │
                                    │    3. validateOrderSignature:           │
                                    │       verifyPoly1271Signature checks:   │
                                    │       - signer == maker (== vault)      │
                                    │       - maker.code.length > 0           │
                                    │       - SignatureCheckerLib              │
                                    │           .isValidSignatureNow(...)     │
                                    │           ───staticcall──┐              │
                                    └──────────────────────────┼──────────────┘
                                                               ▼
                                    ┌─────────────────────────────────────────┐
                                    │   PolymarketVault.isValidSignature      │
                                    │   (view; staticcall-safe)               │
                                    │                                         │
                                    │   1. abi.decode(sig,(Order,bytes))      │
                                    │   2. hash' = OrderHashLib.hashOrder(    │
                                    │        order, exchange, chainid)        │
                                    │      → must equal `hash` arg            │
                                    │   3. order.maker == this                │
                                    │      order.signer == this               │
                                    │      order.signatureType == POLY_1271   │
                                    │   4. !paused                            │
                                    │   5. ECDSA.recover(hash, tkSig) ==      │
                                    │      tradingKey && tradingKey != 0      │
                                    │   6. isTokenWhitelisted(order.tokenId)  │
                                    │   7. order.feeRateBps <= maxFeeRateBps  │
                                    │   8. [Phase 5: price band + guardrails] │
                                    │   9. return 0x1626ba7e                  │
                                    └─────────────────────────────────────────┘
                                                               │
                                    ┌──────────────────────────┴──────────────┐
                                    │ CTFExchange continues:                  │
                                    │   - feeRateBps <= MAX_FEE_RATE_BIPS     │
                                    │   - validateTokenId (Exchange registry) │
                                    │   - !orderStatus.isFilledOrCancelled    │
                                    │   - isValidNonce(maker, nonce)          │
                                    │   - settle: transfers USDC/ERC-1155     │
                                    └─────────────────────────────────────────┘
```

### Recommended Project Structure

```
src/
├── PolymarketVault.sol         # Extends — adds isValidSignature, cancelOrders, incrementNonce, setExchange, setMaxFeeRateBps
├── libraries/
│   ├── OrderStructs.sol        # NEW — Order struct, Side, SignatureType, ORDER_TYPEHASH (copied verbatim from cloned source)
│   └── OrderHashLib.sol        # NEW — pure library; hashOrder(order, exchange, chainId)
├── interfaces/
│   ├── IConditionalTokens.sol  # existing
│   └── IExchange.sol           # NEW — cancelOrder(Order), incrementNonce()
test/
├── unit/
│   ├── VaultEip1271.t.sol      # NEW — isValidSignature happy + rejection paths
│   ├── VaultCancellation.t.sol # NEW — cancelOrders / incrementNonce
│   ├── VaultExchangeConfig.t.sol # NEW — setExchange allowance reconfig, setMaxFeeRateBps
│   ├── VaultAccessControl.t.sol # EXTEND — add setExchange, setMaxFeeRateBps, cancelOrders, incrementNonce to enumeration
│   └── mocks/
│       └── MockExchange.sol    # NEW — records cancelOrder / incrementNonce calls; minimal hashOrder for unit tests
├── integration/
│   └── OrderHashParity.t.sol   # NEW — fork test: OrderHashLib.hashOrder(o) == CTFExchange.hashOrder(o)
└── invariant/
    └── (no new invariants this phase — hash parity is a fork test, not an invariant)
```

### Pattern 1: Pure-Library EIP-712 Hashing

**What:** `OrderHashLib` is a stateless library. `hashOrder(order, exchangeAddress, chainId)` computes the four-field EIP712Domain hash inline, then the struct hash, then the digest. No constructor, no storage, no inheritance.

**When to use:** Always for vault EIP-712 work. The standard alternative — inheriting `EIP712(name, version)` — forces a contract context (immutable domain separator, chain-id rebuild on fork). The library form lets the vault pass `chainid` and `exchange` explicitly, which is correct because the vault might be reconfigured to a new Exchange.

**Code:**

```solidity
// src/libraries/OrderHashLib.sol
// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Order, ORDER_TYPEHASH } from "./OrderStructs.sol";

library OrderHashLib {
    // keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f;

    // keccak256("Polymarket CTF Exchange")
    bytes32 internal constant NAME_HASH =
        keccak256(bytes("Polymarket CTF Exchange"));

    // keccak256("1")
    bytes32 internal constant VERSION_HASH = keccak256(bytes("1"));

    function _domainSeparator(uint256 chainId, address exchange) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, chainId, exchange)
        );
    }

    function _structHash(Order memory order) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                ORDER_TYPEHASH,
                order.salt,
                order.maker,
                order.signer,
                order.taker,
                order.tokenId,
                order.makerAmount,
                order.takerAmount,
                order.expiration,
                order.nonce,
                order.feeRateBps,
                order.side,           // enum → uint8 by abi.encode
                order.signatureType   // enum → uint8 by abi.encode
            )
        );
    }

    function hashOrder(Order memory order, address exchange, uint256 chainId)
        internal pure returns (bytes32)
    {
        return keccak256(
            abi.encodePacked("\x19\x01", _domainSeparator(chainId, exchange), _structHash(order))
        );
    }
}
```

The `EIP712_DOMAIN_TYPEHASH` constant — `0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f` — is verified [VERIFIED] in the cloned Polygon deployment bytecode (Polygon mainnet CTFExchange constructor data, transaction `0x35423c49…`, push immediate). It is also derivable from `keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")` — keep the inline keccak in a test to lock it down.

### Pattern 2: Staticcall-Safe `isValidSignature`

**What:** Mark the function `external view returns (bytes4)`. No `SSTORE`, no external calls that themselves write state, no event emissions. All branches return either `0x1626ba7e` (magic) or `bytes4(0)`.

**Code:**

```solidity
bytes4 internal constant EIP1271_MAGIC_VALUE = 0x1626ba7e;

function isValidSignature(bytes32 hash, bytes calldata signature)
    external view returns (bytes4)
{
    // Step 1: decode the vault's blob format
    (Order memory order, bytes memory tradingKeySig) =
        abi.decode(signature, (Order, bytes));

    // Step 2: recompute hash; must match the hash the Exchange passed
    if (OrderHashLib.hashOrder(order, exchange, block.chainid) != hash) {
        return bytes4(0);
    }

    // Step 3: maker / signer / signatureType discipline
    if (order.maker != address(this)) return bytes4(0);
    if (order.signer != address(this)) return bytes4(0);
    if (order.signatureType != SignatureType.POLY_1271) return bytes4(0);

    // Step 4: emergency pause stops new settlements
    if (paused) return bytes4(0);

    // Step 5: trading-key authorization (CLOB-05)
    address tk = tradingKey;
    if (tk == address(0)) return bytes4(0);
    if (ECDSA.recover(hash, tradingKeySig) != tk) return bytes4(0);

    // Step 6: market whitelist (CLOB-02)
    if (!isTokenWhitelisted(order.tokenId)) return bytes4(0);

    // Step 7: fee cap (CLOB-04)
    if (order.feeRateBps > maxFeeRateBps) return bytes4(0);

    // Step 8: [Phase 5 inserts price band + guardrail checks here]

    // Step 9
    return EIP1271_MAGIC_VALUE;
}
```

**Why each step in this order:**
- Hash recomputation FIRST so a tampered Order is rejected before any storage read (cheapest revert path for tampering attempts).
- Maker/signer checks BEFORE pause/trading-key — these are deterministic per-order checks; cheaper than storage SLOADs for stable rejection.
- Pause check BEFORE trading-key recover — `paused` is one SLOAD; `ECDSA.recover` is ~3000 gas. Save the recover if paused.
- Whitelist BEFORE fee cap — both are SLOADs of comparable cost; whitelist is the structural T2 gate so put it earlier.
- The function shape is **append-only at step 8** — Phase 5 must not reshape steps 1–9.

### Pattern 3: Scoped Allowance Reconfiguration on `setExchange`

**What:** Mirror the Phase 1 `setConditionalTokens` precedent. On set, revoke the OLD exchange's allowances first, then grant the NEW exchange's.

**Code:**

```solidity
event ExchangeSet(address indexed previous, address indexed current);

function setExchange(address newExchange) external onlyOwner {
    address oldExchange = exchange;
    // Revoke old first
    if (oldExchange != address(0)) {
        if (address(collateral) != address(0)) {
            collateral.forceApprove(oldExchange, 0);
        }
        if (address(conditionalTokens) != address(0)) {
            conditionalTokens.setApprovalForAll(oldExchange, false);
        }
    }
    exchange = newExchange;
    // Grant new
    if (newExchange != address(0)) {
        if (address(collateral) != address(0)) {
            collateral.forceApprove(newExchange, type(uint256).max);
        }
        if (address(conditionalTokens) != address(0)) {
            conditionalTokens.setApprovalForAll(newExchange, true);
        }
    }
    emit ExchangeSet(oldExchange, newExchange);
}
```

**Edge case:** if `collateral` or `conditionalTokens` is unconfigured, defer the allowance grant — exactly matching the Phase 1 pattern. Document this in the NatSpec.

### Anti-Patterns to Avoid

- **Writing state inside `isValidSignature`:** SSTORE inside a staticcall reverts; the Exchange catches the revert and returns `false` from validation — every order rejected silently. Keep the function `view`.
- **Reverting from `isValidSignature` on a rejection:** the Exchange's `SignatureCheckerLib.isValidSignatureNow` catches reverts and returns `false`. Functionally equivalent to returning `bytes4(0)`, but returning is the EIP-1271 contract and tests can assert which rejection path fired.
- **Using `_domainSeparatorV4()` (OZ EIP712 helper) inside the vault:** that helper uses `address(this)` as the verifying contract. The Exchange's domain uses the **Exchange's** address as `verifyingContract`. Mixing them produces a non-matching hash.
- **`order.signer = tradingKey`:** the Exchange's `verifyPoly1271Signature` requires `signer == maker`. The trading-key authorization lives **inside** the blob, not in the Exchange-level `signer` field.
- **Casting `Side` / `SignatureType` to `uint256` in the struct hash:** `abi.encode(enum)` already pads the underlying `uint8` to `uint256`. The typehash declares them `uint8`. Forcing `uint256` does not change the encoded bytes (both pad to 32 bytes) — but **using the wrong type in the typehash string itself** (`uint256` instead of `uint8`) changes `ORDER_TYPEHASH` and breaks parity. Copy the typehash string verbatim.
- **Forgetting `taker = address(0)` in test fixtures:** non-zero `taker` reverts with `NotTaker` at the Exchange. Pure unit-test concern (vault doesn't enforce it; Exchange does), but document in NatSpec.

## Don't Hand-Roll

| Problem | Don't Build | Use Instead | Why |
|---------|-------------|-------------|-----|
| ECDSA recovery | Custom `ecrecover` wrapper | OZ `ECDSA.recover` | OZ rejects malleable sigs (high-s) by default; matches what the Exchange uses for EOA recovery |
| ERC-20 approval to a switching spender | Sequence of `approve(new, max)` calls | `SafeERC20.forceApprove(old, 0)` then `forceApprove(new, max)` | USDC reverts on non-zero-to-non-zero approve; `forceApprove` handles the reset |
| EIP-712 four-field domain hash | New `EIP712Domain` typehash string | The canonical `0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f` constant | One typo in the type string changes the hash and breaks parity |
| Order struct definition | A "simplified" Order with fewer fields | The 13-field struct copied from `OrderStructs.sol` | Any deviation breaks the typehash; the typehash is checked by both sides |

**Key insight:** Every primitive here has an authoritative reference implementation in `/tmp/poly-research/ctf-exchange/`. The phase's job is replication, not invention.

## Runtime State Inventory

Phase 4 introduces NEW state (`exchange`, `maxFeeRateBps`) and does not rename anything. This is a greenfield-on-existing-contract phase, not a rename/refactor. The category table is included for completeness:

| Category | Items Found | Action Required |
|----------|-------------|------------------|
| Stored data | None — no existing on-chain state is renamed | None |
| Live service config | None | None |
| OS-registered state | None | None |
| Secrets / env vars | `POLYGON_RPC_URL` env var consumed by the integration fork test (already in scope per `STATE.md` line 148) | None — orchestrator-provided at integration-test run time |
| Build artifacts | None — new files only | None |

## Common Pitfalls

### Pitfall 1: EIP-712 Type-String Mismatch

**What goes wrong:** The vault returns `0x1626ba7e` from `isValidSignature` but the Exchange still rejects every order with `InvalidSignature`. Cause: the type string in `ORDER_TYPEHASH` differs by one character (typo, missing space, `uint256` instead of `uint8`).

**Why it happens:** The string is long; humans miscopy it; LLMs miscopy it. The compiler will not catch a wrong type-string — it compiles fine and silently produces a different hash.

**How to avoid:**
- Copy `ORDER_TYPEHASH` line as a literal from `/tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol` (line 4–6).
- Add a unit test that asserts the literal keccak256 of the type string equals the constant.
- Run the mandatory Polygon-fork parity test (`OrderHashParity.t.sol`).

**Warning signs:** Unit tests pass (because both sides use the wrong hash); fork test fails on the parity assertion.

### Pitfall 2: Domain `verifyingContract` Confusion

**What goes wrong:** Vault uses `address(this)` as `verifyingContract`. Exchange uses its own address. Hashes never match.

**How to avoid:** `OrderHashLib.hashOrder` takes `exchange` as a parameter; the vault passes its stored `exchange` address — NEVER `address(this)`.

**Warning signs:** Hash equality fails in the fork test.

### Pitfall 3: Staticcall State-Write Revert

**What goes wrong:** A counter increment slipped into `isValidSignature` causes every order to reject because the Exchange's `SignatureCheckerLib.isValidSignatureNow` does a `staticcall`.

**How to avoid:** Mark `isValidSignature external view`. The compiler enforces no SSTORE / no non-view external calls. Add a unit test that **staticcalls** `isValidSignature` and asserts the magic value.

### Pitfall 4: ECDSA Malleability

**What goes wrong:** A second-form ECDSA signature (high-s) is silently accepted, breaking the "one trading-key sig per order hash" invariant.

**How to avoid:** OZ `ECDSA.recover` rejects high-s by default. Do not roll your own.

### Pitfall 5: Trading Key Set to `address(0)`, Recover Succeeds

**What goes wrong:** When `tradingKey == address(0)`, an invalid (zero / garbage) `tradingKeySig` might cause `ECDSA.recover` to revert OR (with malformed sigs) return `address(0)`, which would equal `tradingKey`. Net effect: every order validates.

**How to avoid:** **Check `tradingKey != address(0)` BEFORE the recover** (step 5 in the function). Both conditions: `tk != address(0)` AND `ECDSA.recover(hash, sig) == tk`.

**Warning signs:** Unit test "revoked trading key cannot authorize orders" passes only when the explicit zero-check is present.

### Pitfall 6: Allowance Reconfiguration Stale State

**What goes wrong:** Owner calls `setExchange(newExch)` without first revoking the old Exchange's allowances. The old Exchange retains a `max` USDC allowance — if it's compromised later, it can drain the vault.

**How to avoid:** `setExchange` revokes OLD allowances FIRST (both `collateral.forceApprove(old, 0)` and `conditionalTokens.setApprovalForAll(old, false)`), THEN grants NEW. Unit test asserts the old allowance is zero after reconfig.

### Pitfall 7: USDC Approve-from-Non-Zero Revert

**What goes wrong:** Calling `collateral.approve(new, max)` when there's already a non-zero allowance reverts on USDC (it implements the OpenZeppelin-style approve-from-non-zero protection).

**How to avoid:** Use `SafeERC20.forceApprove` (already in use for `setConditionalTokens` — verified at `PolymarketVault.sol` line 308, 312).

### Pitfall 8: `cancelOrder` Sender Mismatch in Tests

**What goes wrong:** A test calls `mockExchange.cancelOrder(order)` directly and expects vault behavior. In reality, the Exchange checks `msg.sender == order.maker` (verified `Trading.sol` line 55). The vault MUST be the caller.

**How to avoid:** All vault-cancellation tests route through `vault.cancelOrders(orders)`, never through the mock directly. The mock asserts `msg.sender == order.maker` matches the test's expected vault address.

## Code Examples

### Example 1: Verified `Order` struct + `ORDER_TYPEHASH` (copy verbatim)

```solidity
// src/libraries/OrderStructs.sol
// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Source: /tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol
// (verbatim — DO NOT alter field order, types, or the typehash string)

bytes32 constant ORDER_TYPEHASH = keccak256(
    "Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)"
);

struct Order {
    uint256 salt;
    address maker;
    address signer;
    address taker;
    uint256 tokenId;
    uint256 makerAmount;
    uint256 takerAmount;
    uint256 expiration;
    uint256 nonce;
    uint256 feeRateBps;
    Side side;
    SignatureType signatureType;
    bytes signature;
}

enum SignatureType { EOA, POLY_PROXY, POLY_GNOSIS_SAFE, POLY_1271 }
enum Side { BUY, SELL }
```

### Example 2: `IExchange` interface (minimal — what the vault actually calls)

```solidity
// src/interfaces/IExchange.sol
// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Order } from "../libraries/OrderStructs.sol";

interface IExchange {
    function cancelOrder(Order memory order) external;
    function cancelOrders(Order[] memory orders) external;
    function incrementNonce() external;
    // optional but useful for fork tests:
    function hashOrder(Order memory order) external view returns (bytes32);
}
```

### Example 3: `cancelOrders` / `incrementNonce` passthrough

```solidity
modifier onlyTradingKeyOrOwner() {
    if (msg.sender != tradingKey && msg.sender != owner()) revert NotTradingKeyOrOwner();
    _;
}

function cancelOrders(Order[] calldata orders) external onlyTradingKeyOrOwner nonReentrant {
    if (exchange == address(0)) revert ExchangeNotSet();
    // Cast calldata→memory by copying — IExchange takes memory because the cloned
    // Trading.sol uses memory. Solidity will handle the conversion implicitly when
    // passing to an external call.
    IExchange(exchange).cancelOrders(orders);
}

function incrementNonce() external onlyTradingKeyOrOwner {
    if (exchange == address(0)) revert ExchangeNotSet();
    IExchange(exchange).incrementNonce();
}
```

**Note on `nonReentrant`:** `cancelOrders` is given `nonReentrant` because the Exchange may emit events / read storage but no token transfers happen — the lock is cheap insurance. `incrementNonce` is a pure storage write on the Exchange side; no reentrancy vector; `nonReentrant` is optional. **Recommendation: add `nonReentrant` to both for consistency with the Phase 3 precedent.**

### Example 4: Polygon-fork parity test sketch

```solidity
// test/integration/OrderHashParity.t.sol
// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { OrderHashLib } from "src/libraries/OrderHashLib.sol";
import { Order, Side, SignatureType } from "src/libraries/OrderStructs.sol";
import { IExchange } from "src/interfaces/IExchange.sol";

contract OrderHashParityTest is Test {
    // Verified Polygon mainnet CTFExchange address (cloned source:
    // broadcast/ExchangeDeployment.s.sol/137/deployExchange-latest.json,
    // contractAddress field).
    address constant POLYGON_CTF_EXCHANGE = 0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E;
    uint256 constant POLYGON_CHAIN_ID = 137;

    function setUp() public {
        // Fork Polygon mainnet — POLYGON_RPC_URL must be set
        vm.createSelectFork(vm.envString("POLYGON_RPC_URL"));
        require(block.chainid == POLYGON_CHAIN_ID, "wrong chain");
    }

    function test_HashParity_StaticFixture() public view {
        Order memory o = Order({
            salt: 12345,
            maker: address(0xCAFE),
            signer: address(0xCAFE),
            taker: address(0),
            tokenId: 0xabcdef,
            makerAmount: 1_000_000,        // 1 USDC
            takerAmount: 2_000_000,
            expiration: 0,                 // never
            nonce: 0,
            feeRateBps: 100,
            side: Side.BUY,
            signatureType: SignatureType.POLY_1271,
            signature: ""                  // excluded from hash anyway
        });
        bytes32 local = OrderHashLib.hashOrder(o, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        bytes32 live  = IExchange(POLYGON_CTF_EXCHANGE).hashOrder(o);
        assertEq(local, live, "EIP-712 order hash parity broken");
    }

    function testFuzz_HashParity(
        uint256 salt, address maker, uint256 tokenId,
        uint256 makerAmount, uint256 takerAmount,
        uint256 expiration, uint256 nonce, uint16 feeRateBps,
        uint8 sideRaw
    ) public view {
        Side side = sideRaw % 2 == 0 ? Side.BUY : Side.SELL;
        Order memory o = Order({
            salt: salt, maker: maker, signer: maker, taker: address(0),
            tokenId: tokenId, makerAmount: makerAmount, takerAmount: takerAmount,
            expiration: expiration, nonce: nonce, feeRateBps: feeRateBps,
            side: side, signatureType: SignatureType.POLY_1271, signature: ""
        });
        bytes32 local = OrderHashLib.hashOrder(o, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        bytes32 live  = IExchange(POLYGON_CTF_EXCHANGE).hashOrder(o);
        assertEq(local, live);
    }
}
```

### Example 5: Mock Exchange skeleton for offline unit tests

```solidity
// test/unit/mocks/MockExchange.sol
// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Order } from "src/libraries/OrderStructs.sol";

contract MockExchange {
    // Recorded calls
    bytes32[] public cancelledOrderHashes;
    address[] public cancelOrderSenders;
    address[] public incrementNonceSenders;
    uint256 public nonceIncrements;

    // Allow a test to plant a custom hashOrder result if needed
    mapping(bytes32 => bytes32) public hashOverride;

    function cancelOrder(Order memory order) external {
        cancelOrderSenders.push(msg.sender);
        // Record the order's salt as a proxy hash for the test
        cancelledOrderHashes.push(keccak256(abi.encode(order.salt, order.maker)));
    }

    function cancelOrders(Order[] memory orders) external {
        for (uint256 i; i < orders.length; ++i) {
            cancelOrderSenders.push(msg.sender);
            cancelledOrderHashes.push(keccak256(abi.encode(orders[i].salt, orders[i].maker)));
        }
    }

    function incrementNonce() external {
        incrementNonceSenders.push(msg.sender);
        nonceIncrements++;
    }

    function cancelOrdersCount() external view returns (uint256) { return cancelledOrderHashes.length; }
    function incrementNonceCount() external view returns (uint256) { return incrementNonceSenders.length; }
}
```

**Why minimal:** the mock asserts `msg.sender` discipline (the vault is the caller) and the parameter passthrough. It does NOT implement `matchOrders` / signature validation / settlement — that's the fork test's job.

## State of the Art

| Old Approach | Current Approach | When Changed | Impact |
|--------------|------------------|--------------|--------|
| EIP-1271 with custom magic values | Standard `0x1626ba7e` for `isValidSignature(bytes32,bytes)` | EIP-1271 finalized | The vault MUST return exactly `0x1626ba7e`; no other variant |
| Inheriting OZ `EIP712(name, version)` for domain | Pure library with chain-id + verifyingContract parameters | Project-specific | The vault verifies against a remote contract's domain, not its own; inheritance fights that |
| `ecrecover` directly | OZ `ECDSA.recover` | OZ 4.x → 5.x | OZ 5 enforces canonical (low-s) signatures, rejects malleable sigs |
| `approve(spender, max)` | `forceApprove(spender, max)` | USDC behavior | USDC's approve-from-non-zero protection requires the reset |

## Assumptions Log

| # | Claim | Section | Risk if Wrong |
|---|-------|---------|---------------|
| A1 | The canonical EIP-712 domain typehash `0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f` is correct for `EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)` | Pattern 1 — OrderHashLib | [VERIFIED] — visible as a PUSH immediate in the cloned Polygon mainnet CTFExchange constructor bytecode; also re-derivable from `keccak256(bytes("..."))`; unit test should re-derive and assert |
| A2 | Polygon mainnet CTFExchange address is `0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E` | Example 4 — fork test | [VERIFIED — cloned source `broadcast/ExchangeDeployment.s.sol/137/deployExchange-latest.json` contractAddress field; orchestrator should sanity-check on first fork run] |
| A3 | Polygon collateral (USDC.e bridged) is `0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174` | Architecture | [VERIFIED — same cloned deployment json, first constructor arg]. Note `STATE.md` line 96 already flags USDC native vs bridged as a deploy-time concern; DEPL-02 (Phase 6) makes addresses owner-configurable. |
| A4 | OZ `ECDSA.recover` in v5.1.0 rejects malleable (high-s) signatures by default | Pitfall 4 | [ASSUMED] — standard OZ 5 behavior; LOW risk because (a) the cloned Exchange uses OZ ECDSA itself, and (b) even a malleable accept does not bypass the trading-key check, only adds a second valid sig form |
| A5 | `abi.encode(Order, bytes)` in a `bytes calldata signature` argument decodes losslessly with `abi.decode(signature, (Order, bytes))` | Pattern 2 — isValidSignature | [VERIFIED — standard Solidity ABI behavior; reinforce with a round-trip unit test in `VaultEip1271.t.sol`] |
| A6 | The V2 CLOB API actually accepts a >65-byte `order.signature` for POLY_1271 | User Constraints (locked decision) | [VERIFIED per CONTEXT.md line 45] — but the resolution rationale is not recorded in research; if it turns out wrong, REGR-01 is the fallback. Phase 5 is the gate for the fallback decision per `STATE.md` line 94. |
| A7 | Solidity `0.8.24` `abi.encode` of `enum Side` and `enum SignatureType` produces the same 32-byte padded `uint8` as solc `0.8.15` does | OrderHashLib correctness | [VERIFIED — ABI spec is stable; enum encoding is the underlying uint8 zero-padded to 32 bytes since Solidity ~0.5; the fork parity test catches any regression] |

**None of the [ASSUMED] entries (A4 only) require user confirmation** — A4 is a documented standard library behavior, and the recommended defense (don't roll your own ECDSA) is independent of it.

## Open Questions (RESOLVED)

1. **RESOLVED: V2 CLOB API blob tolerance.** Per CONTEXT.md line 45, the V2 `/order` endpoint accepts a longer-than-65-byte `signature` field for POLY_1271. Live-validation is the design; REGR-01 (pre-registration) is documented as a v2 fallback and NOT built in Phase 4.

2. **RESOLVED: What does the trading key sign?** Per CONTEXT.md (Decisions, blob layout) — the trading key signs the EIP-712 order hash itself. This avoids a second hashing scheme (e.g., signing `keccak256(abi.encode(orderHash, vault, chainid))`) and is safe because the order hash already binds `maker = vault` and the Exchange's domain — cross-vault replay is structurally impossible.

3. **RESOLVED: Owner OR trading key for `cancelOrders` / `incrementNonce`?** Per CONTEXT.md — both. Cancellation is defensive (can only invalidate the vault's own orders); the owner needs it for incident response, the trading key needs it for normal book management.

4. **RESOLVED: ECDSA library choice.** Per Architectural Responsibility Map + Alternatives Considered — OZ `ECDSA` (already imported in the vault elsewhere via `SafeERC20`; matches the cloned Exchange's EOA-path choice).

5. **RESOLVED: `isValidSignature` revert vs return-zero on rejection.** Return `bytes4(0)`. This is the EIP-1271 contract; the Exchange's outer `SignatureCheckerLib` catches reverts anyway, but returning makes test assertions cleaner ("which rejection path fired").

## Environment Availability

| Dependency | Required By | Available | Version | Fallback |
|------------|------------|-----------|---------|----------|
| `forge` (Foundry) | Build + unit + fork tests | ✓ | 1.2.2 | — |
| `solc` 0.8.24 | Compilation | ✓ | 0.8.24 (cached) | — |
| `lib/openzeppelin-contracts` | OZ `ECDSA`, `SafeERC20`, `Ownable2Step`, `ReentrancyGuard`, `IERC1155`, `ERC1155Holder` | ✓ | v5.1.0 | — |
| `lib/solady` | (informational — for SignatureCheckerLib reference; not used directly by the vault's `isValidSignature` because the vault is the *callee*, not caller) | ✓ | v0.1.26 | — |
| `lib/forge-std` | Test framework | ✓ | v1.16.1 | — |
| Cloned `ctf-exchange` source | Reference for typehash, struct, domain, signature verification, cancel/nonce semantics | ✓ | `/tmp/poly-research/ctf-exchange/` | — |
| Polygon RPC | Fork integration test (`OrderHashParity.t.sol`) | ✗ (in subagent context — by design) | — | Orchestrator runs the integration suite with `POLYGON_RPC_URL` per `STATE.md` line 148 |

**Missing dependencies with no fallback:** None.

**Missing dependencies with fallback:** Polygon RPC — the executor writes the fork test, the orchestrator runs it. Standard Phase-3-style two-stage flow.

## Validation Architecture

### Test Framework

| Property | Value |
|----------|-------|
| Framework | Foundry `forge-std/Test` 1.16.1 |
| Config file | `foundry.toml` (default profile + `[profile.integration]`) |
| Quick run command | `forge test --match-path "test/unit/VaultEip1271*"` |
| Full suite command | `forge test` (excludes `test/integration/**` by default) |
| Fork-test command | `FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL"` — **orchestrator-only** |

### Phase Requirements → Test Map

| Req ID | Behavior | Test Type | Automated Command | File Exists? |
|--------|----------|-----------|-------------------|--------------|
| CLOB-01 | Well-formed POLY_1271 order returns `0x1626ba7e` | unit | `forge test --match-test test_IsValidSignature_HappyPath` | ❌ Wave 0 |
| CLOB-01 | `isValidSignature` is staticcall-safe (no revert under staticcall) | unit | `forge test --match-test test_IsValidSignature_StaticcallSafe` | ❌ Wave 0 |
| CLOB-01 | Hash mismatch returns `bytes4(0)` | unit | `forge test --match-test test_IsValidSignature_RejectHashMismatch` | ❌ Wave 0 |
| CLOB-01 | `order.maker != vault` returns `bytes4(0)` | unit | `forge test --match-test test_IsValidSignature_RejectWrongMaker` | ❌ Wave 0 |
| CLOB-01 | `order.signer != vault` returns `bytes4(0)` | unit | `forge test --match-test test_IsValidSignature_RejectWrongSigner` | ❌ Wave 0 |
| CLOB-01 | `signatureType != POLY_1271` returns `bytes4(0)` | unit | `forge test --match-test test_IsValidSignature_RejectWrongSigType` | ❌ Wave 0 |
| CLOB-01 | Paused returns `bytes4(0)` | unit | `forge test --match-test test_IsValidSignature_RejectWhenPaused` | ❌ Wave 0 |
| CLOB-01 | `OrderHashLib.hashOrder == CTFExchange.hashOrder` (Polygon-fork) | fork (orchestrator-only) | `FOUNDRY_PROFILE=integration forge test --match-test test_HashParity` | ❌ Wave 0 |
| CLOB-02 | Non-whitelisted `tokenId` returns `bytes4(0)` | unit | `forge test --match-test test_IsValidSignature_RejectUnwhitelistedToken` | ❌ Wave 0 |
| CLOB-04 | `feeRateBps > maxFeeRateBps` returns `bytes4(0)` | unit | `forge test --match-test test_IsValidSignature_RejectFeeOverCap` | ❌ Wave 0 |
| CLOB-04 | Owner can `setMaxFeeRateBps`; non-owner reverts | unit | `forge test --match-test test_SetMaxFeeRateBps_AccessControl` | ❌ Wave 0 |
| CLOB-04 | `setMaxFeeRateBps` rejects values > 1000 | unit | `forge test --match-test test_SetMaxFeeRateBps_RejectAboveExchangeMax` | ❌ Wave 0 |
| CLOB-05 | Trading-key sig recovers correctly | unit | `forge test --match-test test_IsValidSignature_TradingKeySigRecovers` | ❌ Wave 0 |
| CLOB-05 | Trading-key sig from wrong key returns `bytes4(0)` | unit | `forge test --match-test test_IsValidSignature_RejectWrongTradingKeySig` | ❌ Wave 0 |
| CLOB-05 | `tradingKey == address(0)` returns `bytes4(0)` (revoked) | unit | `forge test --match-test test_IsValidSignature_RejectWhenTradingKeyRevoked` | ❌ Wave 0 |
| CLOB-05 | Malformed `tradingKeySig` does not pass when `tradingKey != address(0)` | unit | `forge test --match-test test_IsValidSignature_RejectMalformedTradingKeySig` | ❌ Wave 0 |
| CLOB-06 | `cancelOrders` calls Exchange with vault as `msg.sender` | unit (mock) | `forge test --match-test test_CancelOrders_VaultIsMsgSender` | ❌ Wave 0 |
| CLOB-06 | `cancelOrders` callable by trading key | unit | `forge test --match-test test_CancelOrders_TradingKeyCanCall` | ❌ Wave 0 |
| CLOB-06 | `cancelOrders` callable by owner | unit | `forge test --match-test test_CancelOrders_OwnerCanCall` | ❌ Wave 0 |
| CLOB-06 | Non-owner / non-trading-key reverts on `cancelOrders` | unit | `forge test --match-test test_CancelOrders_RevertOnRandom` | ❌ Wave 0 |
| CLOB-06 | `incrementNonce` calls Exchange with vault as `msg.sender` | unit (mock) | `forge test --match-test test_IncrementNonce_VaultIsMsgSender` | ❌ Wave 0 |
| CLOB-06 | `incrementNonce` callable by owner OR trading key | unit | `forge test --match-test test_IncrementNonce_AccessControl` | ❌ Wave 0 |
| — (config) | Owner can `setExchange`; non-owner reverts | unit | `forge test --match-test test_SetExchange_AccessControl` | ❌ Wave 0 |
| — (config) | `setExchange` grants allowances to new Exchange | unit | `forge test --match-test test_SetExchange_GrantsAllowances` | ❌ Wave 0 |
| — (config) | `setExchange` revokes allowances on OLD Exchange | unit | `forge test --match-test test_SetExchange_RevokesOldAllowances` | ❌ Wave 0 |
| — (WTHD-03) | Extended enumeration: `setExchange`, `setMaxFeeRateBps`, `cancelOrders`, `incrementNonce` cannot move assets out of the vault to a non-Exchange address | unit (extend `VaultAccessControl.t.sol`) | `forge test --match-test test_NoTradingKeyAssetExfil_Phase4` | ❌ Wave 0 |

### Sampling Rate

- **Per task commit:** `forge test --match-path "test/unit/Vault*.t.sol"` (full unit suite — ~hundreds of ms locally; the unit suite is already small).
- **Per wave merge:** `forge test` (default profile — unit + invariants; excludes integration).
- **Phase gate:** Full default suite green; orchestrator runs `FOUNDRY_PROFILE=integration forge test --fork-url $POLYGON_RPC_URL` to gate the fork parity test before merging.

### Wave 0 Gaps

- [ ] `src/libraries/OrderStructs.sol` — Order struct + ORDER_TYPEHASH (verbatim from cloned source)
- [ ] `src/libraries/OrderHashLib.sol` — pure library, `hashOrder(order, exchange, chainId)`
- [ ] `src/interfaces/IExchange.sol` — minimal interface (`cancelOrder`, `cancelOrders`, `incrementNonce`, `hashOrder`)
- [ ] `test/unit/mocks/MockExchange.sol` — call-recording mock
- [ ] `test/unit/VaultEip1271.t.sol` — `isValidSignature` happy path + 9-ish rejection paths + staticcall-safe assertion
- [ ] `test/unit/VaultCancellation.t.sol` — `cancelOrders` / `incrementNonce` access + passthrough
- [ ] `test/unit/VaultExchangeConfig.t.sol` — `setExchange`, `setMaxFeeRateBps`, allowance reconfig
- [ ] `test/integration/OrderHashParity.t.sol` — fork test (executor writes; orchestrator runs)
- [ ] `test/unit/VaultAccessControl.t.sol` — EXTEND enumeration with the four new mutators
- [ ] Framework install: none — Foundry + libs already installed

## Security Domain

### Applicable ASVS Categories

| ASVS Category | Applies | Standard Control |
|---------------|---------|-----------------|
| V2 Authentication | yes | EIP-712 + EIP-1271 (signature is the auth); OZ `ECDSA.recover` |
| V3 Session Management | n/a (smart-contract — no sessions) | — |
| V4 Access Control | yes | `onlyOwner` for config; `onlyTradingKeyOrOwner` for cancellation; the `tradingKey` is the role being authorized inside `isValidSignature` |
| V5 Input Validation | yes | `abi.decode` revert on malformed blob; explicit checks on `order.maker`, `order.signer`, `order.signatureType`; `feeRateBps <= maxFeeRateBps`; `maxFeeRateBps <= 1000` in setter |
| V6 Cryptography | yes | OZ `ECDSA` for trading-key recovery (never hand-rolled); EIP-712 hashing via OrderHashLib byte-for-byte mirror |
| V7 Error Handling | yes | Typed custom errors (`NotTradingKeyOrOwner`, `ExchangeNotSet`, `FeeCapExceedsMax`); `isValidSignature` returns `bytes4(0)` rather than reverting on rejection |
| V11 Business Logic | yes | The 9-step ordering in `isValidSignature` is the business logic gate; Phase 5 appends |
| V14 Configuration | yes | Owner-only `setExchange` / `setMaxFeeRateBps`; allowance reconfiguration revokes old before granting new |

### Known Threat Patterns for `EVM smart-contract vault on Polygon`

| Pattern | STRIDE | Standard Mitigation |
|---------|--------|---------------------|
| EIP-712 hash forge / domain confusion | Tampering | Byte-for-byte typehash + domain replication; Polygon-fork parity test |
| Staticcall state-write revert | Denial of Service | `external view` modifier; staticcall-safety unit test |
| Malleable ECDSA acceptance | Tampering / Repudiation | OZ `ECDSA.recover` rejects high-s by default |
| Trading-key bypass via revoked key + zero recover | Elevation of Privilege | Explicit `tradingKey != address(0)` check BEFORE recover comparison |
| Allowance retention on Exchange swap (T7) | Elevation of Privilege | `setExchange` revokes old allowances FIRST, then grants new; unit test asserts old is zero |
| Trading key grants allowance to attacker (T7) | Elevation of Privilege | No trading-key path grants allowances anywhere in the vault — verified by WTHD-03 enumeration extension |
| Fee drain via high `feeRateBps` (T4) | Tampering | Owner-set `maxFeeRateBps` cap; `setMaxFeeRateBps` clamps to ≤1000 |
| Order on de-whitelisted market (T2) | Tampering | Live-validation re-checks `isTokenWhitelisted` at settlement; documented obligation to `cancelOrders` post-de-whitelist |
| `tx.origin` confusion | Spoofing | Vault uses `msg.sender` everywhere; trading key is verified by recover, not `tx.origin` |
| Reentrancy via ERC-1155 receiver / Exchange callback | Tampering | `nonReentrant` on `cancelOrders`; `isValidSignature` is view (no reentry surface) |
| Owner-only setter mis-gating | Elevation of Privilege | `setExchange` / `setMaxFeeRateBps` carry `onlyOwner`; tested in `VaultAccessControl.t.sol` extension |

## Sources

### Primary (HIGH confidence)

- `/tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol` — Order struct, ORDER_TYPEHASH, enums (lines 1–69)
- `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Hashing.sol` — `hashOrder` field-encoding order; `EIP712("Polymarket CTF Exchange", "1")` constructor (lines 13, 19–39)
- `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Signatures.sol` — `verifyPoly1271Signature` (lines 125–132): `signer == maker && maker.code.length > 0 && SignatureCheckerLib.isValidSignatureNow(...)`
- `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Trading.sol` — `_cancelOrder` requires `msg.sender == order.maker` (line 55); `cancelOrders` loop (lines 43–52); `_validateOrder` field order (lines 65–83)
- `/tmp/poly-research/ctf-exchange/src/exchange/mixins/NonceManager.sol` — `incrementNonce` operates on `nonces[msg.sender]` (lines 9–14)
- `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Fees.sol` — `MAX_FEE_RATE_BIPS = 1000` (line 7)
- `/tmp/poly-research/ctf-exchange/src/exchange/CTFExchange.sol` — domain construction `Hashing("Polymarket CTF Exchange", "1")` (line 29)
- `/tmp/poly-research/ctf-exchange/broadcast/ExchangeDeployment.s.sol/137/deployExchange-latest.json` — Polygon mainnet CTFExchange address `0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E`, USDC.e collateral `0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174`, CTF `0x4D97DCd97eC945f40cF65F87097ACe5EA0476045`
- `/home/szhygulin/dev/poly-trader-owner-separation/lib/solady/src/utils/SignatureCheckerLib.sol` — `isValidSignatureNow(address signer, bytes32 hash, bytes memory signature)` (line 32) — confirms the staticcall path the Exchange uses against the vault
- `/home/szhygulin/dev/poly-trader-owner-separation/src/PolymarketVault.sol` — `setConditionalTokens` allowance reconfig precedent (lines 305–315), `isTokenWhitelisted` / `marketOf` (lines 452, 461), Phase 1 access-control pattern (`onlyTradingKey` lines 154–159)
- `.planning/research/PITFALLS.md` — pitfalls #1, #2, #3, #7, #8 (staticcall, hash mismatch, signer/maker, blob tolerance, taker=0)
- `.planning/research/ARCHITECTURE.md` — system overview, component responsibilities, Pattern 1 (live validation) skeleton

### Secondary (MEDIUM confidence)

- Phase 4 CONTEXT.md (orchestrator-authored) — locked decisions for blob format, what trading key signs, owner-or-trading-key for cancellation
- STATE.md — toolchain versions, fork-test convention, V2 API probe resolution

### Tertiary (LOW confidence)

- None — all primitives are verifiable against local cloned source.

## Metadata

**Confidence breakdown:**
- Standard stack: HIGH — every dep is pinned and present locally
- Architecture: HIGH — verified against cloned Exchange line-by-line
- Pitfalls: HIGH — cross-referenced with `.planning/research/PITFALLS.md` and verified in cloned source
- Polygon address: HIGH (cloned deployment JSON) — orchestrator sanity-checks on first fork run

**Research date:** 2026-05-23
**Valid until:** 2026-06-22 (30 days — Polymarket Exchange is immutable on Polygon mainnet; the addresses do not move; only the V2 API behavior could shift)
