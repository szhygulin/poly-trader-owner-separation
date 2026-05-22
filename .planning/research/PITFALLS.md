# Pitfalls Research

**Domain:** EVM smart-contract vault — Polygon / Polymarket CLOB trading with owner-trader separation
**Researched:** 2026-05-22
**Confidence:** HIGH (on-chain pitfalls verified against cloned source; API pitfalls MEDIUM)

## Critical Pitfalls

### Pitfall 1: Writing State Inside `isValidSignature` (Staticcall Violation)

**What goes wrong:**
Any `SSTORE` inside `isValidSignature` causes the Exchange's `SignatureCheckerLib.isValidSignatureNow` staticcall to revert. The Exchange catches the revert and returns `false` from signature validation — every single vault order is rejected permanently, silently.

**Why it happens:**
Developers naturally want to track settlement (increment a counter, record the order hash) at the moment validation is triggered. The staticcall constraint is non-obvious and not surfaced in the EIP-1271 spec itself.

**How to avoid:**
Keep `isValidSignature` as a pure view function. All guardrail counter updates happen via:
- `onERC1155Received` / `onERC1155BatchReceived` hooks (fire when Exchange delivers tokens to vault)
- An explicit `recordSettlement(bytes32 orderHash)` function called post-settlement

**Warning signs:**
- Orders submitted to the CLOB never settle even though the hash and signature appear correct
- `forge test --fork-url` shows `isValidSignature` returning `bytes4(0)` instead of `0x1626ba7e`

**Phase to address:** Phase 4 (EIP-1271 implementation) — write a dedicated test that calls `isValidSignature` via staticcall and asserts no reverts.

---

### Pitfall 2: EIP-712 Hash Mismatch

**What goes wrong:**
`isValidSignature` returns the magic value but every order still fails with `InvalidSignature` at the Exchange. The Exchange computes the order hash using its own `hashOrder` and passes it to the vault; if the vault recomputes a different hash from the decoded order blob, the check `computed != hash` fails.

**Why it happens:**
Common mistakes: wrong field order in `abi.encode`, missing fields, `Side` / `SignatureType` enums encoded as their full type rather than `uint8`, wrong domain name or version string, using `_domainSeparatorV4()` without the Exchange's exact domain (name = "Polymarket CTF Exchange", version = "1").

**How to avoid:**
- Copy `ORDER_TYPEHASH` verbatim from `OrderStructs.sol`:
  `"Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)"`
- Copy `hashOrder` field encoding from `Hashing.sol` (verified: all 12 fields, enums as-is in `abi.encode` which coerces them to `uint8`)
- Write a fork test: `assertEq(OrderHashLib.hashOrder(order), exchange.hashOrder(order))`

**Warning signs:**
- Unit tests pass but fork integration tests fail on signature validation
- `cast call exchange.hashOrder(order)` differs from local library output

**Phase to address:** Phase 4 (OrderHashLib) — hash-equality fork test is a mandatory acceptance criterion.

---

### Pitfall 3: `signer != maker` for POLY_1271

**What goes wrong:**
Setting `order.signer` to the trading key EOA and `order.maker` to the vault. `verifyPoly1271Signature` checks `signer == maker` as its first condition (verified in `Signatures.sol` line 130). If they differ, it returns `false` before even reaching the `isValidSignature` call.

**Why it happens:**
Other signature types (POLY_PROXY, POLY_GNOSIS_SAFE) split `signer` (EOA) and `maker` / `associated` (the wallet). Developers assume POLY_1271 follows the same pattern.

**How to avoid:**
For POLY_1271: set `order.maker = vaultAddress` AND `order.signer = vaultAddress`. The trading key EOA authorization is internal to the vault — carried inside the signature blob — not expressed in the Exchange-level `signer` field.

**Warning signs:**
- `exchange.validateOrder(order)` reverts with `InvalidSignature` even though `isValidSignature` on the vault returns the magic value when called directly

**Phase to address:** Phase 4 — add an explicit unit test asserting `order.signer == order.maker == vault.address`.

---

### Pitfall 4: Stale Order Settles After Market De-Whitelisting

**What goes wrong:**
An open order was placed while a market was whitelisted. The owner later removes the market from the whitelist (e.g., suspected manipulation). The order was already matched by the operator and is being settled — it passes the Exchange's `_validateOrder` checks (nonce, expiry, token registration) but hits `isValidSignature`. If the live-validation path re-checks the whitelist at settlement time, it correctly rejects the order. But if the pre-registration fallback was used and the registered hash was never revoked, the order settles on a de-whitelisted market.

**Why it happens:**
Pre-registration stores a hash approval that is decoupled from the current whitelist state. Whitelist removal does not automatically invalidate registered hashes.

