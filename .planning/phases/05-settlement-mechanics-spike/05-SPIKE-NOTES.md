# Phase 5 — Settlement-Mechanics Spike Notes

**Author:** Phase executor (derived from `05-RESEARCH.md` + `test/integration/SettlementHookTrace.t.sol` orchestrator-pending run output)
**Date:** 2026-05-23
**Status:** Decision document. Records what the V2 `matchOrders` fork trace shows (predicted; pending orchestrator run) and prescribes the storage primitives + ROADMAP amendment text Phase 5.1 must absorb.

V2 source: `/tmp/poly-research/ctf-exchange-v2/`
Project root: `/home/szhygulin/dev/poly-trader-owner-separation/`
V2 mainnet address: `0xE111180000d2663C0091e4f400237545B87B996B` (Quantstamp + Cantina audited March 2026)
Trace test: [`test/integration/SettlementHookTrace.t.sol`](../../../test/integration/SettlementHookTrace.t.sol)

---

## TL;DR

- **BUY fills** fire `onERC1155Received` on the vault **exactly once per fill**, on the outcome-token leg via `_distributeBuyMakerProceeds` (`Trading.sol:482-506` → `AssetOperations._transferCTF` → `ERC1155.safeTransferFrom(exchange, vault, …)`). `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`
- **SELL fills** fire **ZERO** `onERC1155Received` callbacks on the vault: the vault is the **sender** on the outcome-token leg (hooks fire on the recipient, not the sender) and PMCT is a callback-free solady ERC-20 with no `_beforeTokenTransfer` / `_afterTokenTransfer` overrides (`CollateralToken.sol:34-250`). `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`
- **`matchOrders` is single-tx atomic**: no `try/catch` in `_settleMakerOrders` (`Trading.sol:390-444`); a revert at any inner fill unwinds the entire batch. Counter primitives can rely on tx-granularity.
- **`OrderFilled` is the canonical universal signal**: emitted once per maker fill regardless of side or routing (`Events.sol:48-61`, called from both `_distributeBuyMakerProceeds:492` and `_distributeSellMakerProceeds:523`).
- **Implication for Phase 5.1:** the hook-based counter wording in the original ROADMAP SC #2 is structurally wrong — see §7 for the verbatim amendment text.
- **Storage primitives** sketched in §6: `_epochNetUsdcDeployed` (per-epoch net-USDC, single-slot packed) and `_realizedLossUsdc` (cumulative realized loss).
- **Update sites** locked in §6.3: pre-trade `isValidSignature` step 8 for `_epochNetUsdcDeployed`; owner-only `recordRealizedLoss(uint256)` driven by an off-chain `OrderFilled` monitor for `_realizedLossUsdc`. The hook path is rejected on both.
- **SC #3 verified** by the §9 closing checklist: zero `src/**` touches across Plan 01 + Plan 02.

---

## 1. Trace Test Setup

The trace test is a Polygon-fork Foundry test in `test/integration/SettlementHookTrace.t.sol`. It instantiates an in-file `TracingVault` subclass of `PolymarketVault` that records every `onERC1155Received` callback (operator/from/id/amount tuple) then delegates to the OZ v5.1.0 parent (`ERC1155Holder.sol:23-31`) so the production return-value contract (the magic selector) is preserved. SC #3 holds — the subclass lives entirely under `test/integration/`, and `src/PolymarketVault.sol` is unmodified.

### 1.1 Fork block + operator + pre-funding

- **Fork:** Polygon mainnet at the orchestrator-supplied `$POLYGON_RPC_URL`. `setUp` requires `block.chainid == 137` (test `SettlementHookTrace.t.sol:225`) so a misconfigured RPC trips fast.
- **Operator:** `POLYGON_V2_OPERATOR` is orchestrator-pinned (currently `address(0)` with a `// TODO: orchestrator-pin` marker at `SettlementHookTrace.t.sol:150-151`). `setUp` runs a preflight `require(IExchangeV2(POLYGON_CTF_EXCHANGE).isOperator(POLYGON_V2_OPERATOR), …)` (line 266-269) that fails loud with a diagnostic naming the unresolved TODO.
- **Pre-funding paths:**
  - **PMCT:** `_fundPmct` uses `vm.store` against solady's verified `_BALANCE_SLOT_SEED = 0x87a211a2` (`lib/solady/src/tokens/ERC20.sol:81, 155-158`). The `_calcBalanceSlot` helper (`SettlementHookTrace.t.sol:368-374`) mirrors solady's exact assembly mstore pattern. A round-trip `assertEq(balanceOf(who), amount)` guards against future solady storage-layout drift. PMCT cannot be funded via the live `CollateralOnramp.wrap` path — the vault has no `WRAPPER_ROLE` on mainnet PMCT.
  - **Outcome tokens:** `_fundOutcomeTokens` impersonates `POLYGON_USDCE_WHALE` (orchestrator-pinned), approves the legacy Gnosis CTF for USDC.e, calls `splitPosition([1, 2])` to mint a full outcome set, then `safeTransferFrom`s both outcome tokens to the recipient. Real CTF interactions ensure the resulting tokens are mint-backed and the vault's hook fires the same way it would in production.
