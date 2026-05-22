# Architecture Research

**Domain:** EVM smart-contract vault — Polygon / Polymarket CLOB trading with owner-trader separation
**Researched:** 2026-05-22
**Confidence:** HIGH (on-chain architecture verified against cloned source)

## Standard Architecture

### System Overview

```
┌──────────────────────────────────────────────────────────────────┐
│                     Off-Chain (trading key)                       │
│  ┌────────────────────┐        ┌──────────────────────────────┐  │
│  │  Trading Key EOA   │──sign──│  Order (EIP-712 struct)      │  │
│  │  (hot wallet)      │        │  signature blob = order bytes │  │
│  └────────────────────┘        │  + trading-key ECDSA sig     │  │
└───────────────────────────────────────┬──────────────────────────┘
                                        │ POST to V2 CLOB API
                                        ▼
┌──────────────────────────────────────────────────────────────────┐
│                    Polymarket Off-Chain CLOB                      │
│  Order book matching — no on-chain state until settlement         │
└───────────────────────────────────────┬──────────────────────────┘
                                        │ operator submits
                                        ▼
┌──────────────────────────────────────────────────────────────────┐
│                      Polygon Mainnet                              │
│                                                                   │
│  ┌─────────────────────┐   matchOrders()   ┌──────────────────┐  │
│  │  CTFExchange        │◄──onlyOperator────│  Polymarket      │  │
│  │  (Polymarket-owned) │                   │  Operator EOA    │  │
│  │                     │  staticcall       └──────────────────┘  │
│  │  isValidSignature() │──────────────►                          │
│  └──────────┬──────────┘               │                         │
│             │ ERC-20 / ERC-1155         │                         │
│             │ transfers                 ▼                         │
│             ▼                  ┌──────────────────────────────┐   │
│  ┌──────────────────────────┐  │       PolymarketVault        │   │
│  │  ConditionalTokens (CTF) │  │  ┌──────────────────────┐   │   │
│  │  ERC-1155 outcome tokens │  │  │  isValidSignature()  │   │   │
│  │  split / merge / redeem  │  │  │  - decode order blob │   │   │
│  └──────────────────────────┘  │  │  - recompute EIP-712 │   │   │
│                                │  │  - verify trading-key│   │   │
│  ┌──────────────────────────┐  │  │    ECDSA sig         │   │   │
│  │  USDC (ERC-20 collateral)│  │  │  - check whitelist   │   │   │
│  └──────────────────────────┘  │  │  - check price band  │   │   │
│                                │  │  - check fee cap     │   │   │
│                                │  │  - check circuit bkr │   │   │
│                                │  └──────────────────────┘   │   │
│                                │                              │   │
│                                │  custody: USDC + ERC-1155    │   │
│                                │  owner = withdrawal key       │   │
│                                │  tradingKey = restricted EOA  │   │
│                                └──────────────────────────────┘   │
│                                                                   │
│  ┌──────────────────────────┐                                     │
│  │  VaultFactory            │──deploy──► PolymarketVault          │
│  └──────────────────────────┘                                     │
└──────────────────────────────────────────────────────────────────┘
```

### Component Responsibilities

| Component | Responsibility | Implementation |
|-----------|----------------|----------------|
| `PolymarketVault` | Custody, access control, EIP-1271 order validation, guardrails, CTF actions, owner admin | Single contract; no proxy; inherits OZ `Ownable2Step`, `ReentrancyGuard`, `ERC1155Holder` |
| `OrderHashLib` | Replicate CTFExchange EIP-712 domain separator + `ORDER_TYPEHASH` + `hashOrder()` | Pure Solidity library; no storage; makes the hashing logic independently auditable |
| `VaultFactory` | Deploy one isolated `PolymarketVault` per owner via `CREATE2` | Minimal factory; `CREATE2` gives deterministic vault address pre-deployment |
| `ICTFExchange` | Interface to call `cancelOrder`, `incrementNonce` on the Exchange | Thin interface; vault never calls `matchOrders` itself — that is operator-only |
| `IConditionalTokens` | Interface to call `splitPosition`, `mergePositions`, `redeemPositions` on CTF | Thin interface |

## Recommended Project Structure

