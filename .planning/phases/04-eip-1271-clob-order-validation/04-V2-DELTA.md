# Phase 4 — V1 → V2 Delta Report

**Author:** Phase researcher
**Date:** 2026-05-23
**Status:** Concrete pre-implementation delta. Phase 4 was built against V1; this report tells the next executor exactly what to change to target V2.

V1 source: `/tmp/poly-research/ctf-exchange/`
V2 source: `/tmp/poly-research/ctf-exchange-v2/`
Project root: `/home/szhygulin/dev/poly-trader-owner-separation/`

V1 mainnet address: `0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E` (archived; does **not** expose POLY_1271)
V2 mainnet address: `0xE111180000d2663C0091e4f400237545B87B996B` (Quantstamp + Cantina, March 2026)
V2 NegRisk address: `0xe2222d279d744050d28e00520010520000310F59` (separate deployment of the same `CTFExchange` contract)

---

## TL;DR

1. **Order struct shape changed.** V1 has 12 EIP-712 fields (`salt, maker, signer, taker, tokenId, makerAmount, takerAmount, expiration, nonce, feeRateBps, side, signatureType`). V2 has **11** (`salt, maker, signer, tokenId, makerAmount, takerAmount, side, signatureType, timestamp, metadata, builder`). `taker`, `expiration`, `nonce`, `feeRateBps` removed; `timestamp, metadata, builder` added. The `ORDER_TYPEHASH` recomputes to `0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589` (verified by `cast keccak`).
2. **EIP-712 domain version bumped `"1"` → `"2"`.** Same `name="Polymarket CTF Exchange"`, same 4-field domain typehash. Domain separator is **no longer exposed as a stored public immutable** — V1's `domainSeparator()` (selector `0xf698da25`) does not exist on V2. V2 exposes only the EIP-5267 `eip712Domain()` (selector `0x84b0196e`); the parity fork test must obtain the separator via `eip712Domain()` or recompute it locally.
3. **Cancellation surface is GONE.** V2 has no `cancelOrder`, no `cancelOrders`, no `incrementNonce`, no `NonceManager`. The vault's Phase 4 Plan 03 `cancelOrders` and `incrementNonce` passthroughs call a dead address on V2. Replacement defensive primitive: per-user `pauseUser()` (single block-interval-delayed pause; no per-order cancel for the maker). Open-order economic recall is therefore weaker — the operator can preapprove orders and skip signature checks on already-preapproved hashes, but the **maker** cannot affirmatively cancel.
4. **Collateral is wrapped — the vault must hold and approve PMCT, NOT USDC.** V2 trades in `CollateralToken` (PMCT, `0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB`). `setExchange`'s `collateral.forceApprove(exchange, max)` MUST target the PMCT address, not raw USDC. Phase 1's `setCollateral` semantics need to be revisited: the vault now needs USDC↔PMCT wrap/unwrap entrypoints (via `CollateralOnramp`/`CollateralOfframp`), and Phase 3's CTF actions go through `CtfCollateralAdapter` rather than directly to the Gnosis CTF.
5. **POLY_1271 validation flow is unchanged byte-for-byte.** V2's `_verifyPoly1271Signature` is identical to V1's (`signer == maker && maker.code.length > 0 && SignatureCheckerLib.isValidSignatureNow(maker, hash, signature)`). Same EIP-1271 magic `0x1626ba7e`. The vault's `isValidSignature` 9-step flow survives — only Step 2 (hash recomputation) and Step 7 (fee cap, because the `feeRateBps` field is gone from `Order`) need rework.

---

## 1. Order struct — field-by-field diff

**V1** (`/tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol:8-37`):

```solidity
struct Order {
    uint256 salt;
    address maker;
    address signer;
    address taker;          // REMOVED in V2
    uint256 tokenId;
    uint256 makerAmount;
    uint256 takerAmount;
    uint256 expiration;     // REMOVED in V2
    uint256 nonce;          // REMOVED in V2
    uint256 feeRateBps;     // REMOVED in V2
    Side side;
    SignatureType signatureType;
    bytes signature;
}
```

**V2** (`/tmp/poly-research/ctf-exchange-v2/src/exchange/libraries/Structs.sol:30-57`):

```solidity
struct Order {
    uint256 salt;
    address maker;
    address signer;
    uint256 tokenId;
    uint256 makerAmount;
    uint256 takerAmount;
    Side side;
    SignatureType signatureType;
    uint256 timestamp;      // ADDED — Unix milliseconds at order creation (note: ms, not s)
    bytes32 metadata;       // ADDED — hashed metadata
    bytes32 builder;        // ADDED — origin/builder attribution
    bytes signature;
}
```

| Action | Field | Notes |
|--------|-------|-------|
| REMOVED | `taker` | V2 has no taker-restricted orders; the exchange's `_matchOrders` takes a `takerOrder` argument from the operator instead. |
| REMOVED | `expiration` | No on-chain expiration. Orders rely on `timestamp` for off-chain freshness + per-user pause for invalidation. |
| REMOVED | `nonce` | No NonceManager mixin in V2. See §7. |
| REMOVED | `feeRateBps` | Fee is now a per-call argument (`takerFeeAmount` / `makerFeeAmounts`) supplied by the operator at `matchOrders` time, capped by the global `maxFeeRateBps` storage (default 500 bps, admin-settable). |
| ADDED | `timestamp` | `uint256` — comment in source says "Unix timestamp in milliseconds at which the order was created" (`Structs.sol:49`). NOT used on-chain in any check — purely cosmetic in current code (no validation, no comparison) — it ships into the EIP-712 hash so it gets the operator's signature and into events. |
| ADDED | `metadata` | `bytes32` — hashed metadata, opaque on-chain. |
| ADDED | `builder` | `bytes32` — origin indicator (which trading frontend produced the order). |

**Field count for typehash:** 11 fields (V2) vs 12 fields (V1). The `mcopy` in V2's `_createStructHash` copies `0x160` = 352 bytes = **11 × 32**, confirming the field count.

**Side / SignatureType / MatchType enums:** UNCHANGED. POLY_1271 is still index 3. The `Side` (BUY=0, SELL=1) and `MatchType` (COMPLEMENTARY=0, MINT=1, MERGE=2) enums are byte-identical to V1.