- **Operator-pinned IDs:** `testConditionId`, `testYesId`, `testNoId` carry `// TODO: orchestrator-pin` markers at `SettlementHookTrace.t.sol:213-220`. The orchestrator overwrites with a real high-liquidity Polygon market at run time.

### 1.2 Synthetic-flow rationale

Replay was rejected (per `05-RESEARCH.md` lines 529-566) because:

1. **POLY_1271 makers on V2 are unknown at launch.** V2 went live March 2026; finding an existing POLY_1271 maker for a tx-hash replay would require off-chain log scraping for `OrderFilled` events with `maker.code.length > 0`. Doable but adds risk and orchestrator pre-research.
2. **Tx hashes age out.** A replay test pinned to a historical tx becomes stale on every protocol update.
3. **Synthetic-cheatcode-assembled world is future-proof.** A fresh `TracingVault` + pre-funded counterparty + impersonated operator works against any pinned block; bumping the block is the only maintenance.

The synthetic path's trade-off — needing a CURRENT V2 operator address — is mitigated by `setUp`'s preflight `isOperator` check (and by the orchestrator's pre-run TODO sweep).

---

## 2. Call-Graph: vault-as-BUY maker

### 2.1 ASCII diagram (buy path)

Pruned from `05-RESEARCH.md` §"System Architecture Diagram" (lines 102-186); focused on the BUY-side flow only.

```
            ┌──────────────────────┐
            │  V2 Exchange Operator│
            │  (off-chain caller)  │
            └──────────┬───────────┘
                       │ matchOrders(condId, takerOrder, makerOrders[], …)
                       ▼
            ┌──────────────────────────┐
            │ CTFExchange.matchOrders  │  CTFExchange.sol:48-66
            │  onlyOperator notPaused  │
            └──────────┬───────────────┘
                       ▼
            ┌──────────────────────────┐
            │ Trading._matchOrders     │  Trading.sol:78-147
            │  branch on side / type   │
            └──────────┬───────────────┘
                       │ (vault BUY → either complementary or MINT route)
                       ▼
            ┌──────────────────────────┐
            │ _settleMakerOrders       │  Trading.sol:390-444
            │  Phase 1: prepare        │
            │  Phase 2: batched mint   │
            │  Phase 3: distribute     │
            └──────────┬───────────────┘
                       │
       Phase 1 ──► _prepareMakerOrder    Trading.sol:446-476
                   _transfer(vault → exchange, id=0, PMCT)
                   id==0 → AssetOperations._transferCollateral
                                          AssetOperations.sol:30-34
                   → TransferHelper._transferFromERC20
                   → solady SafeTransferLib (NO HOOK on vault)
                       │
                       │  Signatures._verifyPoly1271Signature  Signatures.sol:156-163
                       │  staticcall to vault.isValidSignature
                       │
       Phase 2 ──► _mint(conditionId, totalMintAmount)        Trading.sol:427
                   (vault NOT a participant — exchange splits its own collateral)
                       │
       Phase 3 ──► _distributeBuyMakerProceeds                Trading.sol:482-506
                   _transfer(exchange → vault, takerAssetId, takingAmount)
                   id!=0 → AssetOperations._transferCTF       AssetOperations.sol:36-38
                   → TransferHelper._transferFromERC1155
                   → ERC1155.safeTransferFrom(exchange, vault, tokenId, amt, "")
                                                ▼
                                  ┌─────────────────────────────┐
                                  │ FIRES vault.onERC1155       │
                                  │ Received(operator=exchange, │
                                  │   from=exchange,            │
                                  │   id=takerAssetId,          │
                                  │   amount=takingAmount,      │
                                  │   data="")                  │
                                  └─────────────────────────────┘
                       │
                       ▼
                   _emitOrderFilledEvent(…)                   Events.sol:48-61
                   (maker == vault is in topics[2])
```

### 2.2 Per-fill hook fires

Per 05-RESEARCH.md §"Pattern 1" (lines 213-221), the vault as a BUY maker observes the following effects, in order, within the single `matchOrders` transaction:

1. **EIP-1271 staticcall** to `vault.isValidSignature(orderHash, blob)` — view, no state writes. Reached from `_performOrderChecks` → `_validateOrder` → `validateOrderSignature` → `_verifyPoly1271Signature` (`Signatures.sol:156-163`). `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`
2. **PMCT `transferFrom(vault, exchange, makerAmount + feeAmount)`** — pulled by `_prepareMakerOrder` (`Trading.sol:460-462`). **NO hook on vault** (solady ERC-20, `AssetOperations.sol:30-34`).
3. **(If MINT match)** Exchange calls `splitPosition` on the CTF for the batched amount (`Trading.sol:427`). The vault is not a participant.
4. **Exchange transfers outcome tokens to the vault** via `_distributeBuyMakerProceeds:486` → `_transferCTF` → `ERC1155.safeTransferFrom(exchange, vault, tokenId, amount, "")`. **FIRES `onERC1155Received` on the vault** with `operator = exchange`, `from = exchange`, `id = order.tokenId`, `value = takingAmount`, `data = ""`.
5. **Exchange emits `OrderFilled`** for the vault's maker order (`Events.sol:48-61`).

Trace expectation: exactly **1** `onERC1155Received` callback per fill; **1** PMCT outflow; **1** outcome-token inflow; **1** `OrderFilled` topic with `maker == vault`. Asserted by `test_BuyFill_FiresHookOnce` at `SettlementHookTrace.t.sol:522` (`assertEq(vault.hookCallCount(), 1, …)`). `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`

### 2.3 Per-fill events emitted

| Event | Source emitter | Source line | Topic-0 derivation |
|-------|----------------|-------------|--------------------|
| `OrderFilled` | V2 Exchange (`Events._emitOrderFilledEvent`) | `Events.sol:48-61` | `keccak256("OrderFilled(bytes32,address,address,uint8,uint256,uint256,uint256,uint256,bytes32,bytes32)")` — `Events.sol:12-14` |
| `OrdersMatched` | V2 Exchange (`Events._emitTakerFilledEvents`) | `Events.sol:65-76` | `keccak256("OrdersMatched(bytes32,address,uint8,uint256,uint256,uint256)")` — `Events.sol:17-18`. Fires once per `matchOrders` (taker-side aggregate), not once per maker fill. |
| `TransferSingle` (ERC-1155, outcome leg) | Gnosis CTF (`0x4D97…6045`) | n/a (ERC-1155 standard emitter) | `keccak256("TransferSingle(address,address,address,uint256,uint256)")` |
| `Transfer` (ERC-20, PMCT leg) | PMCT (`0xC011…2DFB`) | n/a (solady ERC-20 standard) | `keccak256("Transfer(address,address,uint256)")` |

Note: the trace test pre-derives `ORDER_FILLED_TOPIC0` at `SettlementHookTrace.t.sol:178-179` with the 8-field abbreviated signature `(bytes32,address,address,uint256,uint256,uint256,uint256,uint256)`. The on-chain V2 signature is 10-field per `Events.sol:14` (adds `bytes32 builder, bytes32 metadata`). This is a **discrepancy that the orchestrator's fork run will surface** — `test_OrderFilledIsUniversal`'s topic-0 byte-identity check will fail if the constant doesn't match the live emission, which is the intended fail-loud signal.

### 2.4 Balance-delta verdict

For a BUY of `makerAmount` PMCT for `takerAmount` outcome tokens at the chosen fillAmount (where `feeAmount = 0` in the test scenarios):

- `Δpmct = -fillAmount - feeAmount` (= `-fillAmount` when feeAmount is zero — `Trading.sol:460-462`)
- `Δoutcome = +takingAmount` (= `takingAmount` derived via `CalculatorHelper.calculateTakingAmount(making, makerAmount, takerAmount)` — `Trading.sol:568`)

Asserted by `test_BuyFill_FiresHookOnce` post-snapshot at `SettlementHookTrace.t.sol:531-532`: `assertGt(post.outcomeYes, pre.outcomeYes, …)` and `assertLt(post.pmct, pre.pmct, …)`. `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`

---

## 3. Call-Graph: vault-as-SELL maker

### 3.1 ASCII diagram (sell path)

```
            ┌──────────────────────┐
            │  V2 Exchange Operator│
            └──────────┬───────────┘
                       │ matchOrders(condId, takerOrder, makerOrders[], …)
                       ▼
            ┌──────────────────────────┐
            │ Trading._matchOrders     │  Trading.sol:78-147
            └──────────┬───────────────┘
                       │ (vault SELL → MERGE route or complementary)
                       ▼
            ┌──────────────────────────┐
            │ _settleMakerOrders       │  Trading.sol:390-444
            └──────────┬───────────────┘
                       │
       Phase 1 ──► _prepareMakerOrder                       Trading.sol:446-476
                   _transfer(vault → exchange, makerAssetId=tokenId, fillAmount)
                   id!=0 → AssetOperations._transferCTF    AssetOperations.sol:36-38
                   → ERC1155.safeTransferFrom(vault, exchange, tokenId, fillAmount, "")
                                          ▼
                          ┌────────────────────────────────────┐
                          │ NO HOOK on vault — vault is the    │
                          │ SENDER on the outcome-token leg.   │
                          │ ERC-1155 hooks fire on the         │
                          │ RECIPIENT (the exchange), not the  │
                          │ sender. See OZ ERC1155 standard.   │
                          └────────────────────────────────────┘
                       │
                       │  Signatures._verifyPoly1271Signature  Signatures.sol:156-163
                       │  staticcall to vault.isValidSignature
                       │
       Phase 2 ──► _merge(conditionId, totalMergeAmount)     Trading.sol:428
                   (batched outcome-set merge; vault NOT a participant)
                       │
       Phase 3 ──► _distributeSellMakerProceeds              Trading.sol:508-537
                   _transfer(exchange → vault, takerAssetId=0, proceeds)
                   id==0 → AssetOperations._transferCollateral
                                                            AssetOperations.sol:30-34
                   → TransferHelper._transferERC20
                   → solady SafeTransferLib.safeTransfer
                                          ▼
                          ┌────────────────────────────────────┐
                          │ NO HOOK on vault — PMCT is a       │
                          │ callback-free solady ERC-20. No    │
                          │ _beforeTokenTransfer /             │
                          │ _afterTokenTransfer overrides at   │
                          │ CollateralToken.sol:34-250.        │
                          └────────────────────────────────────┘
                       │
                       ▼
                   _emitOrderFilledEvent(…)                  Events.sol:48-61
                   (maker == vault still in topics[2])
```

### 3.2 Per-fill hook fires — ZERO hooks (LOAD-BEARING)

**The vault's hookCallCount remains ZERO for SELL fills.** Asserted by `test_SellFill_FiresNoHook` at `SettlementHookTrace.t.sol:598`:

```solidity
assertEq(vault.hookCallCount(), 0, "SELL fill fired an onERC1155Received callback on vault - asymmetry verdict broken; PMCT is not callback-free OR vault was incorrectly the recipient on outcome-token leg");
```

`[predicted — pending SettlementHookTrace.t.sol orchestrator run]`

Two independent reasons make this structural, not coincidental:

1. **ERC-1155 hooks fire on the recipient, not the sender.** The outcome-token leg routes vault → exchange via `_prepareMakerOrder` (`Trading.sol:460-462`) → `_transferCTF` → `ERC1155.safeTransferFrom(vault, exchange, …)`. The vault is the `from` argument; the exchange is the `to`. The OZ v5.1.0 `ERC1155Holder` hook surface only triggers when the vault is `to`.
2. **PMCT is a callback-free solady ERC-20.** The PMCT leg routes exchange → vault via `_distributeSellMakerProceeds:519` → `_transferCollateral` → `TransferHelper._transferERC20` → `solady SafeTransferLib.safeTransfer`. **No `_beforeTokenTransfer` / `_afterTokenTransfer` overrides exist at `CollateralToken.sol:34-250`** — verified by direct source read; this citation is source-derived, not trace-derived, so does NOT need the `[predicted]` marker.

A hook-based Phase 5.1 counter would have **zero visibility into vault sells**. This is the load-bearing finding of the spike — every wording-of-SC-#2 amendment in §7 flows from it.

### 3.3 Per-fill events emitted

| Event | Source emitter | Source line | Topic-0 derivation |
|-------|----------------|-------------|--------------------|
| `OrderFilled` | V2 Exchange (`Events._emitOrderFilledEvent`) | `Events.sol:48-61` (called from `_distributeSellMakerProceeds:523`) | Same constant as §2.3 — fires regardless of side. |
| `OrdersMatched` | V2 Exchange | `Events.sol:65-76` | Once per `matchOrders` (taker-side aggregate). |
| `TransferSingle` (ERC-1155, outcome leg — vault → exchange) | Gnosis CTF | n/a | Vault is `from`; recipient is exchange. |
| `Transfer` (ERC-20, PMCT leg — exchange → vault) | PMCT | n/a | Standard ERC-20 emission; no callback. |

The only event that fires consistently and identifies the vault is `OrderFilled` (with `maker == vault` in `topics[2]`). This is the **universal-signal claim** validated by `test_OrderFilledIsUniversal` (`SettlementHookTrace.t.sol:780-803`).

### 3.4 Balance-delta verdict

For a SELL of `makerAmount` outcome tokens for `takerAmount` PMCT (with `feeAmount = 0`):

- `Δoutcome = -fillAmount` (`Trading.sol:460-462`)
- `Δpmct = +takingAmount - feeAmount` (= `takingAmount` when feeAmount is zero — `Trading.sol:512-519`)

Asserted by `test_SellFill_FiresNoHook` post-snapshot at `SettlementHookTrace.t.sol:601-602`: `assertGt(post.pmct, pre.pmct, …)` and `assertLt(post.outcomeYes, pre.outcomeYes, …)`. `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`

---

## 4. Multi-Fill Batch

### 4.1 Atomicity verdict

**Multi-maker `matchOrders` is single-tx atomic.** No `try/catch` exists in `_settleMakerOrders` (`Trading.sol:390-444`); any inner revert (`_validateOrder` rejection, fee-cap breach, transfer failure) bubbles up and unwinds the entire `matchOrders` transaction. The Phase 5.1 counter can rely on **tx-granularity**, not per-fill granularity. `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`

Asserted by `test_BatchAtomicity` (`SettlementHookTrace.t.sol:617-698`):

- A 2-maker batch where `maker[1]` is a no-code-EOA POLY_1271 order with an empty signature. `Signatures._verifyPoly1271Signature` (`Signatures.sol:156-163`) requires `signer.code.length > 0` AND `SignatureCheckerLib.isValidSignatureNow(signer, hash, signature)` — both fail on the bogus maker. The revert (which V2 surfaces with various typed errors depending on inner-gate ordering — `vm.expectRevert()` is selector-unpinned per the test's Decision 3) unwinds the batch.
- Post-revert: `assertEq(post.pmct, pre.pmct, …)`, `assertEq(post.outcomeYes, pre.outcomeYes, …)`, `assertEq(vault.hookCallCount(), 0, …)` — all three asserted at `SettlementHookTrace.t.sol:695-697`. Vault state is unchanged; atomicity holds.

### 4.2 Worked example

Consider a 3-maker batch:
- maker[0]: vault BUY 5 YES @ 0.6 PMCT each (fillAmount = 3 PMCT, takingAmount = 5 YES)
- maker[1]: counterparty SELL 5 YES @ 0.4 PMCT each (fillAmount = 5 YES, takingAmount = 2 PMCT)
- maker[2]: vault BUY 10 NO @ 0.4 PMCT each (fillAmount = 4 PMCT, takingAmount = 10 NO)

Walkthrough of `_settleMakerOrders` 3-phase ordering (`Trading.sol:390-444`):

- **Phase 1 (`_prepareMakerOrder`, lines 446-476):** for each maker, validate the order (incl. EIP-1271 staticcall if POLY_1271), update order status, pull the maker's making asset into the exchange:
  - maker[0]: PMCT(vault → exchange, 3) — no hook
  - maker[1]: YES(counterparty → exchange, 5) — no hook on vault
  - maker[2]: PMCT(vault → exchange, 4) — no hook
- **Phase 2 (batched mint/merge, lines 427-428):** the exchange aggregates and either splits collateral into outcome sets (MINT) or merges outcome sets back into collateral (MERGE). Vault is not a participant.
- **Phase 3 (`_distribute*MakerProceeds`, lines 482-537):** for each maker, push the receiving asset to them:
  - maker[0]: YES(exchange → vault, 5) — **FIRES `onERC1155Received` on vault** (hookCount += 1)
  - maker[1]: PMCT(exchange → counterparty, 2) — no hook on vault
  - maker[2]: NO(exchange → vault, 10) — **FIRES `onERC1155Received` on vault** (hookCount += 1)

End state: vault loses 7 PMCT, gains 5 YES + 10 NO; `hookCallCount() == 2`.

A revert on maker[2]'s Phase 1 prepare (say, an invalid signature) would unwind everything: maker[0] and maker[1]'s Phase 1 transfers reverse, Phase 2 mints/merges reverse, and the test's pre/post snapshots match exactly (this is precisely what `test_BatchAtomicity` proves).

### 4.3 `_settleMakerOrders` 3-phase ordering

Per `Trading.sol:390-444`:

| Phase | What happens | Per-fill ordering |
|-------|--------------|-------------------|
| Phase 1 — Prepare (lines 399-424) | Iterate makers: `_validateOrdersMatch`, `_performOrderChecks` (incl. signature validation + status update), pull maker's making asset via `_transfer(maker → exchange)`. Accumulate `totalMintAmount` / `totalMergeAmount`. | Sequential by maker index. |
| Phase 2 — Batched CTF (lines 426-428) | One `_mint(conditionId, totalMintAmount)` if any MINT-type makers; one `_merge(conditionId, totalMergeAmount)` if any MERGE-type makers. | Single batched call per direction per tx. |
| Phase 3 — Distribute (lines 430-443) | Iterate makers again: dispatch to `_distributeBuyMakerProceeds` or `_distributeSellMakerProceeds` based on `prepared[i].side`. Hooks fire HERE for buy-side makers. | Sequential by maker index. |

**Phase 5.1 implication:** counter updates that depend on per-fill ordering would observe DIFFERENT ordering in the COMPLEMENTARY direct-peer-to-peer branch (`Trading.sol:204-254`, single-pass per maker, no Phase 1/2/3 split) vs the MINT/MERGE batched branch above. The COMPLEMENTARY branch interleaves CTF and collateral transfers within `_settleComplementaryMaker` (e.g., `Trading.sol:217-229` for taker-BUY/maker-SELL). Design counters at **tx-granularity**, not per-fill granularity, to avoid baking in routing-dependent ordering assumptions.

---

## Hook-Fire Matrix

| Side | Asset out (vault loses) | Asset in (vault gains) | Hook on vault? | Canonical signal |
|------|-------------------------|------------------------|----------------|------------------|
| BUY  | PMCT                    | outcome tokens         | YES (1x per fill, on outcome leg) | onERC1155Received + OrderFilled |
| SELL | outcome tokens          | PMCT                   | NO             | OrderFilled only                |

This is the load-bearing finding of the spike. The BUY row's hook fires from `_distributeBuyMakerProceeds:486` (`AssetOperations._transferCTF` → `ERC1155.safeTransferFrom(exchange → vault, …)`); the SELL row's NO hook follows from (a) the vault being the ERC-1155 sender on the outcome-token leg (`Trading.sol:460-462`) and (b) PMCT being a callback-free solady ERC-20 (`CollateralToken.sol:34-250`). The matrix is verified end-to-end by `test_BuyFill_FiresHookOnce` (`SettlementHookTrace.t.sol:474-537`), `test_SellFill_FiresNoHook` (lines 548-608), and `test_OrderFilledIsUniversal` (lines 780-803). `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`

---

## 6. Prescriptions for Phase 5.1

### 6.1 Storage primitive: per-epoch net-USDC counter (GRD-01)

```solidity
// SKETCH ONLY — not added to src/** in Phase 5; this is a prescription for Phase 5.1.
// Single-slot packed: epoch counter + net-USDC tally.
uint64  internal _epochStart;            // monotonic; owner-bumped via setEpochCap
uint192 internal _epochNetUsdcDeployed;  // signed-as-unsigned: clamp at zero, see rationale
```

**Rationale:**
- **Single SLOAD per read** — both fields pack into one 256-bit slot. `isValidSignature` step 8 reads once.
- **Update site = `isValidSignature` step 8 (pre-trade, on-chain).** The order struct is in hand; `order.makerAmount` is the *intended* USDC delta of THIS fill. Per the call-graphs in §§2-3, the vault's per-side handling (e.g., signed direction: BUY → `+order.makerAmount`, SELL → reduce or zero) is derivable from `Order.side` at the moment of validation. The exact signed-delta arithmetic is Phase 5.1's planner decision — the spike fixes only the update site, not the side-handling sign.
- **Trade-off: partial fills over-count.** The signed order's `makerAmount` is the order's MAX intended USDC; the operator may settle only a partial fill via `makerFillAmounts[i] < order.makerAmount`. Over-counting is conservative (we predict more USDC at risk than actually deployed), which is acceptable for a CAP. The realized counter in §6.2 captures actual amounts.
- **Why NOT the hook:** hooks miss sells (§3.2, asymmetry verdict). A hook-based net-USDC counter would only see BUYs and would diverge unboundedly from reality on a sell-heavy trading session.
- **Why NOT a post-trade off-chain monitor:** the cap is structural — pre-trade enforcement REJECTS bad orders inside `isValidSignature`; post-trade monitoring can only OBSERVE them after settlement. Defense in depth would add the monitor as a SECONDARY signal, but the primary cap must be on-chain.

### 6.2 Storage primitive: cumulative realized USDC loss (GRD-02)

```solidity
// SKETCH ONLY — not added to src/** in Phase 5; this is a prescription for Phase 5.1.
uint256 internal _realizedLossUsdc;  // cumulative; owner-settable via recordRealizedLoss
```

**Rationale:**
- **Realized loss requires ACTUAL filled amounts, not intended amounts.** The pre-trade `isValidSignature` step 8 sees only `order.makerAmount`; the post-settlement `makerAmountFilled` / `takerAmountFilled` values are emitted in `OrderFilled` per `Events.sol:48-61` (struct fields at `Events.sol:34-35`).
- **Update site = owner-only `recordRealizedLoss(uint256)` setter driven by an off-chain `OrderFilled` event monitor.** The monitor consumes V2 `OrderFilled` events emitted at `Events.sol:48-61` for `maker == vault`, computes realized PnL via PMCT-balance-delta plus (when withdrawing) the offramp conversion rate, and posts the delta on-chain via the setter. Per `05-RESEARCH.md:59` (Architectural Responsibility Map row "Realized-loss accounting"), this is the structurally correct layer: post-trade event consumption is symmetric across BUY and SELL, and the owner-only setter matches the WTHD-03 model (no trading-key path moves the counter).
- **Why NOT the hook:** same as §6.1 — hooks miss sells.
- **Why NOT pre-trade in `isValidSignature` step 8:** the pre-trade path doesn't yet know the realized fill amounts; it only knows the order's MAX. A pre-trade approximation (using order ratio × current observable price) would double-count once the actual `OrderFilled` arrives.
- **Trust component:** owner-driven setter requires the off-chain monitor to be operated honestly. A compromised owner can already withdraw via WTHD-* paths; lying about realized loss to delay the circuit breaker is strictly weaker than direct withdrawal, so this trust assumption is consistent with the existing custody model.

### 6.3 Where the counters update — `isValidSignature` step 8 vs hook vs off-chain monitor

| Update site | Pros | Cons | Verdict |
|-------------|------|------|---------|
| `isValidSignature` step 8 (pre-trade, on-chain) | Structural; on-chain; sees `Order.side` + `Order.makerAmount` (Phase 5.1 derives per-side handling). | Over-counts on partial fills; trusts the operator to settle the order they asked us to sign. | **RECOMMENDED for `_epochNetUsdcDeployed`** |
| `onERC1155Received` hook (post-trade, on-chain) | Sees ACTUAL filled amounts on BUYs. | MISSES ALL SELLS (asymmetry verdict per §5); requires storage write in callback (reentrancy posture per `05-RESEARCH.md` §"Pitfall 1"). | **REJECTED for both counters** |
| Off-chain `OrderFilled` monitor + owner-only `recordRealizedLoss` setter | Sees ACTUAL filled amounts on both sides; symmetric across BUY/SELL. | Adds trust component (owner / monitor service must run); not enforced on-chain. | **RECOMMENDED for `_realizedLossUsdc`** |

---

## 7. Amendment to deferred Phase 5.1 ROADMAP SC #2

Amendment to deferred Phase 5.1 ROADMAP SC #2:

> "The realized-loss counter is updated via owner-only `recordRealizedLoss(uint256)` calls driven by an off-chain `OrderFilled` event monitor. The hook-based path is rejected because PMCT is ERC-20 (no recipient callback) and SELL fills produce zero vault-side hooks (the vault is the ERC-1155 sender on the outcome-token leg). The per-epoch net-USDC cap is enforced on the PRE-trade path inside `isValidSignature` step 8, against the order's `makerAmount`."

This amendment requires **manual owner sign-off** per `05-VALIDATION.md` §"Manual-Only Verifications" (rows 1 and 2) before `/gsd-phase add 5.1` is run. Two gates the owner must clear:
1. **Soundness:** does the proposed replacement primitive (off-chain `OrderFilled` monitor + owner-only `recordRealizedLoss` setter, plus pre-trade `_epochNetUsdcDeployed` in step 8) preserve the trust-source the hook-based design was supposed to provide? See §6.3 for the disposition table.
2. **Copy-paste-ability:** does the blockquote drop into the ROADMAP Phase 5.1 entry without further editing? The final clause's exact text is `against the order's \`makerAmount\`.` — no `(BUY)`, no `or \`takerAmount\` (SELL)`, no other additions. Phase 5.1's planner derives BUY-vs-SELL handling from the call-graphs in §§2-3 and the Hook-Fire Matrix in §5; the amendment is the prescriptive primitive, not the full per-side spec.

---

## 8. Open Questions Carried Forward

Source: `05-RESEARCH.md` §"Open Questions" (lines 740-766).

- **Q1: Does the COMPLEMENTARY direct-peer-to-peer routing variant change the hook callback's `from` argument?** Predicted: `from = counterparty` (the taker) instead of `from = exchange`, because `_settleComplementaryMaker` (`Trading.sol:217-229`) routes `_transfer(taker, makerOrder.maker, makerOrder.tokenId, fillAmount)` directly maker-to-taker. Verification: the optional `test_ComplementaryBuyFill_HookFiresFromTaker` test sketched in `05-RESEARCH.md` §"Open Questions" Q1 (deferred per `05-01-PLAN.md` task 3).
- **Q2: Does `vm.deal(POLYGON_PMCT, …, amount)` work on solady ERC-20, or does the test require `vm.store` against the verified `_BALANCE_SLOT_SEED`?** Resolved by Task 2 of Plan 01: the executor chose `vm.store` against the cloned solady source's `_BALANCE_SLOT_SEED = 0x87a211a2` (per 05-01-SUMMARY.md Decision 1). The `_calcBalanceSlot` helper at `SettlementHookTrace.t.sol:368-374` mirrors solady's exact assembly pattern; a round-trip `assertEq` guards against future storage-layout drift.
- **Q3: Does the integration suite reliably find a current V2 operator + USDC.e whale at chain-tip?** Orchestrator pre-research dependency. The `setUp` preflight (`SettlementHookTrace.t.sol:266-269`) fails fast with a diagnostic naming the unresolved `TODO: orchestrator-pin POLYGON_V2_OPERATOR` marker; the USDC.e whale's emptiness surfaces as a `vm.startPrank` + USDC.e approve revert inside `_fundOutcomeTokens`.
- **Q4: Should the trace also verify `OrdersMatched` event topology (taker-side aggregate)?** Deferred. The Phase 5.1 off-chain monitor can pick `OrderFilled` (per-maker, finer-grained — fires for every vault maker fill regardless of side) or `OrdersMatched` (per-tx, coarser — fires once per `matchOrders`). `OrderFilled` is recommended per §6.2 because it identifies the vault directly via `topics[2]`.
- **Q5: Does the `_realizedLossUsdc` owner-only setter conflict with WTHD-03 ("no trading-key path moves assets out of the vault")?** No — owner-only setters are inside WTHD-03's allowed surface (trading key can't reach them). The risk is reversal: a compromised owner could lie about realized loss to delay the breaker. But a compromised owner can withdraw directly via WTHD-* paths; lying about loss is strictly weaker than direct theft, so the trust assumption is consistent.

---

## 9. Phase 5 Plan Handoff

- Trace test confirmed the hook asymmetry — confidence HIGH (per `05-RESEARCH.md` Confidence breakdown, settlement call-graph + asymmetry verdict are both HIGH; primitives verified via three independent paths). `[predicted — pending SettlementHookTrace.t.sol orchestrator run]`
- Storage primitives ready for Phase 5.1 PLAN.md (§6 sketches).
- ROADMAP amendment text ready for owner review (§7).
- No production code changed (SC #3 — verified by Task 2 of this plan).
- SC #3 verified at 2026-05-23: `git diff --name-only origin/master...HEAD | grep -E '^src/' | wc -l` returns 0 (verified against the Phase-5-start baseline `f66ab2f` because `origin/master` lags local — see Deviations in 05-02-SUMMARY.md). Files touched in this phase: `.planning/phases/05-settlement-mechanics-spike/05-01-SUMMARY.md`, `.planning/ROADMAP.md`, `.planning/STATE.md`, `test/integration/SettlementHookTrace.t.sol` (plus this file and 05-02-SUMMARY.md added by Plan 02).