```
src/
├── PolymarketVault.sol       # Main vault contract
├── VaultFactory.sol          # CREATE2 factory
├── libraries/
│   └── OrderHashLib.sol      # EIP-712 domain + ORDER_TYPEHASH + hashOrder()
├── interfaces/
│   ├── ICTFExchange.sol      # cancelOrder, incrementNonce, getCollateral, getCtf
│   └── IConditionalTokens.sol # splitPosition, mergePositions, redeemPositions
test/
├── PolymarketVault.t.sol     # Unit tests (access control, validation, guardrails)
├── OrderHashLib.t.sol        # Hash replication tests against Exchange reference
├── VaultFactory.t.sol        # Factory deployment tests
├── integration/
│   └── ForkTrading.t.sol     # Fork-based integration against live Polygon contracts
script/
├── DeployVault.s.sol         # Owner deploys a vault via factory
└── DeployFactory.s.sol       # One-time factory deployment
```

### Structure Rationale

- **`libraries/OrderHashLib.sol`:** Isolated pure library; independently auditable; contains the only code that must exactly match the Exchange's EIP-712 encoding. Tests compare `OrderHashLib.hashOrder(order)` against `CTFExchange.hashOrder(order)` on a Polygon fork.
- **`interfaces/`:** Thin; only the functions the vault actually calls. Avoids importing Polymarket's full source tree as a dependency.
- **`test/integration/`:** Separate folder signals "needs `--fork-url`" and is excluded from the standard unit-test run to avoid requiring an RPC in CI.

## Architectural Patterns

### Pattern 1: EIP-1271 Live Order Validation

**What:** The trading key embeds the full `Order` struct (ABI-encoded) plus its own ECDSA signature over the EIP-712 order hash into the `order.signature` field. When the Exchange calls `vault.isValidSignature(hash, sigBlob)`, the vault decodes the blob, recomputes the hash from the decoded order, verifies it matches the passed hash, verifies the trading-key ECDSA signature, and then checks whitelist / price band / fee cap / circuit-breaker state — all in a single staticcall-safe view function.

**When to use:** Primary path. Zero on-chain txs per order placement; all validation happens at settlement time. Requires V2 CLOB API to accept the non-standard larger blob.

**Trade-offs:** The blob is larger than a standard 65-byte ECDSA signature (adds the ABI-encoded Order struct, ~400 bytes). Standard ECDSA tools will not parse it. The V2 API's blob-size tolerance is undocumented (MEDIUM confidence) — must be probed in Phase 4.

```solidity
// isValidSignature — staticcall-safe (view)
function isValidSignature(bytes32 hash, bytes calldata sigBlob)
    external view returns (bytes4)
{
    (Order memory order, bytes memory tradingKeySig) =
        abi.decode(sigBlob, (Order, bytes));
    // 1. recompute hash and verify it matches
    bytes32 computed = OrderHashLib.hashOrder(order);
    if (computed != hash) return bytes4(0);
    // 2. verify trading-key ECDSA sig over the hash
    if (ECDSA.recover(hash, tradingKeySig) != tradingKey) return bytes4(0);
    // 3. whitelist, price band, fee cap, circuit breaker (all reads)
    _validateGuardrails(order);
    return EIP1271_MAGIC_VALUE; // 0x1626ba7e
}
```

### Pattern 2: On-Chain Order Pre-Registration (Fallback)

**What:** Before submitting an order to the CLOB, the trading key calls `vault.registerOrderHash(bytes32 hash)`, which validates the order contents (passed as calldata), checks guardrails, and stores the hash in a mapping. `isValidSignature(hash, sig)` then only checks `registeredHashes[hash]` + the trading-key sig over the hash (65-byte standard blob).

**When to use:** Fallback if the V2 API rejects non-standard blobs. Requires one on-chain tx per order (or batch registration). Tracked as REGR-01, deferred to v1.x.

**Trade-offs:** One extra Polygon tx per order placement (~0.01–0.05 USDC in gas); adds latency; requires the trading key to have MATIC. Guardrail state at registration time may differ from settlement time — the registration tx must re-check, or rely on nonce bump after de-whitelisting.

### Pattern 3: Narrow Typed Entrypoints for the Trading Key

**What:** The vault exposes exactly these trading-key-callable functions — and nothing else:
- `placeOrder(Order order, bytes tradingKeySig)` — validates and emits; does not touch the Exchange directly (order goes to CLOB off-chain). In the live-validation path this is optional convenience; the actual validation happens in `isValidSignature`.
- `splitPosition(bytes32 conditionId, uint256 amount)` — calls CTF `splitPosition` for a whitelisted market.
- `mergePositions(bytes32 conditionId, uint256 amount)` — calls CTF `mergePositions`.
- `cancelOrder(Order order)` — calls Exchange `cancelOrder` with vault as maker.
- `incrementNonce()` — calls Exchange `incrementNonce` for bulk-cancel.
- `redeemPositions(bytes32 conditionId, uint256[] amounts)` — anyone can call; redeems resolved positions into USDC.