**Storage layout for Trading.sol assembly:** V2 `_isAllComplementary` reads `side` at offset `0xC0` in the `Order` struct (`Trading.sol:601`). Counting fields: salt(0) maker(1) signer(2) tokenId(3) makerAmount(4) takerAmount(5) side(6) — `6 * 0x20 = 0xC0`. ✅

**`OrderStatus` shape changed.** V1 has `(bool isFilledOrCancelled, uint256 remaining)`. V2 packs into one slot: `(bool filled, uint248 remaining)` (`Structs.sol:86-89`). The cancellation flag is GONE — order status is "filled? + how much remains?" only. Storage layout: low byte = `filled`, upper 31 bytes = `remaining` (`Trading.sol:710-715`).

---

## 2. `ORDER_TYPEHASH` — literal type string

**V1** (`OrderStructs.sol:4-6`):
```
"Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)"
```
Hash: `0xc8acb436b87b1a4ad7c0b03d72de7c7d11ffc0e9ef94e74e0a8c8e3e7d0e9a52` (V1 keccak of the above — for record only; not used in V2).

**V2** (`Structs.sol:25-28`, hash hardcoded):
```
"Order(uint256 salt,address maker,address signer,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint8 side,uint8 signatureType,uint256 timestamp,bytes32 metadata,bytes32 builder)"
```
Hash: `0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589`

Verified by `cast keccak` against the literal string — matches the hardcoded constant in `Structs.sol:25`. ✅

The vault's `src/libraries/OrderStructs.sol:34-36` MUST be replaced with the V2 string. Same for `OrderHashLib._structHash` (must encode the V2 field set).

---

## 3. EIP-712 domain — name, version, separator exposure

| Component | V1 | V2 |
|-----------|----|----|
| Domain typehash | `keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")` = `0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f` | **Same** (4-field EIP-712 domain). |
| `name` | `"Polymarket CTF Exchange"` | **Same** (`Hashing.sol:11`). |
| `keccak256(name)` | `0xf30041e9aac4c4d3a1481d2941dfb0a844a72040e9bbc79a810d1ec5b5d6c7af` | **Same**. |
| `version` | `"1"` | `"2"` (`Hashing.sol:12`) — **CHANGED**. |
| `keccak256(version)` | `0xc89efdaa54c0f20c7adf612882df0950f5a951637e0307cdcb4c672f298b8bc6` | `0xad7c5bef027816a800da1736444fb58a807ef4c9603b7848673f7e3a68eb14a5` |
| `chainId` | Polygon 137 | **Same**. |
| `verifyingContract` | V1 exchange (`0x4bFb…982E`) | V2 exchange (`0xE111…996B`) or V2 NegRisk (`0xe222…0F59`). |
| `domainSeparator()` public view | YES — stored immutable `bytes32 public immutable domainSeparator;` (`Hashing.sol:11`), selector `0xf698da25`. | **NO** — V2's `Hashing` inherits solady's `EIP712`; the separator is recomputed on every `_hashTypedData` call. The only public exposure is `eip712Domain()` (EIP-5267) at selector `0x84b0196e`. |

**Computed V2 domain separator** for `chainId=137, verifyingContract=0xE111180000d2663C0091e4f400237545B87B996B`:

```
keccak256(abi.encode(
    0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f, // EIP712Domain typehash
    0xf30041e9aac4c4d3a1481d2941dfb0a844a72040e9bbc79a810d1ec5b5d6c7af, // keccak("Polymarket CTF Exchange")
    0xad7c5bef027816a800da1736444fb58a807ef4c9603b7848673f7e3a68eb14a5, // keccak("2")
    137,
    0xE111180000d2663C0091e4f400237545B87B996B
))
```

Verify in the fork test by either (a) calling `(,,, uint256 cid, address vc,,)= IExchangeV2(EX).eip712Domain()` and recomputing, or (b) deriving the separator from a known order via `hashOrder` minus the `0x1901` prefix + struct hash.

**Implication for `OrderHashLib`:** `VERSION_HASH = keccak256(bytes("2"))` instead of `"1"`. Single-character change in the source string — the rest of the library survives.

---

## 4. `SignatureType` enum

UNCHANGED. Both V1 and V2 declare:

```solidity
enum SignatureType { EOA, POLY_PROXY, POLY_GNOSIS_SAFE, POLY_1271 }
```

POLY_1271 is still index 3 in V2. V2 has NO new variants (no MAGIC_SAFE, no ERC-4337). The V1 mainnet bytecode is the anomaly that triggered this redo — V1's *deployed code* at `0x4bFb…982E` panics on `signatureType=3`, but the V1 *source* declares the same 4-variant enum. The empirical V1 panic was likely a Polymarket production build that pinned the enum to 3 variants and stripped POLY_1271 — not visible from the V1 source in `/tmp/poly-research/ctf-exchange/`. Either way, V2 has the full 4-variant enum and the full POLY_1271 path.

---

## 5. EIP-1271 validation flow — `_verifyPoly1271Signature`

**V1** (`Signatures.sol:125-132`):
```solidity
function verifyPoly1271Signature(address signer, address maker, bytes32 hash, bytes memory signature)
    internal view returns (bool)
{
    return (signer == maker) && maker.code.length > 0
        && SignatureCheckerLib.isValidSignatureNow(maker, hash, signature);
}
```

**V2** (`Signatures.sol:156-163`):
```solidity
function _verifyPoly1271Signature(address signer, address maker, bytes32 hash, bytes memory signature)
    internal view returns (bool)
{
    return (signer == maker) && maker.code.length > 0
        && SignatureCheckerLib.isValidSignatureNow(maker, hash, signature);
}
```

**Identical** except for the leading underscore (V2 marks all internal helpers `_`). Same magic value `0x1626ba7e`. Same `signer == maker` requirement. Same `maker.code.length > 0` non-EOA gate. Same solady `SignatureCheckerLib.isValidSignatureNow(maker, orderHash, signature)` — passes the **raw order hash and the raw signature blob** straight through to the maker's `isValidSignature`, with **no `abi.encode(Order, sig)` wrapping**.

Confirmed by V2's own test (`src/test/ERC1271Signature.t.sol:11-13`): the signature is built as `_signMessage(carlaPK, orderHash)` — just an ECDSA blob over the order hash — and the mock 1271 wallet (`src/test/dev/mocks/ERC1271Mock.sol:15-17`) does `ECDSA.recover(hash, signature) == signer ? MAGIC_VALUE_1271 : bytes4(0)`.

