# Phase 4: EIP-1271 CLOB Order Validation - Context

**Gathered:** 2026-05-23
**Status:** Ready for planning
**Mode:** Orchestrator-authored (per-phase discuss skipped; design decisions front-loaded)

<domain>
## Phase Boundary

Make the vault a **`POLY_1271` maker** on the Polymarket CTF Exchange. The vault
implements EIP-1271 `isValidSignature` and validates every off-chain CLOB order
**live, on-chain, at settlement** — recomputing the order hash, verifying the
trading-key authorization, and enforcing the market whitelist and fee cap.
This realizes the project's "off-chain trading, fully on-chain enforcement"
guarantee. It also lets the vault cancel its open orders.

**In scope:**
- `isValidSignature(bytes32,bytes)` (EIP-1271) — the `POLY_1271` validation path.
- An `OrderHashLib` that replicates the Exchange's EIP-712 domain + order
  typehash exactly, so the vault recomputes the identical order hash.
- The order-authorization scheme: the trading key signs orders off-chain; the
  order's `signature` field carries a vault-defined blob the vault decodes and
  validates live.
- Owner-configurable Exchange integration address + scoped settlement
  allowances.
- An owner-set fee-rate cap.
- `cancelOrder` / `incrementNonce` passthrough so the vault (the maker) can
  cancel its open orders.
- Unit tests (mock Exchange / direct `isValidSignature` calls) + a Polygon-fork
  parity test for the order hash.

**Out of scope:** the price band and loss guardrails (Phase 5 — they slot into
`isValidSignature` alongside the whitelist/fee checks), the factory (Phase 6),
multi-outcome / NegRiskCtfExchange (v2). `redeemPositions` already exists.

**Requirements:** CLOB-01, CLOB-02, CLOB-04, CLOB-05, CLOB-06.
(CLOB-03, the price band, is Phase 5.)
</domain>

<decisions>
## Implementation Decisions

### Architecture branch — RESOLVED
Live on-chain validation is the design. The V2 CLOB API probe confirmed the
`/order` `signature` field accepts a longer-than-65-byte blob for `POLY_1271`
orders. On-chain pre-registration (REGR-01) is NOT built — it stays a documented
v2 fallback only.

### Order model (must match the Exchange exactly)
- Define the `Order` struct, `Side {BUY, SELL}`, and
  `SignatureType {EOA, POLY_PROXY, POLY_GNOSIS_SAFE, POLY_1271}` in a project
  file (e.g. `src/libraries/OrderStructs.sol`) — copied from the cloned
  `ctf-exchange` source. `Order`: `salt, maker, signer, taker, tokenId,
  makerAmount, takerAmount, expiration, nonce, feeRateBps, side, signatureType,
  signature`.
- `ORDER_TYPEHASH = keccak256("Order(uint256 salt,address maker,address signer,
  address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,
  uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,
  uint8 signatureType)")` — `side` / `signatureType` are `uint8` in the
  typehash. `signature` is excluded from the hash.

### `OrderHashLib` (`src/libraries/`)
- Pure library, no storage. Computes the Exchange's EIP-712 order hash:
  `keccak256("\x19\x01", domainSeparator, structHash)`.
- `domainSeparator = keccak256(EIP712Domain typehash, keccak256("Polymarket CTF
  Exchange"), keccak256("1"), chainId, exchangeAddress)` — name and version
  verified against the cloned `CTFExchange.sol` constructor.
- Parameterized by `exchangeAddress` and `chainId` so the vault computes the
  hash for the configured Exchange on the live chain.

### `isValidSignature(bytes32 hash, bytes signature)` — `view`, EIP-1271
The Exchange staticcalls this; it MUST be `view` / staticcall-safe. Steps:
1. Decode `signature` → `(Order order, bytes tradingKeySig)`. The blob is
   `abi.encode(order-fields, tradingKeySig)` — the vault's own format (a custom
   trading client builds it; the V2 API accepts the larger blob).
2. Recompute `OrderHashLib.hashOrder(order, exchange, block.chainid)`; if it
   does not equal `hash` → return `bytes4(0)`.
3. If `order.maker != address(this)` or `order.signer != address(this)` or
   `order.signatureType != POLY_1271` → `bytes4(0)`.
4. If the vault is `paused` → `bytes4(0)` (emergency pause stops new settlements).
5. Verify `tradingKeySig` recovers (`ECDSA.recover`) to `tradingKey`, and
   `tradingKey != address(0)` → else `bytes4(0)`. (CLOB-05)
6. If `order.tokenId` is not whitelisted (`isTokenWhitelisted`) → `bytes4(0)`.
   (CLOB-02)
7. If `order.feeRateBps > maxFeeRateBps` → `bytes4(0)`. (CLOB-04)
8. (Phase 5 inserts the price-band + guardrail checks here.)
9. All pass → return the EIP-1271 magic value `0x1626ba7e`.
Structure the function so Phase 5 can add checks at step 8 without reshaping it.

### Exchange integration address + scoped allowances
- `address public exchange` — owner-settable via `setExchange(address)`
  (owner-only; the trading key can never change it).
- On set, the vault grants the Exchange the settlement allowances it needs:
  `collateral.forceApprove(exchange, max)` (Exchange pulls USDC on a BUY fill)
  and `conditionalTokens.setApprovalForAll(exchange, true)` (Exchange pulls
  outcome tokens on a SELL fill). On reconfiguration, the OLD exchange's
  allowances are revoked first (`forceApprove(old,0)`,
  `setApprovalForAll(old,false)`). Allowances are granted only to the configured
  Exchange — never to an arbitrary address, never by the trading key.