**How to avoid:**
- **Live validation path:** safe by design — whitelist is checked at settlement time.
- **Pre-registration fallback:** when a market is de-whitelisted, the vault must also call `exchange.cancelOrder` or `exchange.incrementNonce` for any open orders on that market. The de-whitelist function should accept a list of order hashes to cancel atomically.

**Warning signs:**
- Settlement succeeds on a market the owner believes is blocked
- Registered hashes are not garbage-collected on whitelist removal

**Phase to address:** Phase 2 (whitelist) — document the de-whitelist + cancel flow requirement; Phase 5 (guardrails) — if pre-registration is added, enforce cancel-on-de-whitelist.

---

### Pitfall 5: Reentrancy via ERC-1155 Receiver Hooks

**What goes wrong:**
The CTF contract is an ERC-1155 and calls `onERC1155Received` on the vault when delivering tokens. A malicious or buggy CTF contract could use this hook to re-enter the vault's `splitPosition`, `mergePositions`, or `cancelOrder` functions before state is settled.

**Why it happens:**
ERC-1155 transfer hooks fire after the token balance is updated but the vault's own state (epoch counter, realized-loss tracker) may not yet reflect the completed trade. Standard reentrancy guards are often applied only to the top-level user-facing functions, missing the hook entry point.

**How to avoid:**
Apply `nonReentrant` from OZ `ReentrancyGuard` to `onERC1155Received`, `onERC1155BatchReceived`, and all trading-key entrypoints. Follow checks-effects-interactions strictly inside hook implementations.

**Warning signs:**
- Invariant test detects vault balance inconsistency when CTF callbacks are simulated mid-call
- `slither` reports reentrancy in receiver hooks

**Phase to address:** Phase 1 (vault skeleton) — apply `nonReentrant` globally from the start; cheaper to add early than retrofit.

---

### Pitfall 6: Trading Key Drains Value via CTF Split into Unresolvable Market

**What goes wrong:**
The trading key calls `vault.splitPosition` for a market that is not on the whitelist (or was removed). The CTF `splitPosition` converts USDC into outcome tokens for that market. If the market never resolves, the USDC is effectively locked.

**Why it happens:**
`splitPosition` and `mergePositions` are on-chain CTF primitives that the vault calls directly. If the whitelist check is applied only to CLOB order validation (`isValidSignature`) and not to `splitPosition`, the trading key can bypass it.

**How to avoid:**
Apply the market whitelist check inside `vault.splitPosition` and `vault.mergePositions` (check `conditionId` against the whitelist). Only `redeemPositions` can be called for any conditionId — resolution is a one-way value recovery, not a loss vector.

**Warning signs:**
- Unit test shows trading key can `splitPosition` into a conditionId not on the whitelist
- Vault holds outcome tokens for an unregistered market

**Phase to address:** Phase 3 (CTF actions) — whitelist check is a mandatory acceptance criterion for `splitPosition`.

---

### Pitfall 7: V2 CLOB API Rejecting Non-Standard Signature Blob

**What goes wrong:**
The live-validation path embeds the ABI-encoded `Order` struct (~400 bytes) plus the 65-byte trading-key ECDSA sig inside `order.signature`. If the V2 CLOB API validates the signature blob length or format (e.g., expects exactly 65 bytes for POLY_1271), it rejects the order before it reaches the on-chain Exchange.

**Why it happens:**
The CLOB API's blob validation behavior for POLY_1271 (signature_type=3) is undocumented. The off-chain API may have stricter validation than the on-chain Exchange.

**How to avoid:**
Probe the V2 API with a minimal POLY_1271 order using a non-standard blob in Phase 4 before committing the live-validation path. If rejected, fall back to the pre-registration design (REGR-01).

**Warning signs:**
- CLOB API returns HTTP 4xx on order submission even though the order is valid on-chain
- API error message references signature length or format

**Phase to address:** Phase 4 — API probe is a gate; architecture branches here.

---

### Pitfall 8: `taker` Field Set to a Non-Zero, Non-Operator Address

**What goes wrong:**
`Trading._validateTaker` enforces `taker == address(0) || taker == msg.sender` where `msg.sender` is the Polymarket operator. Any non-zero taker that is not the operator causes revert with `NotTaker`. An order specifying a specific counterparty will never settle.

**Why it happens:**
Developers expect the `taker` field to act as a counterparty whitelist. The Exchange only uses it to enforce that the operator submitted the settlement.

**How to avoid:**
Always set `order.taker = address(0)` (public order). Counterparty selection is handled entirely by the off-chain CLOB.

**Warning signs:**
- Orders with non-zero `taker` addresses never settle
- `exchange.validateOrder(order)` reverts with `NotTaker`

**Phase to address:** Phase 4 — document taker = address(0) in `OrderHashLib` natspec and order-construction helpers.

---

## Technical Debt Patterns