**Implication for the vault:** the vault's signature **blob format is unconstrained by the Exchange** — the Exchange just hands over whatever blob arrived in `order.signature`. The current `abi.encode(Order, tradingKeySig)` format works on V2 byte-for-byte. **The 9-step flow in `isValidSignature` is fundamentally unchanged.**

---

## 6. Wrapped collateral layer (PMCT)

This is the biggest architectural change and has knock-on effects on Phase 1 and Phase 3.

### 6.1 The flow

```
USDC.e  ─── CollateralOnramp.wrap(USDC.e, vault, amount) ──>  CollateralToken (PMCT) ──>  CTFExchange
                                                                                            ^
                                                                                            │ ERC20 transferFrom(vault, exchange, amount)
                                                                                            │ at matchOrders settlement
```

```
PMCT  ─── CollateralOfframp.unwrap(USDC.e, vault, amount) ──>  USDC.e to vault
PMCT  ─── CtfCollateralAdapter.splitPosition(_, _, conditionId, _, amount) ──>  USDC.e ──>  CTF outcome tokens to vault
PMCT  ─── CtfCollateralAdapter.mergePositions(...)        ──>  USDC.e (then re-wrapped to PMCT, sent back to vault)
PMCT  ─── CtfCollateralAdapter.redeemPositions(...)       ──>  USDC.e (then re-wrapped to PMCT)
```

Key contracts:

| Role | Address |
|------|---------|
| `CollateralToken` (PMCT proxy) | `0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB` |
| `CollateralOnramp` (USDC/USDC.e → PMCT) | `0x93070a847efEf7F70739046A929D47a521F5B8ee` |
| `CollateralOfframp` (PMCT → USDC/USDC.e) | `0x2957922Eb93258b93368531d39fAcCA3B4dC5854` |
| `CtfCollateralAdapter` (PMCT ↔ binary CTF positions) | `0xADa100874d00e3331D00F2007a9c336a65009718` |
| `NegRiskCtfCollateralAdapter` | `0xAdA200001000ef00D07553cEE7006808F895c6F1` |
| `PermissionedRamp` (EIP-712 witness wrap/unwrap) | `0xebC2459Ec962869ca4c0bd1E06368272732BCb08` |
| Polygon native USDC | `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359` (out of band — V2 supports either) |
| Polygon bridged USDC.e | `0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174` (out of band — adapters route through this) |

### 6.2 What the vault approves the Exchange to spend

At order settlement time, V2's `_settleComplementaryMaker` (BUY ↔ SELL match, the most common case) does:

```solidity
_transfer(taker, makerOrder.maker, takerOrder.tokenId, taking);          // CTF: taker → maker
_transfer(makerOrder.maker, address(this), 0, fillAmount + feeAmount);   // Collateral: maker → exchange
```

`_transfer(..., 0, ...)` routes to `_transferCollateral` (`AssetOperations.sol:30-34`), which calls `TransferHelper._transferFromERC20(getCollateral(), from, to, value)`. `getCollateral()` returns the address passed in `ExchangeInitParams.collateral` at deploy time — which the README declares is the **PMCT proxy** `0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB`.

**Therefore:** the vault must grant the exchange a max allowance on **PMCT**, not on USDC. The current Phase 4 `setExchange` does:

```solidity
collateral.forceApprove(newExchange, type(uint256).max);            // src/PolymarketVault.sol:418
IERC1155(address(conditionalTokens)).setApprovalForAll(newExchange, true);   // line 421
```

If `collateral` is set to USDC (current Phase 1 default), the allowance is wrong-targeted: it sits on USDC but the Exchange pulls PMCT, so every BUY fill where the vault is a maker fails with `TransferFromFailed()`.

**Required change in Phase 1's `setCollateral` model:** the vault's `collateral` storage must point to **PMCT**, not raw USDC. The vault holds PMCT for trading; it acquires PMCT by separately calling `CollateralOnramp.wrap(USDC.e, vault, amount)` (which requires the vault to first approve the Onramp to spend USDC.e). The owner-recovery path can withdraw PMCT directly, OR unwrap to USDC.e via `CollateralOfframp.unwrap(USDC.e, vault, amount)`.

### 6.3 What the vault approves the CTF Adapter to spend

Phase 3's `splitPosition` currently calls `conditionalTokens.splitPosition(collateral, bytes32(0), conditionId, partition, amount)` (`PolymarketVault.sol:472`) with `collateral = USDC` and `conditionalTokens` = the Gnosis CTF. **Under V2 this is wrong** — the operator-side mints during `matchOrders` go through `CtfCollateralAdapter`, which expects:

- caller pre-funds the adapter with PMCT (via `transferFrom(msg.sender, COLLATERAL_TOKEN, _amount)` → `unwrap` to USDC.e → `splitPosition` on the legacy CTF).
- the maker (the vault) ends up holding the legacy CTF outcome tokens (the same ERC-1155 ids as today).

So **the CTF outcome tokens the vault holds are still standard Gnosis CTF ERC-1155 positions** — that part is preserved. The Gnosis CTF address is unchanged (`0x4D97DCd97eC945f40cF65F87097ACe5EA0476045` — Polymarket binary CTF on Polygon).

For Phase 3's direct `splitPosition`/`mergePositions`/`redeemPositions` trading-key entrypoints to still work, the vault must either:
- (a) route them through `CtfCollateralAdapter` (calling `CtfCollateralAdapter.splitPosition(_, _, conditionId, _, amount)` and approving the adapter to pull PMCT), OR
- (b) keep direct Gnosis-CTF calls but switch the `collateral` parameter from USDC to USDC.e (the underlying the legacy CTF expects), which means the vault needs USDC.e holdings (not PMCT) for direct CTF calls.

Option (a) is consistent with the V2 reference deployment. The adapter at `0xADa1…9718` is the canonical pattern.

**Allowance summary the vault must hold under V2:**