**When to use:** Always. The trading key must never be able to call `token.transfer(attackerAddress, amount)`.

**Trade-offs:** Slightly more contract surface than a generic call, but each entrypoint is trivially auditable.

## Data Flow

### CLOB Order Placement and Settlement

```
Trading Key EOA
    │ sign order (EIP-712) + embed in sigBlob
    │ POST to V2 CLOB API
    ▼
Polymarket CLOB (off-chain)
    │ operator matches taker vs maker
    │ calls CTFExchange.matchOrders(takerOrder, [makerOrder], ...)
    ▼
CTFExchange._performOrderChecks(makerOrder, fillAmount)
    │ → _validateTaker(taker)           // taker == address(0) or operator
    │ → hashOrder(makerOrder)           // EIP-712 hash
    │ → _validateOrder(orderHash, order)
    │     → validateOrderSignature(orderHash, order)
    │         → verifyPoly1271Signature(signer=vault, maker=vault, hash, sig)
    │             → staticcall vault.isValidSignature(hash, sigBlob)
    │                 → decode order from blob
    │                 → recompute hash, check match
    │                 → verify trading-key ECDSA sig
    │                 → check whitelist / price band / fee cap / circuit breaker
    │                 → return 0x1626ba7e
    │     → feeRateBps <= MAX_FEE_RATE_BIPS (1000)
    │     → validateTokenId (Exchange registry)
    │     → nonces[vault] == order.nonce
    ▼
CTFExchange settles: transfers USDC / ERC-1155 between vault and Exchange
    ▼
PolymarketVault balance changes
    │ (no state writes inside isValidSignature — all writes happen here via
    │  onERC1155Received hooks or explicit vault tracking calls)
```

### Owner Withdrawal Flow

```
Owner EOA
    │ calls vault.withdraw(token, amount, recipient) — onlyOwner
    │ (or vault.withdrawERC1155(ctf, tokenId, amount, recipient))
    ▼
PolymarketVault
    │ SafeERC20.safeTransfer / IERC1155.safeTransferFrom
    ▼
Recipient address (owner-controlled)
```

### Loss Guardrail State Updates

Because `isValidSignature` is called via staticcall (view context), guardrail counters cannot be incremented inside it. Updates happen via:

1. `onERC1155Received` — fires when the Exchange delivers outcome tokens to the vault (BUY settlement); vault increments net-USDC-deployed counter.
2. `onERC1155BatchReceived` — same for batch.
3. Explicit `recordSettlement(bytes32 orderHash)` — owner / anyone calls after settlement to update realized-loss tracker from on-chain `orderStatus`.

Note: This means guardrail reads inside `isValidSignature` are "as of last update", not instantaneously atomic. This is acceptable because (a) the Exchange operator is the only entity who can trigger settlement, and (b) per-epoch and realized-loss caps bound cumulative exposure, not per-trade exposure.

## Scaling Considerations

| Scale | Architecture Adjustments |
|-------|--------------------------|
| 1 vault, hundreds of orders/day | No changes; `isValidSignature` is a read-only view; no per-order on-chain txs in the live-validation path |
| 1 vault, thousands of orders/day (HFT-adjacent) | May hit Polygon RPC rate limits on fork-test infrastructure; circuit-breaker state update calls add MATIC spend |
| Multiple vaults (factory scale) | Each vault is isolated; factory is stateless after deploy; no shared state to contend on |
| NegRisk markets (v2) | Requires a second `ICTFExchange` integration pointing to `NegRiskCtfExchange` with its own domain separator; design is additive, not structural |

### Scaling Priorities

1. **First bottleneck:** Polygon gas for CTF split/merge/redeem txs and cancel/nonce-increment txs — these require MATIC; budget accordingly.
2. **Second bottleneck:** V2 CLOB API throughput for non-standard blob orders — probe early to confirm the live-validation path works before building guardrail counters.

## Anti-Patterns

### Anti-Pattern 1: Writing State Inside `isValidSignature`

**What people do:** Increment a counter or set a flag inside `isValidSignature` to track settlements in real time.