### Fee cap (CLOB-04)
- `uint256 public maxFeeRateBps` — owner-set, must be `<= 1000` (the Exchange's
  `MAX_FEE_RATE_BIPS`). `isValidSignature` rejects an order whose `feeRateBps`
  exceeds it. Owner setter; trading key cannot change it.

### Cancellation (CLOB-06)
- `cancelOrders(Order[] calldata orders)` — calls `exchange.cancelOrder(order)`
  per order (the Exchange requires `msg.sender == order.maker`; the vault IS the
  maker). Callable by the **owner or the trading key** (cancellation is purely
  defensive — it can only invalidate the vault's own orders).
- `incrementNonce()` — calls `exchange.incrementNonce()`, bulk-invalidating all
  the vault's open orders. Callable by the **owner or the trading key**.

### Structural guarantees preserved
- `isValidSignature` is `view` — it cannot move assets; it only returns
  valid/invalid. Settlement transfers are done by the Exchange, which only ever
  credits proceeds back to the maker (the vault). No order can name an external
  recipient (the `Order` has no recipient field; assets flow maker↔Exchange).
- The trading key's only new power is "produce a signature a valid order
  carries" — it still has no withdrawal path and cannot change the Exchange
  address, the fee cap, the whitelist, or any allowance.

## Threat-model obligations for this phase

- T3 (collusion / bad-price leak): bounded later by Phase 5's price band; Phase
  4 enforces whitelist + fee cap. The fee cap blocks a malicious operator/order
  draining value through `feeRateBps`.
- T2 (shady market): `isValidSignature` rejects any order whose `tokenId` is not
  whitelisted.
- T1 / T7: no external recipient; owner-only Exchange-address + allowance
  control; the trading key cannot grant allowances.
- EIP-712 correctness: the recomputed order hash MUST equal the Exchange's — a
  mismatch silently rejects every order (or, far worse, a wrong typehash could
  validate an unintended order). The Polygon-fork parity test is mandatory.
</decisions>

<code_context>
## Existing Code Insights

- `src/PolymarketVault.sol` (Phases 1-3): `Ownable2Step, ERC1155Holder,
  ReentrancyGuard`; `onlyTradingKey`; whitelist (`isTokenWhitelisted`,
  `marketOf`); `conditionalTokens` / `collateral` integration addresses with the
  `forceApprove` scoped-allowance pattern (mirror it for `setExchange`).
- **Authoritative Exchange reference** (cloned source, verified):
  `/tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol`
  (`Order`, `ORDER_TYPEHASH`, `Side`, `SignatureType`),
  `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Hashing.sol` (EIP-712
  domain + `hashOrder`), `mixins/Signatures.sol` (the `verifyPoly1271Signature`
  path: `signer == maker && maker.code.length > 0 &&
  SignatureCheckerLib.isValidSignatureNow(maker, hash, signature)`),
  `mixins/Trading.sol` (`cancelOrder` requires `msg.sender == maker`),
  `mixins/NonceManager.sol` (`incrementNonce`), `mixins/Fees.sol`
  (`MAX_FEE_RATE_BIPS = 1000`).
- EIP-1271 magic value `0x1626ba7e`; `lib/solady/src/utils/` has
  `SignatureCheckerLib` / `ECDSA` (the Exchange uses solady's). OZ `ECDSA` is
  also available.
- Tests: unit tests in `test/unit/` with a **mock Exchange** (or by calling
  `isValidSignature` directly with crafted blobs). The order-hash parity test
  is a **fork test** — see below.
</code_context>

<specifics>
## Specific Ideas

- **Mandatory Polygon-fork parity test** (`test/integration/`): assert
  `OrderHashLib.hashOrder(order, realExchange, 137)` equals the live
  `CTFExchange.hashOrder(order)` on a Polygon fork. This is ROADMAP Phase 4
  success criterion 1 and the single highest-risk correctness check. The
  executor WRITES it under `test/integration/` but does NOT run it (offline, no
  RPC); the orchestrator runs the integration suite with a Polygon RPC. The
  orchestrator will supply the verified canonical CTFExchange address.
- Offline unit tests cover: a well-formed order returns `0x1626ba7e`; each
  rejection path returns `bytes4(0)` (hash mismatch, wrong maker/signer, wrong
  signatureType, paused, bad/again trading-key sig, non-whitelisted tokenId,
  fee over cap); `cancelOrders` / `incrementNonce` call the (mock) Exchange with
  the vault as `msg.sender`; `setExchange` grants and (on reconfig) revokes the
  scoped allowances; non-owner `setExchange` / `setMaxFeeRateBps` revert.
- `isValidSignature` must be proven `view` / staticcall-safe — a test that
  staticcalls it.
- Extend the `VaultAccessControl.t.sol` external-mutator enumeration with
  `setExchange`, `setMaxFeeRateBps`, `cancelOrders`, `incrementNonce`.
- The V2 CLOB API probe is RESOLVED (see Decisions) — record the outcome in the
  SUMMARY: live validation viable, no pre-registration fallback needed.
</specifics>

<deferred>
## Deferred Ideas

- The price band and per-epoch / realized-loss guardrails — Phase 5 (they insert
  into `isValidSignature` step 8).
- On-chain order pre-registration (REGR-01) — v2 fallback only; not built.
- ERC-7739 defensive-rehash signature wrapping — a possible future hardening for
  stock-SDK compatibility; v1 uses the vault's own blob format (a custom trading
  client builds it). Not needed — the order hash already binds `maker` (this
  vault) and the Exchange domain, so cross-vault replay is not possible.
- Multi-outcome markets / NegRiskCtfExchange — v2.
</deferred>