| Spender | Token | Why |
|---------|-------|-----|
| V2 CTFExchange (`0xE111…996B`) | PMCT (`0xC011…2DFB`) | Pull collateral on BUY fills the vault makes. |
| V2 CTFExchange | Gnosis CTF (ERC-1155, `setApprovalForAll(true)`) | Pull outcome tokens on SELL fills the vault makes. |
| `CollateralOnramp` (`0x9307…B8ee`) | USDC.e | The vault wraps USDC.e → PMCT before trading. |
| `CollateralOfframp` (`0x2957…5854`) | PMCT | The vault unwraps PMCT → USDC.e before withdrawal. |
| `CtfCollateralAdapter` (`0xADa1…9718`) | PMCT | The vault's `splitPosition` pre-funds the adapter. |
| `CtfCollateralAdapter` | Gnosis CTF (`setApprovalForAll(true)`) | The vault's `mergePositions`/`redeemPositions` pulls outcome tokens. |

That is **six allowances**, not the current two. Each must be granted only by the owner and only to the canonical address.

---

## 7. Cancellation surface

| Function | V1 | V2 |
|----------|----|----|
| `cancelOrder(Order)` | `Trading.sol:37-39`, maker-only | **REMOVED** |
| `cancelOrders(Order[])` | `Trading.sol:43-52`, maker-only | **REMOVED** |
| `incrementNonce()` | `NonceManager.sol:9-11` | **REMOVED** (no NonceManager mixin) |
| `nonces(address)` view | `NonceManager.sol:7` | **REMOVED** |

V2's `CTFExchange.sol:22-113` exposes (from outside the operator/admin sets):

| V2 function | Caller | Purpose |
|-------------|--------|---------|
| `matchOrders(...)` (`0x3c2b4399`) | `onlyOperator` | Settlement. |
| `preapproveOrder(Order)` (`0xe3a5ced5`) | `onlyOperator` | Mark an order hash valid without re-checking signature. |
| `invalidatePreapprovedOrder(bytes32)` (`0x437f1994`) | `onlyOperator` | Un-mark a preapproval. |
| `pauseTrading()` / `unpauseTrading()` | `onlyAdmin` | Global trading pause. |
| `setUserPauseBlockInterval` / `setFeeReceiver` / `setMaxFeeRate` | `onlyAdmin` | Admin config. |
| `pauseUser()` / `unpauseUser()` | any user | Self-pause with block-delay (default 100 blocks). |
| `validateOrder(Order)` (`0x088170cb`) | public view | Off-chain checker; no state changes. |
| `validateOrderSignature(bytes32,Order)` (`0xf5db3e4b`) | public view | Off-chain checker. |
| `hashOrder(Order)` (`0x3d861a4d`) | public view | The hash used by the fork parity test. |
| `getOrderStatus(bytes32)` (`0x46423aa7`) | public view | Returns `(bool filled, uint248 remaining)`. |

**Maker-callable defensive primitives on V2:**
- `pauseUser()` — sets `userPausedBlockAt[msg.sender] = block.number + 100` (default). After ~3 min on Polygon the maker's orders all stop validating (`_validateOrder` reverts `UserIsPaused()` in `Trading.sol:62`). NO per-order revocation: the pause invalidates **all** the maker's open orders until `unpauseUser()`.
- `unpauseUser()` — clears the pause.

That's it. The maker has no way to revoke a single order. Open-order economic recall is now a global self-pause.

**Implication for the vault:**

The Phase 4 Plan 03 functions `cancelOrders(Order[])` and `incrementNonce()` (in `PolymarketVault.sol:561-586`) call selectors that **do not exist on V2** — they will revert with the bare `0x` (unknown function) when routed to the V2 exchange. They must be replaced with:

```solidity
function pauseUserOnExchange() external {
    if (msg.sender != tradingKey && msg.sender != owner()) revert NotTradingKeyOrOwner();
    if (exchange == address(0)) revert ExchangeNotSet();
    IExchangeV2(exchange).pauseUser();
}

function unpauseUserOnExchange() external onlyOwner {
    if (exchange == address(0)) revert ExchangeNotSet();
    IExchangeV2(exchange).unpauseUser();
}
```

The asymmetric gating (anyone-trusted may pause, only owner may unpause) is a deliberate hardening: a compromised trading key can self-pause to halt damage, but only the withdrawal key can resume trading. This is **stronger** than V1's `incrementNonce()` (which let the trading key both bulk-cancel AND silently undo the bulk-cancel by signing a new nonce — i.e. the trading key already had unilateral pause/unpause power in V1).

The CLOB-06 requirement ("vault can cancel its open orders and increment its Exchange nonce") needs a **scope amendment**: V2 has no per-order cancel and no nonce. The defensive guarantee shifts from "selective cancellation" to "global self-pause" — the planner must surface this trade-off to the user before locking the design.

---

## 8. NegRiskCtfExchangeV2

Per the V2 README (lines 18-19, 32-33), there are **two** addresses, both deploying the **same** `CTFExchange.sol` contract:

| Deployment | Address | `outcomeTokenFactory` parameter |
|------------|---------|---------------------------------|
| CTFExchangeV2 | `0xE111180000d2663C0091e4f400237545B87B996B` | the Gnosis CTF address (single-outcome / binary markets) |
| NegRiskCtfExchangeV2 | `0xe2222d279d744050d28e00520010520000310F59` | the NegRiskAdapter address (multi-outcome markets) |

Verified by `ExchangeDeployment.s.sol:19-43` vs lines 53-78 — `deployExchange` and `deployNrExchange` differ only in `outcomeTokenFactory`. The contract logic is identical; the routing of `splitPosition`/`mergePositions` calls is different (NegRiskAdapter sits in front of the CTF for multi-outcome markets).

The 04-CONTEXT.md `<deferred>` block says "Multi-outcome / NegRiskCtfExchange — v2." The current scope is **single-outcome only**. So:

- **Phase 4 target:** `CTFExchangeV2` at `0xE111…996B` only.
- The vault's `setExchange` accepts either address (both have identical ABI), so multi-outcome support is a Phase 6+ addition with no further `setExchange` logic change.
- The fork parity test must hit `0xE111…996B`, not `0xe222…0F59`.

---

## 9. Impact on earlier phases

### 9.1 Phase 1 — Vault skeleton + custody

`setCollateral(address)` semantics change. The `collateral` storage must point to **PMCT** (`0xC011…2DFB`), not USDC. The function name "collateral" survives but its meaning flips from "the USDC the vault holds" to "the PMCT the vault holds for trading."