**Why it's wrong:** The Exchange calls `isValidSignature` via `SignatureCheckerLib.isValidSignatureNow`, which uses `staticcall`. Any SSTORE inside a staticcall reverts the entire signature check, causing the Exchange to reject every order.

**Do this instead:** Keep `isValidSignature` pure-read. Update guardrail counters via `onERC1155Received` hooks and/or an explicit post-settlement call.

### Anti-Pattern 2: Replicating the EIP-712 Hash Incorrectly

**What people do:** Implement `hashOrder` using `keccak256(abi.encode(...))` with the fields in a different order, or forget to cast `Side` and `SignatureType` enums to `uint8`.

**Why it's wrong:** The hash mismatches the Exchange's hash; every order is rejected with `InvalidSignature`.

**Do this instead:** Copy `ORDER_TYPEHASH` and `hashOrder` verbatim from `OrderStructs.sol` + `Hashing.sol`. Write a fork test that calls `exchange.hashOrder(order)` and `OrderHashLib.hashOrder(order)` and asserts equality.

### Anti-Pattern 3: Using `maker != signer` for POLY_1271

**What people do:** Set `signer` to the trading key EOA and `maker` to the vault.

**Why it's wrong:** `verifyPoly1271Signature` checks `signer == maker` before calling `isValidSignature`. If `signer != maker`, the check returns false immediately. For POLY_1271 the vault must be both `maker` and `signer`.

**Do this instead:** Set `order.maker = vaultAddress` and `order.signer = vaultAddress`. The trading-key EOA authorization is carried inside the vault's `isValidSignature` logic, not in the Exchange-level `signer` field.

### Anti-Pattern 4: Granting Unlimited Token Allowances to Arbitrary Addresses

**What people do:** Call `USDC.approve(tradingKey, type(uint256).max)` to let the trading key spend tokens.

**Why it's wrong:** Defeats the entire ownership-separation model; the trading key can drain USDC via `transferFrom`.

**Do this instead:** The vault grants allowances only to the configured Exchange and CTF contracts. The trading key never holds an allowance.

## Integration Points

### External Services

| Service | Integration Pattern | Notes |
|---------|---------------------|-------|
| CTFExchange | Vault is a `POLY_1271` maker; Exchange calls vault's `isValidSignature` via staticcall; vault calls Exchange's `cancelOrder` and `incrementNonce` | Domain: "Polymarket CTF Exchange" / "1" verified in `CTFExchange.sol` constructor |
| ConditionalTokens (CTF) | Vault calls `splitPosition`, `mergePositions`, `redeemPositions` directly | ERC-1155; vault must implement receiver hooks |
| USDC (ERC-20) | Vault holds USDC; approves Exchange + CTF; owner withdraws | Use `SafeERC20`; USDC on Polygon is historically `USDC.e` (bridged) — native USDC migration status should be verified at deploy time |
| Polymarket V2 CLOB API | Trading key POSTs signed orders; API accepts or rejects the non-standard blob | MEDIUM confidence; must be probed in Phase 4 |

### Internal Boundaries

| Boundary | Communication | Notes |
|----------|---------------|-------|
| `PolymarketVault` ↔ `OrderHashLib` | Internal pure library call | No storage cross-boundary; pure function |
| `PolymarketVault` ↔ `VaultFactory` | Factory deploys vault; no ongoing dependency | Factory is stateless after `deployVault(owner)` |
| `isValidSignature` ↔ guardrail state | Read-only view of storage written by `onERC1155Received` + post-settlement tracker | Must be staticcall-safe; no writes |

## Sources

- Cloned `Polymarket/ctf-exchange` — `CTFExchange.sol` (constructor, `matchOrders` onlyOperator), `Hashing.sol` (EIP-712 domain + `hashOrder`), `Signatures.sol` (`verifyPoly1271Signature` — `signer == maker` requirement), `Trading.sol` (`_validateTaker`, asset transfer flow), `Fees.sol` (`MAX_FEE_RATE_BIPS = 1000`), `NonceManager.sol` (`incrementNonce` / `isValidNonce`)
- Cloned `ERC1271Mock.sol` — magic value `0x1626ba7e` confirmed
- PROJECT.md locked decisions — immutable logic, narrow entrypoints, factory pattern

---
*Architecture research for: EVM smart-contract vault / Polymarket CLOB owner-trader separation*
*Researched: 2026-05-22*