| Shortcut | Immediate Benefit | Long-term Cost | When Acceptable |
|----------|-------------------|----------------|-----------------|
| Hardcode Exchange + CTF addresses as immutables (no owner configurability) | Simpler deployment | Vault is bricked if Polymarket redeploys Exchange; cannot switch to NegRisk Exchange in v2 | Never — keep addresses owner-configurable |
| Skip fork tests; unit-test only with mocks | Faster CI | Hash mismatch and allowance bugs only surface in production | Never for a fund-custody contract |
| Skip `nonReentrant` on ERC-1155 hooks initially | Fewer lines | Reentrancy vector left open; expensive to retrofit and audit | Never |
| Use a single `pause` flag for both trading-key and owner actions | Simpler | Emergency pause blocks owner withdrawal — owner cannot recover funds during an incident | Never — pause must block only trading-key actions |
| No NatSpec during development; add before audit | Faster iteration | Auditors charge more for undocumented code; invariant test coverage harder to write | Acceptable during Phases 1–5; mandatory by Phase 7 |

## Integration Gotchas

| Integration | Common Mistake | Correct Approach |
|-------------|----------------|------------------|
| CTFExchange `cancelOrder` | Calling from the trading key EOA directly (it will fail — `cancelOrder` requires `msg.sender == order.maker`, and the maker is the vault address) | Vault exposes `cancelOrder(Order order) onlyTradingKey` which calls `exchange.cancelOrder(order)` with `msg.sender = vault` |
| CTFExchange `incrementNonce` | Calling from owner or trading key EOA directly (nonces[vault] won't be incremented) | Vault exposes `incrementNonce() onlyTradingKeyOrOwner` which calls `exchange.incrementNonce()` with `msg.sender = vault` |
| CTF `splitPosition` / `mergePositions` | Vault forgets to `approve` the CTF contract for USDC before splitting | In constructor or when CTF address is set, call `USDC.approve(ctf, type(uint256).max)`. The Exchange's own `Assets.sol` does this on construction — the vault must do the same |
| USDC allowance for Exchange | Vault forgets to approve Exchange for USDC (needed for BUY orders where vault is maker) | Approve Exchange on construction and when Exchange address is (re)configured |
| ERC-1155 approval for Exchange | Exchange needs `setApprovalForAll(exchange, true)` to transfer outcome tokens during SELL settlements | Set in constructor and when Exchange address is (re)configured |

## Performance Traps

| Trap | Symptoms | Prevention | When It Breaks |
|------|----------|------------|----------------|
| Storing order hash history for all settled orders | Gas cost per settlement grows unboundedly; Polygon block gas limit hit | Store only the minimum state needed for guardrails (epoch counter, realized-loss accumulator); do not replay all order hashes | ~100k settled orders |
| Re-reading `orderStatus` from the Exchange inside `isValidSignature` | Extra SLOAD + external view call inside staticcall; gas cost per signature check | Cache locally or rely on the Exchange's own `_validateOrder` doing the check; avoid redundant external reads | High-frequency trading, hundreds of settlements/day |
| Large `Order` struct ABI-decoded on every `isValidSignature` call | ~400 bytes decoded per call; moderate gas per settlement | Acceptable for hundreds/day; profile before scaling to thousands | Thousands of orders/day (unlikely for this use case) |

## Security Mistakes

| Mistake | Risk | Prevention |
|---------|------|------------|
| T1: Trading key calls a `withdrawUSDC` function | Direct fund theft | No such function exists with `onlyTradingKey` — all withdrawal functions are `onlyOwner` |
| T2: Trading key references an attacker-created CTF market | Value locked in unresolvable market | Market whitelist checked in `isValidSignature` and `splitPosition` |
| T3: Trading key colludes with CLOB counterparty on bad-priced orders within whitelisted market | Bounded value leak | Price band + fee cap + per-epoch USDC cap + realized-loss circuit breaker; residual risk documented |
| T4: Trading key sets `feeRateBps = 1000` (10%) on all orders | Fee drain bounded by Exchange's hard max | The vault's own fee cap (owner-configurable, default lower than 1000) is the first gate |
| T7: Trading key calls `USDC.approve(attackerAddress, max)` | Allowance gives attacker drain capability | Vault has no `approve(arbitrary, amount)` function callable by trading key; vault only approves Exchange and CTF |
| T8: Stale order settles after market de-whitelisting | Bypasses whitelist intent | Live validation re-checks at settlement; pre-registration fallback must cancel open orders on de-whitelist |
| T9: Reentrancy via `onERC1155Received` | State corruption or double-settlement | `nonReentrant` on all entry points and ERC-1155 hooks |
| Domain separator mismatch | Every order permanently rejected | Fork test asserting hash equality with live Exchange |

## "Looks Done But Isn't" Checklist

- [ ] **EIP-712 hash:** Unit tests pass but fork test comparing `vault.hashOrder(o)` vs `exchange.hashOrder(o)` has not been run — verify on a Polygon fork.
- [ ] **POLY_1271 maker/signer:** `order.signer` and `order.maker` are both set to the vault address in all test fixtures — verify no test uses the trading key as `signer`.
- [ ] **Staticcall safety:** `isValidSignature` compiles without storage writes — run `forge test --fork-url` with a real Exchange call; not just a mock.
- [ ] **ERC-1155 approval:** `ctf.isApprovedForAll(vault, exchange) == true` — verify in integration test after construction.
- [ ] **USDC approval:** `usdc.allowance(vault, exchange) == type(uint256).max` — verify in integration test after construction.
- [ ] **Emergency pause blocks trading key only:** After `pause()`, trading key entrypoints revert but `withdraw` still succeeds for owner — explicit unit test required.
- [ ] **`cancelOrder` sender:** `vault.cancelOrder(order)` emits `OrderCancelled` on the Exchange — verify with a fork test, not a mock, because the Exchange checks `msg.sender == order.maker`.
- [ ] **Whitelist enforced on `splitPosition`:** Trading key cannot split into a conditionId not on the whitelist — unit test required.
- [ ] **Circuit breaker auto-pause:** When realized loss exceeds threshold, `isValidSignature` returns `bytes4(0)` and all new orders are blocked — unit test with accumulated loss simulation required.
- [ ] **Two-step ownership:** New owner can only take control after calling `acceptOwnership()` — unit test the transfer + accept flow.

## Recovery Strategies

| Pitfall | Recovery Cost | Recovery Steps |
|---------|---------------|----------------|
| EIP-712 hash mismatch discovered post-deploy | HIGH | All in-flight orders are already invalid. Owner pauses vault, deploys a new immutable vault with correct hash, migrates funds (withdraw + re-deposit). Cannot patch immutable logic. |
| Trading key compromised | LOW | Owner calls `setTradingKey(newKey)` — takes effect immediately. Revoke old key. Cancel open orders via `incrementNonce`. No fund migration needed. |
| V2 CLOB API rejects non-standard blobs | MEDIUM | Implement pre-registration fallback (REGR-01); no vault redeploy needed if `registerOrderHash` was included as a latent function from Phase 4. |
| Circuit breaker triggered | LOW | Owner reviews positions, calls `resetCircuitBreaker()` after confirming cause. No fund migration. |
| Polymarket redeploys Exchange | MEDIUM | Owner calls `setExchangeAddress(newExchange)`, re-approves tokens. Vault continues operating with new Exchange address. |
| Owner key compromised | CATASTROPHIC | Out of scope by definition — the owner controls withdrawal. Mitigate by setting vault owner to a hardware-wallet-controlled multisig (external to the vault). |

## Pitfall-to-Phase Mapping

| Pitfall | Prevention Phase | Verification |
|---------|------------------|--------------|
| Staticcall violation in `isValidSignature` | Phase 4 | Test: call `isValidSignature` via `staticcall` in Foundry; assert no revert |
| EIP-712 hash mismatch | Phase 4 | Fork test: `assertEq(lib.hashOrder(o), exchange.hashOrder(o))` |
| `signer != maker` for POLY_1271 | Phase 4 | Unit test: assert `order.signer == order.maker == vault.address` in all paths |
| Stale order after de-whitelist | Phase 2 (whitelist) + Phase 5 (guardrails) | Integration test: de-whitelist mid-flight order, verify `isValidSignature` returns `bytes4(0)` |
| Reentrancy via ERC-1155 hooks | Phase 1 (skeleton) | Invariant test: vault balance invariant holds under recursive ERC-1155 callback |
| Trading key bypasses whitelist via `splitPosition` | Phase 3 (CTF actions) | Unit test: trading key `splitPosition` on non-whitelisted conditionId reverts |
| V2 API blob rejection | Phase 4 | API probe against live V2 endpoint; gate architecture branch |
| `taker` field non-zero | Phase 4 | Unit test: order with non-zero taker fails `exchange.validateOrder` |

## Sources

- Cloned `Polymarket/ctf-exchange` — `Signatures.sol` (staticcall via `SignatureCheckerLib.isValidSignatureNow`, `signer == maker` check), `Trading.sol` (`_validateTaker`, `_cancelOrder` msg.sender check), `Assets.sol` (CTF approval in constructor), `NonceManager.sol`
- PROJECT.md threat model — T1 through T9
- Standard EVM smart-contract security references — reentrancy via ERC-1155, staticcall state-write revert

---
*Pitfalls research for: EVM smart-contract vault / Polymarket CLOB owner-trader separation*
*Researched: 2026-05-22*