**Decisions the planner must surface to the user:**
- Does the vault custody USDC, USDC.e, OR PMCT? — proposal: vault holds **PMCT** as the trading asset, with owner-callable wrap (USDC.e → PMCT via Onramp) and unwrap (PMCT → USDC.e via Offramp) entrypoints. The owner's withdrawal path can withdraw any of the three (USDC, USDC.e, PMCT) — `withdrawERC20` is already token-agnostic.
- Does the owner's normal "fund the vault" flow look like (a) "send USDC.e to the vault, then trading-key calls wrap()", or (b) "owner pre-wraps off-chain and sends PMCT"? (a) is more ergonomic; (b) is more isolated.

### 9.2 Phase 2 — Market whitelist

Unaffected. The whitelist keys on Gnosis CTF `conditionId` and ERC-1155 `tokenId` — both unchanged. `addMarket` / `removeMarket` / `isConditionWhitelisted` / `isTokenWhitelisted` / `marketOf` survive.

### 9.3 Phase 3 — CTF actions (split / merge / redeem)

`PolymarketVault.sol:468-525` currently calls `conditionalTokens.splitPosition(collateral, bytes32(0), conditionId, _binaryPartition(), amount)` directly on the Gnosis CTF, with `collateral = USDC`. Under V2:

- The Gnosis CTF itself is unchanged (still at `0x4D97DCd97eC945f40cF65F87097ACe5EA0476045`).
- The `collateral` token the CTF expects (the `address` parameter on `splitPosition`) is the underlying — **USDC.e** for the canonical Polymarket binary markets, not PMCT.
- The vault holds PMCT (for trading) — not USDC.e — so the direct CTF path no longer works without a wrap.

**Two options:**
- **Option A (preferred):** route through `CtfCollateralAdapter` (`0xADa1…9718`). The vault calls `CtfCollateralAdapter.splitPosition(address(0), bytes32(0), conditionId, new uint256[](0), amount)` (the unnamed params are interface-compatibility only, the adapter ignores them and uses USDC.e internally). The vault grants PMCT allowance to the adapter; the adapter unwraps PMCT → USDC.e, splits on the legacy CTF, and ships the outcome tokens back to the vault.
- **Option B:** keep direct CTF calls but redirect `collateral` to USDC.e. Means the vault must hold USDC.e (in addition to PMCT for trading), or wrap-on-demand for every split.

Option A is the V2-native pattern and reduces the vault's token-juggling. Option B keeps the existing function shape but moves the wrap cost onto the trading-key path.

**`forceApprove` reuse in Phase 3 `setConditionalTokens`:** under Option A, `setConditionalTokens` doesn't approve the Gnosis CTF — it approves the `CtfCollateralAdapter` to pull PMCT. Storage variable `conditionalTokens` should probably be renamed `ctfAdapter` to reflect the role, or a separate `ctfAdapter` storage slot added.

### 9.4 Phase 4 — Order validation (this phase)

Hash-recomputation library changes (`OrderHashLib`). `Order` struct changes (`OrderStructs.sol`). Cancellation passthroughs replaced by `pauseUser`/`unpauseUser` passthroughs. `isValidSignature` 9-step flow: Step 7 (fee cap) needs rework — `feeRateBps` is no longer in `Order`; the fee is supplied by the operator at `matchOrders` time and the vault has no on-order check on it. **The fee-cap defence shifts off the vault entirely.** The vault's `maxFeeRateBps` storage is now defensive only against the operator at the Exchange-storage level (the Exchange's own `setMaxFeeRate` admin function caps it globally).

This is a real defence regression. Phase 5 (the planner notes step 8 as the price-band insertion point) should consider adding a "max-realized-fee-per-fill" check via the `OrderFilled` event monitoring rather than an `isValidSignature`-time check — a topic for the discuss-phase prompt.

### 9.5 Phase 5 — Price band + guardrails

`order.expiration` is gone — Phase 5 cannot use it. `order.nonce` is gone — Phase 5 cannot use it for ordering. The maker-callable `pauseUser` is the new bulk-revocation primitive Phase 5 can leverage.

The `timestamp` field IS in the order hash but is otherwise inert — Phase 5 can add a `isValidSignature`-time check `if (order.timestamp / 1000 > block.timestamp) return bytes4(0)` to reject post-dated orders, but the trade-off is that the trading key cannot pre-sign orders for future execution. (V1's `expiration` was an upper bound, not a lower bound — the equivalent V2 check would be off-chain only because the order carries no upper-bound timestamp.)

---

## 10. Risk / audit posture

V2 ships two fresh March 2026 audits (Quantstamp and Cantina) — paths under `/tmp/poly-research/ctf-exchange-v2/audits/`. Both are **PDF only**; no markdown summaries shipped. Per scope, PDFs are skipped here. The README explicitly flags the bug bounty (`cantina.xyz/bounties/ff945ca2-…`).

What the V2 README highlights as the audit-driver design choices:

1. **No ReentrancyGuard on the exchange.** The README justifies this as "operator-only access pattern eliminates reentrancy vectors." The vault MUST keep its own `nonReentrant` on every state-changing entrypoint — the exchange's removal of the guard does NOT mean the maker can drop their guard.
2. **Custom errors throughout, unchecked arithmetic on 11 specific operations.** Auditors gate these; the vault should not feel pressured to mirror the unchecked style — the vault is custody, not throughput.
3. **Operator-driven preapproval.** The operator can mark any order valid without re-running signature checks. A compromised operator can preapprove orders the vault never authorised — but they'd still need a valid signature OR the preapproval flag, and per `Signatures.sol:23-32` the preapproval **does** run `_isValidSignature`, so the vault's `isValidSignature` still gets called. Cantina / Quantstamp likely scrutinised this; pending audit-PDF review, the vault should NOT assume preapproval is a silent bypass.

---

## 11. What survives unchanged

| Component | V1 → V2 status |
|-----------|----------------|
| Trading-key / owner separation (`Ownable2Step`, `tradingKey` rotation) | UNCHANGED |
| Emergency `paused` flag and `onlyTradingKey` modifier | UNCHANGED |
| `ERC1155Holder` for receiving CTF outcome tokens | UNCHANGED |
| Market whitelist (`addMarket` / `removeMarket` / reverse index) | UNCHANGED |
| `withdrawERC20` / `withdrawERC1155` | UNCHANGED |
| The 9-step `isValidSignature` flow shape | UNCHANGED (steps 2 and 7 change content) |
| `signer == maker == address(this)` invariant | UNCHANGED |
| EIP-1271 magic value `0x1626ba7e` | UNCHANGED |
| `abi.encode(Order, tradingKeySig)` signature blob format | UNCHANGED (V2 1271 path is byte-identical) |
| ECDSA recovery of `tradingKeySig` against `tradingKey` | UNCHANGED |
| `WTHD-03` access-enumeration discipline in `VaultAccessControl.t.sol` | UNCHANGED (extend with new entrypoints) |
| `MockExchange` call-recording pattern | UNCHANGED (mock surface changes) |
| Offline unit-test approach + fork-test integration approach | UNCHANGED |
| The `SignatureType` enum and the POLY_1271 value=3 | UNCHANGED |
| Gnosis CTF address on Polygon (`0x4D97…6045`) | UNCHANGED |
| EIP-712 4-field domain typehash | UNCHANGED |
| Domain name `"Polymarket CTF Exchange"` | UNCHANGED |
| Solidity `pragma 0.8.24` for the vault | UNCHANGED (V2 uses 0.8.30/0.8.34; vault stays on 0.8.24, the EIP-712 hash is compiler-independent) |

---

## 12. Concrete file-by-file change list

### 12.1 `src/libraries/OrderStructs.sol`

REPLACE the `Order` struct and `ORDER_TYPEHASH` constant.

```solidity
// BEFORE (lines 34-80) — V1 shape with 12 fields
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

// AFTER — V2 shape with 11 fields
bytes32 constant ORDER_TYPEHASH = keccak256(
    "Order(uint256 salt,address maker,address signer,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint8 side,uint8 signatureType,uint256 timestamp,bytes32 metadata,bytes32 builder)"
);
// SHA-3 verified: 0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589

struct Order {
    uint256 salt;
    address maker;
    address signer;
    uint256 tokenId;
    uint256 makerAmount;
    uint256 takerAmount;
    Side side;
    SignatureType signatureType;
    uint256 timestamp;     // Unix milliseconds at creation; not validated on-chain
    bytes32 metadata;      // hashed metadata; opaque on-chain
    bytes32 builder;       // origin attribution
    bytes signature;
}
```

Update the source-citation header from `/tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol` to `/tmp/poly-research/ctf-exchange-v2/src/exchange/libraries/Structs.sol:25-57`. The "12 fields" comment becomes "11 fields". Drop the V1 deviation notes; add a new one calling out the V2 `timestamp/metadata/builder` triplet.

### 12.2 `src/libraries/OrderHashLib.sol`

CHANGE `VERSION_HASH` and the `_structHash` field set.

```solidity
// BEFORE (line 37)
bytes32 internal constant VERSION_HASH = keccak256(bytes("1"));

// AFTER
bytes32 internal constant VERSION_HASH = keccak256(bytes("2"));
// V2 EIP-712 domain version — verified at Hashing.sol:12 in cloned V2 source
```

```solidity
// BEFORE (lines 57-75) — V1 12-field struct hash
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
            order.side,
            order.signatureType
        )
    );
}

// AFTER — V2 11-field struct hash
function _structHash(Order memory order) internal pure returns (bytes32) {
    return keccak256(
        abi.encode(
            ORDER_TYPEHASH,
            order.salt,
            order.maker,
            order.signer,
            order.tokenId,
            order.makerAmount,
            order.takerAmount,
            order.side,
            order.signatureType,
            order.timestamp,
            order.metadata,
            order.builder
        )
    );
}
```

Update the source-citation header to point at `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Hashing.sol:30-37` and `Structs.sol:25-28`. Comment about `Hashing.sol::hashOrder lines 22-37 exactly` updates to V2 line numbers.

### 12.3 `src/interfaces/IExchange.sol`

REPLACE the cancellation surface with the V2 pause surface.

```solidity
// BEFORE — V1 cancellation + nonce
interface IExchange {
    function cancelOrder(Order memory order) external;
    function cancelOrders(Order[] memory orders) external;
    function incrementNonce() external;
    function hashOrder(Order memory order) external view returns (bytes32);
}

// AFTER — V2 surface used by the vault
interface IExchange {
    function pauseUser() external;
    function unpauseUser() external;
    function hashOrder(Order memory order) external view returns (bytes32);
    // Optional helpers for off-chain monitoring; not invoked by the vault:
    function isUserPaused(address user) external view returns (bool);
    function userPausedBlockAt(address user) external view returns (uint256);
}
```

The interface file should be renamed in spirit but the file name `IExchange.sol` survives. The doc comment must be rewritten to reference V2 source paths (`mixins/UserPausable.sol:27-38` and `mixins/Hashing.sol:22-24`).

### 12.4 `src/PolymarketVault.sol`

Three regions of change.

**Region A — replace `cancelOrders` / `incrementNonce` (lines 561-586):**

```solidity
// REMOVE both functions and the ExchangeNotSet error reuse for them.

// ADD:
function pauseUserOnExchange() external nonReentrant {
    if (msg.sender != tradingKey && msg.sender != owner()) revert NotTradingKeyOrOwner();
    if (exchange == address(0)) revert ExchangeNotSet();
    IExchange(exchange).pauseUser();
}

function unpauseUserOnExchange() external onlyOwner nonReentrant {
    if (exchange == address(0)) revert ExchangeNotSet();
    IExchange(exchange).unpauseUser();
}
```

Asymmetric gating is intentional (see §7): trading key OR owner may pause; only owner may unpause. Surface this to the user in discuss-phase — it materially differs from the V1 `cancelOrders` / `incrementNonce` model the original Phase 4 plan locked in.

**Region B — `setExchange` allowance reconfiguration (lines 403-425):**

The `collateral.forceApprove(newExchange, max)` line is correct AS LONG AS `collateral` storage points at PMCT. The `IERC1155(address(conditionalTokens)).setApprovalForAll(newExchange, true)` line is correct AS LONG AS `conditionalTokens` storage points at the legacy Gnosis CTF (which is the V2-pulled asset for SELL fills). No code change required if Phase 1's `setCollateral` semantics are updated to take PMCT as the canonical collateral. **DOCUMENT** in the dev-comment that `collateral` is the trading collateral (PMCT under V2), not raw USDC.

**Region C — `isValidSignature` step 7 (lines 697-698):**

```solidity
// BEFORE — V1 fee-cap check on order.feeRateBps
if (order.feeRateBps > maxFeeRateBps) return bytes4(0);

// AFTER — V2 has no order.feeRateBps; REMOVE this check.
// The fee cap defence shifts to off-chain monitoring of OrderFilled events
// or to an Exchange-level admin setting (setMaxFeeRate). See §9.4.
```

`maxFeeRateBps` storage and `setMaxFeeRateBps` setter become **vestigial** — they no longer gate any on-chain path. Two options: (a) delete them entirely, (b) keep them as documentation/configuration with no on-chain enforcement and a clear comment. Recommendation: **delete** to avoid drift between stored value and actual exchange-side fees, which would mislead off-chain monitoring.

### 12.5 `test/integration/OrderHashParity.t.sol`

Update the constant and source references.

```solidity
// BEFORE (lines 34-37)
address constant POLYGON_CTF_EXCHANGE = 0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E;

// AFTER
address constant POLYGON_CTF_EXCHANGE = 0xE111180000d2663C0091e4f400237545B87B996B;
// V2 mainnet — README at /tmp/poly-research/ctf-exchange-v2/README.md:18.
```

Update the test order construction to populate `timestamp`, `metadata`, `builder` and drop `taker`, `expiration`, `nonce`, `feeRateBps`:

```solidity
Order memory o = Order({
    salt: 12345,
    maker: address(0xCAFE),
    signer: address(0xCAFE),
    tokenId: 0xabcdef,
    makerAmount: 1_000_000,
    takerAmount: 2_000_000,
    side: Side.BUY,
    signatureType: SignatureType.POLY_1271,
    timestamp: 1_700_000_000_000, // ms
    metadata: bytes32(0),
    builder: bytes32(0),
    signature: ""
});
```

Same for `testFuzz_HashParity`: replace the fuzzed inputs to match the V2 field set (drop `expiration`, `nonce`, `feeRateBps`; add fuzzed `timestamp`, `metadata`, `builder`).

### 12.6 Unit suites

- `test/unit/OrderHashLib.t.sol` — update the literal-string assertions (`test_OrderTypehash_LiteralStringMatches`, `test_EIP712DomainTypehash_LiteralStringMatches`, `test_VersionHash_Matches`) to use the V2 type string and `"2"` version. The hard-coded `POLYGON_CTF_EXCHANGE` constant moves to `0xE111…996B`.
- `test/unit/VaultEip1271.t.sol` — update `_buildOrder` to populate the V2 fields (drop `taker`, `expiration`, `nonce`, `feeRateBps`; add `timestamp`, `metadata`, `builder`). REMOVE the test cases that exercise the now-gone Step 7 fee-cap rejection. The other 8 steps survive.
- `test/unit/VaultCancellation.t.sol` — rename to `VaultUserPause.t.sol`. Replace `cancelOrders` / `incrementNonce` assertions with `pauseUserOnExchange` / `unpauseUserOnExchange`. Reflect the asymmetric gating (owner OR trading key may pause; only owner may unpause — attacker, trading key, and unconfigured-vault revert cases all change).
- `test/unit/VaultExchangeConfig.t.sol` — survives unchanged structurally; update mock surface and any references to V1-specific selectors.
- `test/unit/VaultAccessControl.t.sol` — the WTHD-03 enumeration MUST be extended:
  - REMOVE `cancelOrders`, `incrementNonce` rows.
  - ADD `pauseUserOnExchange`, `unpauseUserOnExchange` rows with their gates documented.
  - Keep `setExchange`, `setMaxFeeRateBps` rows (the latter only if `maxFeeRateBps` is retained as vestigial; remove if deleted).
- `test/unit/mocks/MockExchange.sol` — REWRITE:
  - REMOVE `cancelOrder`, `cancelOrders`, `incrementNonce`, the corresponding senders arrays/counters.
  - ADD `pauseUser()` / `unpauseUser()` recorders. Track `pauseUserSenders[]` and `unpauseUserSenders[]`.
  - Update `hashOrder` to be V2-shaped (it already calls `OrderHashLib.hashOrder` which is library-version-bound, so once `OrderHashLib` is updated this is automatic).

### 12.7 `CLAUDE.md` (project)

The "Build, Test & Environment" section's reference paths are correct; the "Reference source" line should be extended to include `/tmp/poly-research/ctf-exchange-v2/`. Recommend:

```
**Reference source:** the cloned Polymarket contracts are at `/tmp/poly-research/`:
- `ctf-exchange-v2/` — **authoritative for Phase 4+** (V2 mainnet `0xE111…996B`, Quantstamp + Cantina audited March 2026).
- `ctf-exchange/` — V1, archived; reference only for the V1→V2 delta in `04-V2-DELTA.md`.
- `neg-risk-ctf-adapter/`, `uma-ctf-adapter/` — supporting reference for v2 features.
```

Add a one-line note under "Constraints": "Trading-collateral asset is **PMCT** (`0xC011…2DFB`), not raw USDC — see §6 of `04-V2-DELTA.md`."

### 12.8 Planning artifacts

`04-CONTEXT.md`, `04-RESEARCH.md`, `04-SUMMARY.md` (and the three plan files `04-01-PLAN.md`, `04-02-PLAN.md`, `04-03-PLAN.md`) all cite V1 source paths and selectors. None of these need to be rewritten before code change — they are historical record. **`04-VALIDATION.md` MUST be amended** to record that the V1-targeted Phase 4 build is being retargeted to V2 mid-phase; the validation evidence (fork parity test results) will be regenerated against V2.

A new addendum file (`04-CONTEXT-V2-AMENDMENT.md` is reasonable) should capture the user-facing decisions that need re-confirmation:

1. **Defensive primitive**: V1 `cancelOrders` + `incrementNonce` (per-order cancel + bulk-cancel) → V2 `pauseUser` (global self-pause). Confirm the trade-off is acceptable.
2. **Trading collateral**: USDC → PMCT. Confirm the vault custody asset.
3. **Fee-cap defence**: vault-side `feeRateBps` check → off-chain monitoring. Confirm the regression is acceptable, or commit to building event-monitoring infrastructure in Phase 5.
4. **CTF actions routing**: direct Gnosis CTF → `CtfCollateralAdapter`. Confirm Option A (adapter) over Option B (vault holds USDC.e and calls CTF directly).

---

## 13. Implementation plan (ordered)

Run these in sequence — each step depends on the previous compiling cleanly.

1. **OrderStructs.sol** — replace the V1 struct + typehash with the V2 version (§12.1). `forge build` will fail at every downstream consumer; that is desired — it surfaces the call sites.
2. **OrderHashLib.sol** — update `VERSION_HASH` to `keccak256("2")` and `_structHash` to the 11-field V2 list (§12.2). `forge build` should now pass for the library.
3. **IExchange.sol** — replace cancel/nonce selectors with pause/unpause (§12.3). `forge build` will fail at the vault's `cancelOrders`/`incrementNonce` callers — desired.
4. **PolymarketVault.sol Region A** — replace `cancelOrders`/`incrementNonce` with `pauseUserOnExchange`/`unpauseUserOnExchange` (§12.4 Region A).
5. **PolymarketVault.sol Region C** — remove the `order.feeRateBps > maxFeeRateBps` check from `isValidSignature`. Decide whether to retain `maxFeeRateBps` storage as vestigial or delete; if delete, remove the setter and the `FeeCapExceedsExchangeMax` error too.
6. **MockExchange.sol** — strip cancel/nonce surface, add pause/unpause recorders (§12.6).
7. **OrderHashLib.t.sol, VaultEip1271.t.sol, VaultExchangeConfig.t.sol** — update fixtures to V2 field set, drop fee-cap step in EIP-1271 tests (§12.6).
8. **VaultCancellation.t.sol → VaultUserPause.t.sol** — rename + rewrite for the new gating (§12.6).
9. **VaultAccessControl.t.sol** — extend WTHD-03 enumeration (§12.6).
10. **test/integration/OrderHashParity.t.sol** — flip the exchange address and the order fixture to V2 (§12.5).
11. **CLAUDE.md** — update reference-source paths and the collateral asset note (§12.7).
12. **04-VALIDATION.md** — add a "V2 retarget" entry (§12.8).
13. **04-CONTEXT-V2-AMENDMENT.md** — create the user-decision capture (§12.8).
14. **Phase 1 & Phase 3 follow-up** — if Option A (adapter routing) is confirmed for Phase 3, that work is **a separate retarget**, not part of this Phase 4 V2 delta. Surface in 04-SUMMARY.

The git workflow: branch the V2 retarget separately from the V1 Phase 4 work that already landed. Treat this as a **migration PR**, not a fix-up.

---

## 14. Verification

### 14.1 Offline unit suite

After steps 1-9 above:

```bash
cd /home/szhygulin/dev/poly-trader-owner-separation
forge build
forge test --no-match-path 'test/integration/**'   # default profile, all unit + fuzz
```

Expected outcomes:
- `OrderHashLib.t.sol::test_OrderTypehash_LiteralStringMatches` — passes against the V2 type string.
- `OrderHashLib.t.sol::test_VersionHash_Matches` — passes against `keccak256("2")`.
- `VaultEip1271.t.sol::test_IsValidSignature_HappyPath` — passes with V2-shaped order.
- `VaultEip1271.t.sol::test_IsValidSignature_RejectsFeeOverCap` — DELETED (no longer applicable).
- `VaultUserPause.t.sol` — new suite, passes.
- All other rejection-path tests in `VaultEip1271.t.sol` — pass (steps 1-6, 8, 9 unchanged in logic).

### 14.2 Polygon-fork parity test

After step 10, the orchestrator runs:

```bash
export POLYGON_RPC_URL="<an archive RPC, e.g. Alchemy>"
FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL" \
    --match-contract OrderHashParityTest -vv
```

Expected:
- `test_HashParity_StaticFixture` — `OrderHashLib.hashOrder(o, 0xE111…996B, 137) == IExchange(0xE111…996B).hashOrder(o)`.
- `testFuzz_HashParity` — 256 random V2-shaped orders, all matching.

If either fails, the most likely culprits are:
1. `VERSION_HASH` still on `"1"` — domain separator mismatch.
2. `_structHash` field order wrong — single-field swap collapses the entire hash.
3. Wrong V2 selector for `hashOrder` (V1 selector `0xe50e4f97` vs V2 selector `0x3d861a4d`) — the `IExchange.hashOrder` call would revert; debug by `cast call $EX 0x3d861a4d <abi-encoded-Order>` against a known order.

### 14.3 Empirical V2 sanity check (orchestrator only — has network)

```bash
# Domain separator via eip712Domain()
cast call 0xE111180000d2663C0091e4f400237545B87B996B "eip712Domain()" --rpc-url "$POLYGON_RPC_URL"
# Returns: (fields, name, version, chainId, verifyingContract, salt, extensions)
# Expect: name="Polymarket CTF Exchange", version="2", chainId=137, vc=0xE111...996B

# Hash a known order
cast call 0xE111180000d2663C0091e4f400237545B87B996B \
    "hashOrder((uint256,address,address,uint256,uint256,uint256,uint8,uint8,uint256,bytes32,bytes32,bytes))" \
    "(12345,0x000000000000000000000000000000000000CAFE,0x000000000000000000000000000000000000CAFE,11259375,1000000,2000000,0,3,1700000000000,0x0000000000000000000000000000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000,0x)" \
    --rpc-url "$POLYGON_RPC_URL"
# Returns: 32-byte order hash — must match local OrderHashLib output for the same Order.

# Selector existence sanity
cast call 0xE111180000d2663C0091e4f400237545B87B996B "cancelOrder((uint256,...))" --rpc-url "$POLYGON_RPC_URL"
# Expect: revert / "execution reverted: 0x..." (selector not in dispatcher) — confirms cancel surface gone.
```

### 14.4 What's NOT verified in this delta

- The PDF audit reports (Quantstamp + Cantina March 2026). Manual review required before mainnet deploy.
- The `CollateralOnramp` / `CollateralOfframp` access-control model. Per `CollateralOnramp.sol:50-60` the `wrap` function is unrestricted (anyone with USDC can wrap) and unpaused-checked; this means the vault can call it directly without needing a permission grant.
- The `CtfCollateralAdapter` event semantics (does its `splitPosition` emit `PositionsSplit` from a different contract address than the vault's `splitPosition` does?). Affects event-monitoring infrastructure.
- The `pauseUser()` block-delay default (100 blocks ≈ 3 min on Polygon at 2s blocks). If the admin has changed `userPauseBlockInterval` since deploy, the vault's effective grace period changes. Read it: `cast call $EX "userPauseBlockInterval()"`.

---

**End of delta. The next executor should treat §12 + §13 as the build sheet and §14 as the green/red gate.**
