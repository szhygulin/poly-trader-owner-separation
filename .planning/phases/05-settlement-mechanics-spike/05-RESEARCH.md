# Phase 5: Settlement-Mechanics Spike — Research

**Researched:** 2026-05-23
**Domain:** V2 CTFExchange `matchOrders` settlement call-graph, ERC-1155 receiver-hook reachability on the vault, Foundry fork-trace primitives.
**Confidence:** HIGH for the call-graph (every claim is line-cited against the cloned V2 source); MEDIUM for the recommended trace-recording primitive (fork test is not runnable in subagent context, so the chosen primitives are validated by cheatcode signature + an analogous offline pattern); HIGH for the hook-asymmetry verdict and the SC #2 amendment.

## Summary

V2 `matchOrders` is a single-tx, multi-inner-call settlement primitive. From a maker's POV the call graph splits cleanly along (a) **side** (BUY vs SELL) and (b) **match type** (COMPLEMENTARY direct-peer-to-peer vs MINT/MERGE routed-through-exchange). The vault, as a POLY_1271 maker, sees three classes of inbound effect: an EIP-1271 `staticcall` to `isValidSignature` (pre-settlement, view), zero-or-one `onERC1155Received` callback (only on a BUY fill, only on the outcome-tokens leg), and a silent PMCT `transferFrom` that pulls the vault's ERC-20 allowance (no callback). Crucially: **a vault sell-side fill produces ZERO post-validation callbacks on the vault** — the vault is the sender on the outcome-token leg (no hook on sender) and the recipient on the PMCT leg (PMCT is a vanilla solady ERC-20, no recipient hooks). This confirms the hook-asymmetry premise gating Phase 5.1 and forces an amendment to its SC #2.

The trace test must therefore (a) not rely on hook callbacks to observe sell-side activity, (b) cover both sides of the asymmetry, and (c) record balance-delta and event-emission deltas instead of (or in addition to) callback counts. The cheapest correct primitive is `vm.recordLogs()` paired with per-asset balance snapshots; a vault-side instrumented `ERC1155Holder` override is a useful **complementary** signal but cannot substitute (it sees only buys).

**Primary recommendation:** Synthetic-flow fork test at Polygon chain tip — fund a fresh vault with PMCT (via `vm.deal` + onramp impersonation, or direct `vm.store` writes to PMCT's solady balance slot) and an EOA counterparty with the opposite asset, then `vm.prank(<known V2 operator>)` to call `matchOrders` and record both `OrderFilled` + per-asset balance deltas. Pair with a vault-side instrumented `onERC1155Received` override that pushes hook arguments to a public array. Avoid the historical-replay path: V2 went live in March 2026 and pinning a known POLY_1271 maker + reproducing the operator's exact `matchFillAmounts` is materially harder than synthesizing the flow.

## User Constraints

No `05-CONTEXT.md` exists at research time. This phase was created via a SPIDR Spike-axis split from the original "Loss Guardrails" phase. Constraints derive from the parent CLAUDE.md and the upstream Phase 4 V2-DELTA / VERIFICATION outputs:

### Locked Decisions (carried from earlier phases)

- **V2 Exchange target:** `0xE111180000d2663C0091e4f400237545B87B996B` (NOT NegRisk `0xe222…0F59`, NOT V1 `0x4bFb…982E`).
- **Trading collateral:** PMCT (`0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB`) — ERC-20, solady-based, no recipient hooks. The vault holds and approves PMCT to the Exchange.
- **CLOB invalidation primitive:** V2 has no `cancelOrder` / `cancelOrders` / `incrementNonce`. The vault uses asymmetric `pauseUserOnExchange` (trading-key-or-owner) / `unpauseUserOnExchange` (owner-only).
- **Vault custody surface unchanged in Phase 5:** the spike adds NO production state machinery. All new code lives under `test/integration/` or in planning docs.
- **Subagent network policy:** subagents cannot run fork tests. The plan must put the trace under `test/integration/` and the orchestrator runs `FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL"`.
- **Solidity / EVM:** vault stays on `pragma 0.8.24` and Paris EVM in `[profile.default]`. The `[profile.integration]` config flips `evm_version = "cancun"` for V2 fork compatibility (confirmed in `foundry.toml:37-40` and in commit `3199431`).

### Claude's Discretion (research recommends; planner locks)

1. Replay-vs-synthetic strategy for the trace fork test (Step 2.6 / §5 below).
2. Trace recording primitive: `vm.recordLogs` vs instrumented hook override vs `vm.expectCall` chains.
3. Scope: matchOrders only, OR also re-trace adapter-routed split/merge/redeem (already exercised in Phase 4 Wave B unit tests against the mock adapter — not yet against the live mainnet adapter).
4. Output format for `05-SPIKE-NOTES.md`: decision matrix vs prose; concrete storage-shape sketches for the two counters.

### Deferred Ideas (OUT OF SCOPE for this phase)

- Implementation of CLOB-03 (price band), GRD-01..04 (epoch cap, realized-loss counter, owner-config, breaker reset) — those land in the deferred **Phase 5.1**, gated on this spike's findings.
- Any change to `isValidSignature` step 8 (the documented Phase-5 insertion point at `src/PolymarketVault.sol:1061`).
- Off-chain monitoring of `OrderFilled` events for the fee-cap defence regression (carried as a Phase-7 audit-prep concern per `04-V2-RETROFIT-WAVE-C-SUMMARY.md` Threat Flags).

## Phase Requirements

This phase has **no requirement IDs** — it is a pure research / decision phase. CLOB-03 and GRD-01..04 are pending against Phase 5.1 per `.planning/REQUIREMENTS.md:127-131`. This RESEARCH.md's downstream consumer is the Phase 5 planner, which will produce a PLAN.md that delivers:

1. A `test/integration/SettlementHookTrace.t.sol` Foundry fork test.
2. A `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md` decision document.

## Architectural Responsibility Map

Phase 5 is a research spike — there is no new production tier. The map below identifies WHERE the observed behaviour lives so the SPIKE-NOTES prescription targets the right layer.

| Capability | Primary Tier | Secondary Tier | Rationale |
|------------|-------------|----------------|-----------|
| EIP-1271 staticcall to vault | Vault (Solidity, on-chain) | Exchange (caller) | Already implemented; Phase 5.1 will add step-8 guardrails here. |
| ERC-1155 inbound receiver hook (`onERC1155Received`) | Vault (OZ `ERC1155Holder` base) | Conditional Tokens (the actual ERC-1155, fires the hook) | Fires only on **inbound** outcome-token transfers — i.e., only when the vault is buying. |
| PMCT inbound transfer | Vault (passive recipient) | Exchange (calls `transferFrom`) | NO callback fires on the vault — PMCT is a solady `ERC20` without ERC777-style receiver hooks. The vault sees this leg only as a storage delta. |
| PMCT outbound transfer (vault as maker buying) | Exchange (consumes vault's `forceApprove` allowance) | Vault (PMCT-balance source) | NO callback fires on the vault — `transferFrom` from an EOA-or-contract recipient with allowance set is silent. |
| `OrderFilled` event emission | Exchange | n/a | The only **load-bearing on-chain signal of vault-side trading activity that is reliably observable** across both sides — it fires once per maker fill plus once per taker order. This is the **canonical signal for the Phase 5.1 counters**. |
| Realized-loss accounting | Off-chain monitor OR `isValidSignature` step 8 | Vault storage | The vault's `isValidSignature` runs before settlement and has the order struct in hand — it can compute the *intended* net-USDC delta of the current fill. Post-settlement event-based accounting is **independent** and more correct (it sees actual amounts after partial fills); the trade-off is event-monitoring requires an off-chain agent or a separate on-chain consumer. |

## Standard Stack

Phase 5 adds no new production dependencies — it is research only. The trace test uses primitives already in the repo's installed-and-pinned toolchain:

### Core (already installed — do NOT reinstall)

| Library | Version | Purpose | Why Standard |
|---------|---------|---------|--------------|
| `forge-std` | v1.16.1 (`lib/forge-std`) | `Test`, `Vm` cheatcodes — `recordLogs`, `getRecordedLogs`, `expectCall`, `prank`, `createSelectFork`, `deal`, `store`, `etch` | Project-pinned per `CLAUDE.md` Build/Test section. `vm.recordLogs()` at `lib/forge-std/src/Vm.sol:741`, `getRecordedLogs()` at `:707` returning `Log[]` (struct defined `:83`). `vm.expectCall` family at `:2373-2388`. [VERIFIED: cloned source grep] |
| Forge fork EVM | cancun (`[profile.integration]`) | V2 Exchange compiled with `pragma 0.8.34` emits MCOPY (Cancun); fork must honor it | Already configured in `foundry.toml:37-40`. Surgical fix `3199431` from Phase 4 Wave-C closeout. [VERIFIED: `foundry.toml`] |
| OZ `ERC1155Holder` | v5.1.0 | Base receiver of `onERC1155Received` / `onERC1155BatchReceived`. The vault inherits this | `PolymarketVault.sol:33` imports it. The trace test will subclass / override or wrap to record hook arguments. [VERIFIED: vault source] |

### Supporting (test-only helpers)

| Library | Version | Purpose | When to Use |
|---------|---------|---------|-------------|
| `forge-std/Test.sol` `Log` struct | v1.16.1 | Decoded event topic[0..3] + data; consumed from `vm.getRecordedLogs()` | Primary recording primitive — sees ALL events emitted during a tx regardless of contract source. [VERIFIED: `lib/forge-std/src/Vm.sol:83`] |
| `vm.prank(address operator)` | v1.16.1 | Impersonate a known V2 Exchange operator to call `matchOrders` from the test | Operator is `onlyOperator`-gated. Use `addOperator` admin path is impractical (would require `vm.prank(admin)` on an unknown current admin); impersonating an existing operator is cheaper. [VERIFIED: Auth gate at `CTFExchange.sol:48,56`] |
| `vm.deal` / `vm.store` | v1.16.1 | Inject PMCT and outcome-token balances into the vault and counterparty without going through the live onramp | The onramp is `onlyValidAsset` + `onlyRoles(WRAPPER_ROLE)`-gated — the vault must hold WRAPPER_ROLE, which it does NOT have at mainnet. `vm.store` against PMCT's solady balance slot is the canonical fork-test pattern. [CITED: solady ERC20 storage layout] |

### Alternatives Considered

| Instead of | Could Use | Tradeoff |
|------------|-----------|----------|
| `vm.recordLogs()` | `vm.expectEmit(true, true, true, true)` per-event assertion chain | `expectEmit` requires committing to event count + ordering **before** the call; `recordLogs` records everything and the test parses post-hoc. The latter is correct for a discovery spike — we don't yet know the exact ordering of `OrderFilled` / `OrdersMatched` / `FeeCharged` / `TransferSingle` / `Transfer` events the multi-fill batch emits. |
| Instrumented `ERC1155Holder` override | Plain `ERC1155Holder` + `vm.recordLogs()` | Override gives **callback-arity** ground truth (proves the hook fired, with the exact `from`/`to`/`id`/`amount` arguments). It's the canonical way to disprove the asymmetry — if a sell-side fill silently invokes a hook nobody anticipated, the override catches it. **Recommend BOTH** as belt-and-braces; the override is the load-bearing assertion for the asymmetry verdict. |
| Synthetic flow (recommended) | Historical replay against a known V2 mainnet maker + the operator's exact `matchFillAmounts` | Replay needs (a) a known POLY_1271 maker address on V2, (b) a recent `matchOrders` tx hash, (c) `vm.rollFork(block - 1)` and re-execute by impersonating the operator. The dependency on "find a known V2 POLY_1271 maker" — V2 launched March 2026 and the protocol-wide POLY_1271 maker count is unknown — is a blocker. The synthetic path uses cheatcodes to assemble the world we want. |
| `vm.rollFork(blockNumber)` + tx replay | Chain-tip synthetic | Replay reproduces fee receivers, current operators, current admin — fewer assumptions. But the test would need a hand-picked tx hash, which ages out as V2 evolves. Chain-tip synthetic is more future-proof. |

**Installation:** None — every component is already pinned in `lib/` per `CLAUDE.md`. Subagent must NOT run `forge install` or `forge update`.

## Package Legitimacy Audit

**Not applicable.** Phase 5 installs no external packages. Every dependency is pre-pinned in `lib/` and verified by upstream Phase 1-4 plans. The slopcheck gate fires only on phases that add `forge install` / package-manager calls, and this phase has none.

## Architecture Patterns

### System Architecture Diagram — V2 matchOrders settlement, vault as POLY_1271 maker

The diagram tracks BOTH sides (BUY-side and SELL-side fills) because the vault sees them asymmetrically. Source citations against `/tmp/poly-research/ctf-exchange-v2/src/` — every numbered branch is line-cited in the Component Responsibilities table below.

```
                                  ┌──────────────────────┐
                                  │  V2 Exchange Operator│
                                  │  (off-chain caller)  │
                                  └──────────┬───────────┘
                                             │ matchOrders(condId, takerOrder, makerOrders[],
                                             │   takerFillAmount, makerFillAmounts[],
                                             │   takerFeeAmount, makerFeeAmounts[])
                                             ▼
                                  ┌──────────────────────┐
                                  │ CTFExchange.sol:48-66│  (V2: 0xE111…996B)
                                  │  onlyOperator       │
                                  │  notPaused          │
                                  └──────────┬───────────┘
                                             │
                                             ▼
                                  ┌──────────────────────┐
                                  │ Trading._matchOrders │  Trading.sol:78
                                  │ branches on match    │
                                  │ type + side          │
                                  └──┬───────────────┬───┘
                                     │               │
              All COMPLEMENTARY ? ◄──┤               ├──► Non-COMPLEMENTARY: MINT or MERGE
                                     │               │
                                     ▼               ▼
                       ┌─────────────────────┐  ┌─────────────────────────┐
                       │ _settleComplementary│  │ _matchBuyOrders (BUY)   │
                       │  Trading.sol:151    │  │   OR fallthrough (SELL) │
                       │ (direct peer-peer)  │  │   Trading.sol:300/106   │
                       └──────────┬──────────┘  └────────────┬────────────┘
                                  │                          │
                                  ▼                          ▼
                       ┌──────────────────────┐   ┌──────────────────────┐
                       │ _settleComplementary │   │ _settleMakerOrders   │
                       │   Maker (per maker)  │   │   (batched)          │
                       │   Trading.sol:204    │   │   Trading.sol:390    │
                       └──────────┬───────────┘   └────────────┬─────────┘
                                  │                            │
                                  │                            │ Phase 1: prepare
                                  │                            │   - validate sig (incl. EIP-1271 staticcall)
                                  │                            │   - pull maker assets via _prepareMakerOrder
                                  │                            │ Phase 2: batched _mint / _merge on CTF
                                  │                            │   (only when mixed sides → MINT/MERGE)
                                  │                            │ Phase 3: distribute proceeds per maker
                                  │                            │
                                  │                            ▼
                                  │                 ┌──────────────────────┐
                                  │                 │ _distributeBuy/Sell  │
                                  │                 │ MakerProceeds        │
                                  │                 │ Trading.sol:482/508  │
                                  │                 └──────────┬───────────┘
                                  ▼                            │
                       ┌──────────────────────────┐            │
                       │ POLY_1271 validation     │ ◄──────────┘
                       │ Signatures.sol:156-163   │  (called inside _validateOrder,
                       │ staticcall to vault.     │   reached via _performOrderChecks
                       │ isValidSignature()       │   in Trading.sol:548-561)
                       └──────────┬───────────────┘
                                  │ returns 0x1626ba7e if every gate passes
                                  ▼
                       ┌──────────────────────────┐
                       │ AssetOperations          │
                       │  _transfer(from, to,     │  AssetOperations.sol:25
                       │            id, value)    │
                       │  branches on id == 0     │
                       └──────────┬───────────────┘
                                  │
                ┌─────────────────┴─────────────────┐
                │                                   │
                ▼                                   ▼
   ┌──────────────────────┐               ┌──────────────────────┐
   │ _transferCollateral  │               │ _transferCTF         │
   │ AssetOperations.sol  │               │ AssetOperations.sol  │
   │ :30-34               │               │ :36-38               │
   │ TransferHelper       │               │ TransferHelper       │
   │ _transferERC20 / FromERC20           │ _transferFromERC1155 │
   │ TransferHelper.sol   │               │ TransferHelper.sol   │
   │ :14-25               │               │ :33-35               │
   │ → solady             │               │ → solady             │
   │   SafeTransferLib    │               │   ERC1155.safeXfer   │
   │                      │               │     From             │
   │ NO RECIPIENT HOOK    │               │ FIRES onERC1155      │
   │ (PMCT is plain ERC20)│               │ Received ON RECIPIENT│
   └──────────────────────┘               └──────────────────────┘
```

The **vault as maker**: appears at exactly the points the diagram marks `maker` or — when the from/to argument routes the call through the vault — fires a callback on the vault. The Component Responsibilities table below enumerates each side's hook fan-out.

### Component Responsibilities

| Component | Source path:line | Responsibility |
|-----------|------------------|----------------|
| `CTFExchange.matchOrders` | `src/exchange/CTFExchange.sol:48-66` | External entry; `onlyOperator notPaused`; forwards to `Trading._matchOrders`. |
| `Trading._matchOrders` | `src/exchange/mixins/Trading.sol:78-147` | Branches on (all-complementary?) → `_settleComplementary`, else (taker is BUY?) → `_matchBuyOrders`, else SELL-taker direct path. |
| `Trading._settleComplementary` | `src/exchange/mixins/Trading.sol:151-199` | Direct peer-to-peer settlement. Iterates makers via `_settleComplementaryMaker`. |
| `Trading._settleComplementaryMaker` | `src/exchange/mixins/Trading.sol:204-254` | Per-maker complementary settlement. **Buy-side maker (line 217-229)**: CTF maker→taker (no hook on maker), Collateral taker→maker (no hook). **Sell-side maker (line 230-238)**: CTF taker→maker (fires `onERC1155Received` on MAKER if maker is a contract), Collateral maker→exchange (no hook). Emits `OrderFilled` event for the maker. |
| `Trading._settleMakerOrders` | `src/exchange/mixins/Trading.sol:390-444` | Non-complementary 3-phase: validate+pull → batched mint/merge → distribute. Used when match is MINT/MERGE (both sides agree on direction, exchange mints or merges complete sets to balance). |
| `Trading._prepareMakerOrder` | `src/exchange/mixins/Trading.sol:446-476` | Pulls the maker's *making* asset into the exchange. **For BUY maker (line 460-462): pulls PMCT + feeAmount FROM maker (no hook on vault)**. For SELL maker (line 460-462): pulls outcome tokens from maker (no hook on maker — maker is the *sender*). |
| `Trading._distributeBuyMakerProceeds` | `src/exchange/mixins/Trading.sol:482-506` | After CTF mint, pushes outcome tokens TO the buy-side maker. **FIRES `onERC1155Received` on the buy-side maker (line 486)**. |
| `Trading._distributeSellMakerProceeds` | `src/exchange/mixins/Trading.sol:508-537` | After CTF merge, pushes collateral (PMCT) TO the sell-side maker. **NO hook on maker (line 519) — PMCT is plain ERC20**. |
| `AssetOperations._transfer` | `src/exchange/mixins/AssetOperations.sol:25-28` | Dispatches on `id`: `0` → `_transferCollateral` (PMCT), non-zero → `_transferCTF` (outcome tokens). |
| `AssetOperations._transferCollateral` | `src/exchange/mixins/AssetOperations.sol:30-34` | Solady `SafeTransferLib.safeTransfer` (if `from == address(this)`) or `safeTransferFrom`. **No recipient hook fires.** |
| `AssetOperations._transferCTF` | `src/exchange/mixins/AssetOperations.sol:36-38` | Solady `ERC1155.safeTransferFrom`. **Fires `onERC1155Received` on the recipient if the recipient is a contract.** |
| `CollateralToken` (PMCT) | `src/collateral/CollateralToken.sol:34-250` | Solady `ERC20` + `OwnableRoles` + `UUPSUpgradeable` + `Initializable`. **No `_beforeTokenTransfer` / `_afterTokenTransfer` overrides** and **no callback dispatch on transfer** — solady `ERC20.transfer/transferFrom` is callback-free per the solady library contract. |
| `Signatures._verifyPoly1271Signature` | `src/exchange/mixins/Signatures.sol:156-163` | Called from `_isValidSignature` (line 81-83). **Staticcall**s `vault.isValidSignature(orderHash, signature)`. The vault's `PolymarketVault.isValidSignature` 9-step view runs here; rejection returns `bytes4(0)` from the vault and surfaces as `InvalidSignature()` from the Exchange (line 53). |
| `Events._emitOrderFilledEvent` | `src/exchange/mixins/Events.sol:48-61` | Emits `OrderFilled(orderHash, maker, taker, side, tokenId, makerAmountFilled, takerAmountFilled, fee, builder, metadata)` per inner fill. **This is the load-bearing observable for both sides** because it fires regardless of side. |

### Pattern 1: Buy-side maker fill (vault is BUY maker)

**What:** The vault places a BUY order for outcome tokens, paying PMCT.

**Vault-observable effects (in order, single transaction):**

1. EIP-1271 **staticcall** to `vault.isValidSignature(orderHash, blob)` — view, no state writes. Reached from `_validateOrder` → `validateOrderSignature` → `_verifyPoly1271Signature` (`Signatures.sol:156-163`).
2. PMCT `transferFrom(vault, exchange, makerAmount + feeAmount)` — pulled by `_prepareMakerOrder` (`Trading.sol:460-462`). **NO hook on vault** (solady ERC20).
3. (If MINT/MERGE match type) Exchange calls `splitPosition` or `mergePositions` on the CTF for the batched amount. The vault is NOT a participant in this inner CTF call.
4. Exchange transfers outcome tokens to the vault via `_distributeBuyMakerProceeds` (`Trading.sol:486`) → `_transfer(address(this), p.maker, p.takerAssetId, p.takingAmount)` → `_transferCTF` → `ERC1155(ctf).safeTransferFrom(exchange, vault, tokenId, amount, "")`. **FIRES `onERC1155Received` on the vault** with: `operator=exchange`, `from=exchange`, `id=order.tokenId`, `value=takingAmount`, `data=""`.
5. Exchange emits `OrderFilled` for the vault's maker order (`Events.sol:48-61`).

**Trace expectation:** exactly 1 `onERC1155Received` callback per fill; 1 PMCT outflow; 1 outcome-token inflow; 1 `OrderFilled` topic with `maker == vault`.

```solidity
// Source: AssetOperations.sol:25-38
function _transfer(address from, address to, uint256 id, uint256 value) internal override {
    if (id == 0) return _transferCollateral(from, to, value);  // PMCT — no hook
    return _transferCTF(from, to, id, value);                  // outcome tokens — fires hook on `to`
}
```

### Pattern 2: Sell-side maker fill (vault is SELL maker) — THE ASYMMETRY

**What:** The vault places a SELL order for outcome tokens, receiving PMCT.

**Vault-observable effects (in order, single transaction):**

1. EIP-1271 **staticcall** to `vault.isValidSignature(orderHash, blob)` — same as buy.
2. CTF `safeTransferFrom(vault, exchange, tokenId, fillAmount, "")` — pulled by `_prepareMakerOrder` (`Trading.sol:460-462`). **NO hook on vault** — vault is the *sender* on this ERC-1155 transfer. (Hooks fire on the recipient, not the sender; per the OZ `ERC1155` standard.)
3. (If MINT/MERGE match type) Exchange calls `splitPosition` or `mergePositions` on the CTF. Vault is NOT a participant.
4. Exchange transfers PMCT to the vault via `_distributeSellMakerProceeds` (`Trading.sol:519`) → `_transferCollateral(address(this), p.maker, p.takingAmount - feeAmount)` → solady `safeTransfer(pmct, vault, amount)`. **NO hook on vault** — PMCT has no ERC-20 recipient callback.
5. Exchange emits `OrderFilled` for the vault's maker order.

**Trace expectation:** exactly 0 `onERC1155Received` callbacks on the vault per fill; 1 outcome-token outflow; 1 PMCT inflow; 1 `OrderFilled` topic with `maker == vault`.

> **This is the load-bearing finding of the spike.** A hook-based Phase 5.1 counter would have ZERO visibility into vault sells.

### Pattern 3: COMPLEMENTARY direct-peer-to-peer (rare for vault, but possible)

**What:** When the taker order's side is the opposite of every maker order's side and all share the same `tokenId` (`_isAllComplementary` → true, `Trading.sol:593-608`), settlement bypasses the exchange-as-intermediary: a buy maker's CTF goes maker→taker directly, taker's PMCT goes taker→maker directly. No mint/merge, no exchange custody hop.

**Vault-observable effects** in this case still split along buy-side / sell-side identically to Patterns 1 and 2. The difference is **who** the `from` / `to` are in the hook callback the vault receives on a buy: `from = taker` (a counterparty) instead of `from = exchange`. The PMCT outflow on a buy goes vault → taker directly.

**For trace recording: the vault's `onERC1155Received` hook still fires on a buy-side complementary fill** (because the vault is still the recipient), but the `from` argument differs from Pattern 1. The trace must record `from` to disambiguate.

### Anti-Patterns to Avoid

- **Recording only `onERC1155Received` callbacks as the trade signal.** This sees buys but not sells. The deferred Phase 5.1 SC #2 wording ("counter updated via ERC-1155 receiver hooks") makes exactly this mistake — see §"Prescription for Phase 5.1 SC #2 amendment" below.
- **Assuming the trace can compute fees from the Order struct alone.** V2 fees are operator-supplied at `matchOrders` time (`takerFeeAmount`, `makerFeeAmounts[]`), not embedded in the Order. The trace MUST read fee amounts from `OrderFilled` event topics (`fee` field at offset `0xe0` per `Events.sol:36`).
- **Calling `vm.expectCall(vault, abi.encodeWithSelector(IERC1155Receiver.onERC1155Received.selector, …))`.** `expectCall` requires the test to pre-commit to an exact calldata blob. Multi-fill batches will fire multiple hook callbacks with different `from`/`amount` values — the test won't know the values until the fill completes. Use `vm.recordLogs` + the instrumented override instead.
- **Pre-funding the vault via `wrap` on the live `CollateralOnramp` mainnet contract.** The onramp at `0x9307…B8ee` has `onlyRoles(WRAPPER_ROLE)`-gated `wrap` (`CollateralToken.sol:156-173`). The vault does NOT have WRAPPER_ROLE on PMCT — only Polymarket-authorized wrappers do. Use `vm.store` to inject PMCT balance directly into the vault's solady balance slot (or `deal(pmct, vault, amount)` if forge-std's `deal` supports the solady storage layout — verify in plan execution).

## Don't Hand-Roll

| Problem | Don't Build | Use Instead | Why |
|---------|-------------|-------------|-----|
| Event capture in a fork test | Custom `event` recorder contract + `delegatecall` shim | `vm.recordLogs() / vm.getRecordedLogs()` | Standard forge-std primitive, language-level support, no contract deployment needed. |
| Per-asset balance snapshot | Loop of `IERC20.balanceOf` / `IERC1155.balanceOf` calls scattered through the test | A `snapshotBalances(address[] tokens, uint256[] ids, address who)` helper that returns a struct, called pre- and post-`matchOrders` | Pattern matches `BaseExchangeTest.sol:239-249` in cloned V2. Single-purpose struct of deltas makes assertions readable. |
| Operator impersonation | Calling `exchange.addOperator(testAddr)` (would require finding and impersonating the admin) | `vm.prank(<known operator>)` directly on `matchOrders` | An operator is already-authorized. Polymarket publishes their operator addresses (the entity that signs taker orders); these are well-known. If the test cannot find one, `vm.prank` against `exchange.owner()` or against a `cast call` -derived `isAdmin`-yielding address can `addOperator(test)` first. |
| PMCT pre-funding | Live `wrap` against `CollateralOnramp` | `vm.store(pmct, keccak256(abi.encode(vault, BALANCE_SLOT)), bytes32(amount))` against solady's storage layout | The vault has no `WRAPPER_ROLE` on PMCT; `wrap` would revert `Unauthorized()`. `vm.store` is the standard fork-test funding path. |
| Outcome-token pre-funding | Live split through `CtfCollateralAdapter` | Either (a) call the legacy Gnosis CTF `splitPosition` directly via `vm.prank(carla)` with carla holding USDC.e, or (b) `vm.store` outcome-token balances directly. (a) is more realistic for hook ordering. | Real CTF interactions in the test ensure the hook from the real ERC-1155 fires on the vault. |

**Key insight:** the trace test is a passive observer. It should NOT touch the vault's production storage (no `setExchange`, no `setPmct`, no `setTradingKey` from inside the test — these run via a `vm.prank(owner)` block, but the test should NOT verify these — the unit tests already do). Wave 0 of the plan must seed the vault's wiring once, then the matchOrders trace is the load-bearing assertion.

## Runtime State Inventory

This is NOT a rename / refactor / migration phase — it is a fork-trace research spike. No runtime state inventory required. Section retained for completeness:

| Category | Items Found | Action Required |
|----------|-------------|------------------|
| Stored data | None — no production storage touched by this phase | None |
| Live service config | None — no off-chain services configured by this phase | None |
| OS-registered state | None — no schedulers, daemons, or OS-level registrations created | None |
| Secrets/env vars | `POLYGON_RPC_URL` already used by Phase 4 fork test (`test/integration/OrderHashParity.t.sol:56`); the new SettlementHookTrace test will reuse the same env var | None — pre-existing |
| Build artifacts | None — pure new test file + new docs file | None |

**Nothing found in category:** Confirmed by direct read of phase scope.

## Common Pitfalls

### Pitfall 1: ERC-1155 hook reentrancy during `matchOrders`
**What goes wrong:** The vault's `onERC1155Received` is called *inside* the Exchange's settlement loop. A naive subclass that does state writes in the hook (e.g., the Phase 5.1 counter) could reenter the Exchange. The vault already inherits `ReentrancyGuard` and applies `nonReentrant` to every state-changing entrypoint — but `onERC1155Received` is *not* nonReentrant on the OZ `ERC1155Holder` base (it returns the magic selector unconditionally).
**Why it happens:** The Exchange does NOT inherit `ReentrancyGuard` (per `04-V2-DELTA.md` §10 — Polymarket justifies this via "operator-only access pattern"). If the vault's hook re-enters the Exchange's `matchOrders` (impossible — operator-only), no harm. But if the hook re-enters any vault state-changing entrypoint (`wrapCollateral`, `splitPosition`, etc.), all those already carry `nonReentrant` and would revert. The hook-as-callback path itself does not need a guard, but the spike must verify that the inherited `ERC1155Holder.onERC1155Received` doesn't write storage.
**How to avoid:** The trace's instrumented hook override should be `external` view-from-reentrancy-perspective (it pushes to an in-memory test-side variable, NOT to the vault's storage). When Phase 5.1 actually wires a counter into the hook, it MUST be either (a) in `isValidSignature` step 8 (pre-trade, view) instead of the hook (post-trade, state-write), OR (b) the hook must be `nonReentrant` AND must NOT call any external contract.
**Warning signs:** Any code change that adds storage writes to `onERC1155Received` without an explicit `nonReentrant` and without an external-call ban. [CITED: `04-V2-DELTA.md` §10]

### Pitfall 2: `onERC1155Received` only fires on `safeTransferFrom`, not `transferFrom`
**What goes wrong:** ERC-1155 has only `safeTransferFrom` / `safeBatchTransferFrom` in the standard — there is no `transferFrom`. But a future change in the Exchange's `TransferHelper` to use a non-safe transfer would silently skip the hook on EVERY buy fill.
**Why it happens:** The V2 source at `TransferHelper.sol:33-35` uses `ERC1155(token).safeTransferFrom(...)` — verified. If a future audit-prep change swaps to a custom transfer that skips the hook, the vault would receive outcome tokens silently.
**How to avoid:** The trace test must assert `_onReceivedCount > 0` for every BUY fill it injects. If a future Exchange upgrade breaks this, the trace fails. (This is a Phase-7 audit-prep concern but worth surfacing.)
**Warning signs:** A bytecode upgrade at `0xE111…996B` (UUPS — though the Exchange itself appears non-upgradeable per the constructor pattern — verify).

### Pitfall 3: Multi-fill batch atomicity — partial-fill mid-batch reverts unwind the entire batch
**What goes wrong:** A 5-maker matchOrders that succeeds on makers 0,1,2 but reverts on maker 3 unwinds makers 0,1,2 atomically (single tx, single state root). The spike must NOT assume per-fill atomicity.
**Why it happens:** Standard EVM tx semantics — there is no `try/catch` around inner fills in `_settleMakerOrders` (`Trading.sol:390-444`). A revert at any inner step reverts the entire `matchOrders`.
**How to avoid:** The Phase 5.1 counter must operate at TX granularity, not at per-fill granularity. The trace test should verify this by injecting a deliberate revert on fill N of a batch of N+M and asserting fills 0..N-1 are NOT credited.
**Warning signs:** Counter logic that updates state inside a `try` block, or that reads exchange state mid-`matchOrders`.

### Pitfall 4: `_settleComplementary` skips the exchange-as-intermediary for direct fills
**What goes wrong:** A Phase 5.1 counter that hooks on `vault → exchange` PMCT outflow would miss complementary direct fills (where PMCT flows vault → counterparty taker directly per `Trading.sol:229`). The Phase 5.1 counter MUST hook on **any PMCT outflow from the vault**, not just the exchange-bound one.
**Why it happens:** V2 introduced `_settleComplementary` (`Trading.sol:151`) precisely to save ~3 transfers per match. The maker's PMCT now flows directly to the taker; the exchange is bypassed for the simplest case.
**How to avoid:** Phase 5.1 counters must reason about **net balance delta on the vault**, not about transfer-recipient identity. The `OrderFilled` event remains the canonical signal because it fires regardless of routing.
**Warning signs:** Counter logic that filters on `msg.sender == exchange` or that watches `Transfer(vault, exchange, …)` events.

### Pitfall 5: Operator impersonation must target a CURRENT operator, not a stale one
**What goes wrong:** `vm.prank(<historical operator>)` against a fork at chain tip will revert with `NotOperator()` (`CTFExchange.sol:56` modifier) if the admin has removed that operator. Operators rotate.
**Why it happens:** `Auth.removeOperator` admin path; operators are not immutable.
**How to avoid:** Either (a) use a `cast call $EX "isOperator(address)" $CANDIDATE` precomputed list to pick a confirmed-current operator (orchestrator pre-research, before subagent dispatch), OR (b) impersonate the admin and `addOperator(test)` at the top of `setUp` — the admin address is queryable on the fork via `cast call $EX "isAdmin(address)" $CANDIDATE` (admin set in constructor; current admin can be derived from emitted `NewAdmin` events).
**Warning signs:** A `NotOperator()` revert in the test setup phase — easy to catch but easy to misdiagnose as "fork RPC is wrong."

## Code Examples

Verified patterns from cloned V2 source and the existing repo fork test. **These are SHAPES the plan and executor should follow — they are NOT complete code blocks.**

### Operator impersonation + matchOrders trigger

```solidity
// Source: BaseExchangeTest.sol:31-34 (admin/operator pattern),
//         MatchOrdersTest.sol:31-34 (matchOrders trigger via prank).
//         Adapted for fork: the test impersonates a known-current Polygon V2 operator.

address constant POLYGON_V2_EXCHANGE = 0xE111180000d2663C0091e4f400237545B87B996B;
address constant POLYGON_V2_OPERATOR = 0x...; // orchestrator-supplied; current op as of pinned block

function _triggerMatch(bytes32 condId, Order memory takerO, Order[] memory makerOs, /* … */) internal {
    vm.recordLogs();                       // start log capture
    vm.prank(POLYGON_V2_OPERATOR);
    IExchangeV2(POLYGON_V2_EXCHANGE).matchOrders(
        condId, takerO, makerOs, takerFillAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts
    );
    Vm.Log[] memory logs = vm.getRecordedLogs();
    _parseAndAssertLogs(logs);             // test-side assertions
}
```

### Instrumented vault subclass (test-only) for hook callback recording

```solidity
// Source: extension of PolymarketVault, ONLY for use in test/integration/.
//         Records every onERC1155Received call into a public test-readable array.
//         The hook still returns the magic selector — production behavior preserved.

contract TracingVault is PolymarketVault {
    struct HookCall {
        address operator;
        address from;
        uint256 id;
        uint256 amount;
    }
    HookCall[] public hookCalls;
    function hookCallCount() external view returns (uint256) { return hookCalls.length; }

    constructor(address owner_, address tk_) PolymarketVault(owner_, tk_) {}

    // Override the OZ ERC1155Holder hook to record-then-delegate
    function onERC1155Received(
        address operator, address from, uint256 id, uint256 amount, bytes calldata data
    ) public override returns (bytes4) {
        hookCalls.push(HookCall(operator, from, id, amount));
        return super.onERC1155Received(operator, from, id, amount, data);
    }
    // Mirror for onERC1155BatchReceived if multi-fill batches ever use safeBatchTransferFrom
}
```

> **Caveat:** The plan must confirm that `onERC1155Received` is overridable on the OZ v5 `ERC1155Holder` base — the OZ v5 surface is `virtual` on `onERC1155Received` (verify by reading `lib/openzeppelin-contracts/contracts/token/ERC1155/utils/ERC1155Holder.sol` in the plan).

### Balance-snapshot helper pattern

```solidity
// Source: BaseExchangeTest.sol:239-249 (cloned V2). Adapted for the four-asset vault world.

struct VaultBalances {
    uint256 pmct;        // V2 trading collateral
    uint256 usdce;       // unwrap target
    uint256 outcomeYes;  // ERC-1155 YES position
    uint256 outcomeNo;   // ERC-1155 NO position
}
function _snapshot(address vault, uint256 yesId, uint256 noId) internal view returns (VaultBalances memory b) {
    b.pmct       = IERC20(POLYGON_PMCT).balanceOf(vault);
    b.usdce      = IERC20(POLYGON_USDCE).balanceOf(vault);
    b.outcomeYes = IERC1155(POLYGON_CTF).balanceOf(vault, yesId);
    b.outcomeNo  = IERC1155(POLYGON_CTF).balanceOf(vault, noId);
}
```

### Pre-funding PMCT via `vm.store` (bypassing onramp role gate)

```solidity
// Source: forge-std vm.store pattern; solady ERC20 storage layout.
// PMCT balance slot derivation: solady ERC20 stores balances in the slot:
//   keccak256(abi.encode(account, _BALANCE_SLOT_SEED))
// where _BALANCE_SLOT_SEED is a solady-internal constant. The plan must
// inspect /tmp/poly-research/ctf-exchange-v2/lib/solady/src/tokens/ERC20.sol
// to confirm the slot derivation (NOT included in this RESEARCH.md — solady's
// storage layout is a single source of truth and may use a non-keccak slot).
// [ASSUMED — solady ERC20 BALANCE_SLOT_SEED needs confirmation at plan-time]

function _fundPmct(address who, uint256 amount) internal {
    // Pseudocode — replace with the actual slot derivation read from solady source
    bytes32 slot = keccak256(abi.encode(who, /* _BALANCE_SLOT_SEED */));
    vm.store(POLYGON_PMCT, slot, bytes32(amount));
    // Also: increment totalSupply slot to keep invariants intact (read solady source).
}
```

> **The plan MUST inspect solady's ERC20 storage layout (in `lib/solady/src/tokens/ERC20.sol`) and pin the slot derivation in the test's NatSpec.** If `vm.deal(pmct, …)` works on solady ERC20 (forge-std's `deal` has special-case handling for some solady tokens), use that instead.

### Pre-funding outcome tokens via real CTF interaction

```solidity
// Source: BaseExchangeTest.sol:222-237 (cloned V2 helper); adapted for the live Gnosis CTF.
// Funds `recipient` with `amount` of each outcome token (YES + NO) by impersonating
// a USDC.e-holding EOA and calling the legacy CTF's splitPosition directly. This is
// MORE REALISTIC than vm.store because the resulting tokens are mint-backed and the
// vault's hook fires the same way it would in production on `matchOrders` settlement.

address constant POLYGON_CTF = 0x4D97DCd97eC945f40cF65F87097ACe5EA0476045;
address constant POLYGON_USDCE = 0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174;

function _splitForRecipient(address recipient, bytes32 conditionId, uint256 amount) internal {
    address whale = /* an address with > amount USDC.e on Polygon at the fork block */;
    vm.startPrank(whale);
    IERC20(POLYGON_USDCE).approve(POLYGON_CTF, amount);
    uint256[] memory partition = new uint256[](2);
    partition[0] = 1; partition[1] = 2;
    IConditionalTokens(POLYGON_CTF).splitPosition(POLYGON_USDCE, bytes32(0), conditionId, partition, amount);
    // whale now holds amount of each outcome; transfer to recipient
    // (whale must have setApprovalForAll(test, true) OR test must `vm.prank(whale)` the transfers)
    uint256 yesId = /* derive */; uint256 noId = /* derive */;
    IERC1155(POLYGON_CTF).safeTransferFrom(whale, recipient, yesId, amount, "");
    IERC1155(POLYGON_CTF).safeTransferFrom(whale, recipient, noId, amount, "");
    vm.stopPrank();
}
```

### Existing fork-test scaffolding pattern (cite-and-extend)

```solidity
// Source: test/integration/OrderHashParity.t.sol:33-58.
// The new SettlementHookTrace.t.sol follows the SAME `is Test` + setUp + envString
// + chainId pin + per-test view scaffolding.

contract SettlementHookTraceTest is Test {
    address constant POLYGON_CTF_EXCHANGE = 0xE111180000d2663C0091e4f400237545B87B996B;  // OrderHashParity.t.sol:39
    address constant POLYGON_PMCT         = 0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB;  // CLAUDE.md
    address constant POLYGON_USDCE        = 0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174;  // CLAUDE.md
    address constant POLYGON_CTF          = 0x4D97DCd97eC945f40cF65F87097ACe5EA0476045;  // 04-V2-DELTA.md §9.3
    address constant POLYGON_CT_ONRAMP    = 0x93070a847efEf7F70739046A929D47a521F5B8ee;  // CLAUDE.md
    address constant POLYGON_CT_OFFRAMP   = 0x2957922Eb93258b93368531d39fAcCA3B4dC5854;  // CLAUDE.md
    address constant POLYGON_CTF_ADAPTER  = 0xADa100874d00e3331D00F2007a9c336a65009718;  // 04-V2-DELTA.md §9.3
    uint256 constant POLYGON_CHAIN_ID     = 137;                                           // OrderHashParity.t.sol:44

    TracingVault public vault;
    address public owner = address(0xDEAD);
    address public tradingKey = address(0xBEEF);

    function setUp() public {
        vm.createSelectFork(vm.envString("POLYGON_RPC_URL"));
        require(block.chainid == POLYGON_CHAIN_ID, "wrong chain");
        vault = new TracingVault(owner, tradingKey);
        // wire the vault as Phase 4 expects
        vm.startPrank(owner);
        vault.setCollateral(POLYGON_USDCE);
        vault.setPmct(POLYGON_PMCT);
        vault.setCollateralOnramp(POLYGON_CT_ONRAMP);
        vault.setCollateralOfframp(POLYGON_CT_OFFRAMP);
        vault.setConditionalTokens(POLYGON_CTF);
        vault.setCtfAdapter(POLYGON_CTF_ADAPTER);
        vault.setExchange(POLYGON_CTF_EXCHANGE);
        // owner whitelists the chosen market
        vault.addMarket(testConditionId, testYesId, testNoId);
        vm.stopPrank();
    }
    // tests follow: test_BuyFill_FiresHookOnce, test_SellFill_FiresNoHook,
    // test_MultiFillBatch_Atomicity, etc.
}
```

## State of the Art

| Old Approach | Current Approach | When Changed | Impact |
|--------------|------------------|--------------|--------|
| V1 cancel/nonce per-order revocation | V2 per-user pause (`pauseUser` / `unpauseUser`) | V2 launch, March 2026 (Quantstamp + Cantina audited) | Vault uses asymmetric gating in `pauseUserOnExchange`. Already implemented Phase 4 Wave C. |
| V1 USDC-direct collateral | V2 PMCT wrapped collateral | V2 launch | Vault holds PMCT; wrap/unwrap entrypoints already in place. |
| V1 `Order.feeRateBps` per-order fee cap | V2 operator-supplied per-call fees | V2 launch | Vault's step-7 fee check deleted; defence shifts off-chain. |
| Per-fill on-chain registration (REGR-01 fallback) | Live `isValidSignature` validation | Phase 4 close-out (probe outcome) | REGR-01 not built; live validation is the v1 path. |

**Deprecated/outdated:** None directly impacting Phase 5. The V1 source at `/tmp/poly-research/ctf-exchange/` is reference-only and must NOT be cited for V2 mechanics.

## Recommended Trace-Recording Primitive (PRESCRIPTIVE)

The planner should lock the following primary primitive in the PLAN.md and use the alternates as belt-and-braces:

### Primary: `vm.recordLogs()` + per-asset balance deltas

- **Why primary:** Sees ALL events (`OrderFilled`, `OrdersMatched`, `FeeCharged`, ERC-20 `Transfer`, ERC-1155 `TransferSingle` / `TransferBatch`) regardless of side, regardless of complementary-vs-mint-vs-merge routing.
- **Coverage:** Both sides; both routing variants; multi-fill batches.
- **What to assert per test:**
  - Exactly one `OrderFilled` topic-0 per maker fill, with `topic[1] == orderHash` and `topic[2] == address(vault)` for vault-as-maker fills.
  - Exactly one `OrdersMatched` topic-0 per `matchOrders` call (the taker-side aggregate event).
  - For BUY fills: a `TransferSingle` ERC-1155 event with `to == vault` AND the vault's `onERC1155Received` hook count incremented by 1 (cross-check).
  - For SELL fills: a `Transfer` ERC-20 event on PMCT with `to == vault` AND the vault's `onERC1155Received` hook count NOT incremented.
  - Post-tx balance delta on (PMCT, outcomeYes, outcomeNo) matches the sum of `OrderFilled` event amounts.

### Secondary: `TracingVault` subclass with overridden `onERC1155Received`

- **Why secondary:** Belt-and-braces for the asymmetry verdict. Records callback arity + arguments. The load-bearing test asserts hook count == 0 for sells.
- **Coverage:** Vault-side ERC-1155 hook only.
- **Scope guard:** Only a test subclass; production vault code does NOT change.

### Tertiary (REJECTED): `vm.expectCall` chains

- **Why rejected:** Requires pre-committing to exact calldata; multi-fill batches have variable amounts.

### Tertiary (REJECTED): forge `-vvvv` trace + post-hoc grep

- **Why rejected:** Not assertable inside the test; requires the orchestrator to manually inspect logs. Useful for debugging but not as the load-bearing assertion.

## Recommended Replay-vs-Synthetic Strategy (PRESCRIPTIVE)

**Recommendation: SYNTHETIC at chain tip, with deterministic pin.**

### Synthetic flow (recommended)

```
Pin fork at a specific Polygon block (orchestrator picks; ~recent).
Set up:
  - Spin up a fresh TracingVault with owner=test, tradingKey=test.
  - Wire all V2 integration addresses (Exchange, PMCT, Onramp, Offramp, Adapter, CTF).
  - Owner whitelists a *real* mainnet market (pick a high-liquidity one whose conditionId is published).
  - Fund the vault with PMCT via vm.store (or vm.deal if forge-std supports it for solady ERC20).
  - For sell-side tests: also fund the vault with outcome tokens via real CTF splitPosition by a USDC.e whale.
  - Identify a CURRENT V2 operator (orchestrator pre-research via `cast call`).
  - Identify a counterparty EOA (test-controlled; pre-fund with USDC.e + approvals to the Exchange).
Trigger:
  - Build a taker order from the counterparty + maker order from the vault.
  - vm.prank(operator) and call matchOrders.
Assert:
  - Hook count + balance deltas + event topics per the §"Primary primitive" assertions.
```

### Trade-offs of the synthetic flow

| Pro | Con |
|-----|-----|
| Future-proof — does NOT depend on a specific historical tx hash. | Requires identifying a current V2 operator (one extra orchestrator pre-research step). |
| Deterministic — same fork block → same trace. | Loses the "real maker context" of replay (but the vault's V2 surface IS the same regardless of which maker placed the order). |
| Easy to extend — adding a new test variant (multi-fill, mixed-side, fees-set) doesn't need a fresh historical tx. | The trace doesn't capture operator-side fee-charging idiosyncrasies the way replay would. (Mitigation: vary `takerFeeAmount` / `makerFeeAmounts` deliberately across tests.) |
| Works against any pinned block (just bump the block number, retest). | Requires a USDC.e whale lookup at the pinned block (small annoyance — `0x...` is well-known per Polygon explorers). |

### Replay flow (rejected — surfaced for completeness)

- Find a recent V2 matchOrders tx where a known POLY_1271 maker filled.
- `vm.rollFork(blockOfTx - 1)`.
- `vm.startPrank(originalOperator)`; reconstruct the original `matchOrders` arguments from the tx calldata; re-execute.
- **Blocker:** POLY_1271 makers on V2 (March 2026 launch) are unknown to the orchestrator pre-research; finding one requires `etherscan`-style log scraping for `OrderFilled` events with `maker.code.length > 0`. Doable but adds risk.

## Recommended Output Format for `05-SPIKE-NOTES.md` (PRESCRIPTIVE)

The spike's deliverable beyond the trace test is a decision document. Structure:

```markdown
# Phase 5 — Settlement-Mechanics Spike Notes

## Trace Findings

### Call-Graph: vault-as-BUY maker
- diagram (ASCII, like §"System Architecture Diagram" above)
- table: hook fires per asset
- table: events emitted per inner call
- balance-delta verdict

### Call-Graph: vault-as-SELL maker
- diagram
- hook-fires table (load-bearing: ZERO hooks on vault per sell fill)
- events table
- balance-delta verdict

### Multi-Fill Batch
- atomicity verdict: single tx, N inner calls, all-or-nothing
- order of inner calls within the batch (`_settleMakerOrders` 3-phase: prepare → mint/merge → distribute)
- worked example: 3-maker batch with mixed sides

### Hook-Reachability Matrix

| Side | Asset out (vault loses) | Asset in (vault gains) | Hook on vault? | Canonical signal |
|------|-------------------------|-------------------------|---------------|------------------|
| BUY  | PMCT                    | outcome tokens          | YES (1x per fill, on outcome leg) | `onERC1155Received` + `OrderFilled` |
| SELL | outcome tokens          | PMCT                    | NO            | `OrderFilled` only                 |

## Prescriptions for Phase 5.1

### Storage primitive: per-epoch net-USDC counter (GRD-01)

[Concrete proposal — e.g.:]
```solidity
struct EpochState {
    uint64  epochId;          // monotonic, owner-bumped
    uint192 netUsdcDeployed;  // signed-magnitude not needed — clamp at zero
}
EpochState public epoch;      // single SLOAD
```

Rationale:
- single slot (one SLOAD per `isValidSignature` step 8 read)
- `epochId` lets `setEpochCap` reset by bumping
- update site: `isValidSignature` step 8 (pre-trade) — adds the implied `makerAmount` of THIS fill against the cap; vault-as-buy → `+makerAmount`, vault-as-sell → `-takerAmount` (or zero, since sells reduce risk)
- **NOT in the hook** — the hook is post-trade and sees only buys

### Storage primitive: cumulative realized USDC loss (GRD-02)

[Concrete proposal — e.g.:]
```solidity
uint128 public realizedLossUsdc;        // single slot half
uint128 public realizedLossThreshold;   // single slot half
```

Rationale:
- realized loss is computed from `OrderFilled` event analysis (off-chain monitor) OR from a post-trade hook
- since SELL fills don't fire a hook, the counter must come from EITHER:
  - (a) an off-chain monitor that posts loss deltas via an owner-only `recordRealizedLoss(uint256)` setter — owner-only matches the WTHD-03 model, and the off-chain monitor can be operated by the owner
  - (b) `isValidSignature` step 8 pre-computes the *intended* loss (the difference between the order's implied price and the market's last-observed price) and updates a counter — but this counts intended, not realized, loss
- (a) is simpler and structurally correct; (b) is more aggressive and adds complexity to step 8

### Amendment to deferred Phase 5.1 ROADMAP SC #2

**Current wording (in original Phase 5 entry):** "counter updated via ERC-1155 receiver hooks"

**Proposed amendment:**

> "The realized-loss counter is updated via owner-only `recordRealizedLoss(uint256)` calls driven by an off-chain `OrderFilled` event monitor. The hook-based path is rejected because PMCT is ERC-20 (no recipient callback) and SELL fills produce zero vault-side hooks (the vault is the ERC-1155 sender on the outcome-token leg). The per-epoch net-USDC cap is enforced on the PRE-trade path inside `isValidSignature` step 8, against the order's `makerAmount`."

This amendment must land in `.planning/ROADMAP.md` Phase 5.1 entry (or wherever the deferred 5.1 SC list lives) as part of this spike's docs-only commit.

## Phase 5 Plan handoff

- Trace test confirmed the hook asymmetry (HIGH confidence).
- Storage primitives ready for Phase 5.1 PLAN.md.
- ROADMAP amendment text ready for review.
- No production code changed.
```

## Foundry Fork-Test Scaffolding Citations

The plan's executor should pattern-match the new `SettlementHookTrace.t.sol` against the existing `OrderHashParity.t.sol`. Key line-cited patterns to copy:

| Pattern | Citation | Notes |
|---------|----------|-------|
| `is Test` import + `contract X is Test` | `test/integration/OrderHashParity.t.sol:4,33` | Standard forge-std test scaffolding |
| `setUp()` + `vm.createSelectFork(vm.envString("POLYGON_RPC_URL"))` | `test/integration/OrderHashParity.t.sol:54-58` | Reuse the same env var the orchestrator already supplies |
| `require(block.chainid == POLYGON_CHAIN_ID, …)` | `test/integration/OrderHashParity.t.sol:57` | Trips if the RPC points at the wrong chain |
| Constant address declarations at top of contract | `test/integration/OrderHashParity.t.sol:34-44` | Hardcode all V2 mainnet addresses with source-citation NatSpec |
| Test method names: `test_<scenario>` (pass) / `testFuzz_<>` (fuzz) | `test/integration/OrderHashParity.t.sol:67,100` | Per Foundry conventions |
| Profile placement: `test/integration/**` (`no_match_path` default-excluded) | `foundry.toml:18` | Subagents skip integration profile; orchestrator runs it |
| Cancun EVM for V2 fork | `foundry.toml:37-40` | Already configured — no change needed |

## Validation Architecture

> `.planning/config.json` not inspected for `workflow.nyquist_validation` setting. Treating as enabled per default (absent = enabled).

### Test Framework

| Property | Value |
|----------|-------|
| Framework | Foundry (forge 1.2.2) + forge-std v1.16.1 |
| Config file | `foundry.toml` (existing) |
| Quick run command | `forge test` — runs default profile, excludes `test/integration/**`. This phase's new file lives in integration, so subagent runs are fast (no fork needed). |
| Full suite command | `FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL"` — orchestrator only. |

### Phase Requirements → Test Map

| Req ID | Behavior | Test Type | Automated Command | File Exists? |
|--------|----------|-----------|-------------------|-------------|
| (no req IDs) | Buy fill fires `onERC1155Received` exactly once with vault as `to` | fork-integration | `FOUNDRY_PROFILE=integration forge test --match-test test_BuyFill_FiresHookOnce --fork-url "$POLYGON_RPC_URL"` | ❌ Wave 0 |
| (no req IDs) | Sell fill fires ZERO `onERC1155Received` hooks on vault; PMCT balance delta is positive | fork-integration | `FOUNDRY_PROFILE=integration forge test --match-test test_SellFill_FiresNoHook --fork-url "$POLYGON_RPC_URL"` | ❌ Wave 0 |
| (no req IDs) | Multi-maker batch is atomic (revert at fill N → fills 0..N-1 also unwind) | fork-integration | `FOUNDRY_PROFILE=integration forge test --match-test test_BatchAtomicity --fork-url "$POLYGON_RPC_URL"` | ❌ Wave 0 |
| (no req IDs) | `OrderFilled` event is the universal signal — fires regardless of side or routing | fork-integration | `FOUNDRY_PROFILE=integration forge test --match-test test_OrderFilledIsUniversal --fork-url "$POLYGON_RPC_URL"` | ❌ Wave 0 |

### Sampling Rate

- **Per task commit:** `forge test` — full offline suite runs, the new integration file is auto-skipped. Confirms the spike's `TracingVault` subclass compiles and doesn't break offline tests.
- **Per wave merge:** Same offline suite + orchestrator-run fork suite at session boundaries.
- **Phase gate:** Orchestrator runs the full integration suite before this phase's `/gsd-verify-work` call.

### Wave 0 Gaps

- [ ] `test/integration/SettlementHookTrace.t.sol` — the trace test (this phase's load-bearing artifact)
- [ ] `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md` — the decision doc
- [ ] `.planning/ROADMAP.md` Phase 5.1 entry — must absorb the SC #2 amendment text (light edit)
- [ ] No framework install needed; no shared fixture needed (test is single-file)

## Security Domain

> `security_enforcement` setting not inspected in `.planning/config.json`. Treating as enabled per default.

This phase is a research spike — it writes NO production code. The security review applies to the trace test's design and to the prescriptions it carries forward to Phase 5.1.

### Applicable ASVS Categories

| ASVS Category | Applies | Standard Control |
|---------------|---------|-----------------|
| V2 Authentication | yes (research only) | The trace test impersonates an Exchange operator via `vm.prank`. Test-only; no production impact. |
| V3 Session Management | no | n/a — on-chain test |
| V4 Access Control | yes (research only) | The trace must NOT call any non-owner vault setter from a non-owner address — pattern-match the existing fork test setUp (which uses `vm.startPrank(owner)`). |
| V5 Input Validation | yes (research only) | Order struct used in the trace must conform to V2 11-field shape; the existing `_buildOrder` helper in `OrderHashParity.t.sol` is the reference. |
| V6 Cryptography | yes (research only) | Trading-key signatures (ECDSA over orderHash) — use `vm.sign(pk, orderHash)` per the existing helpers; the test's tradingKey can be a vm-derived PK. |

### Known Threat Patterns for fork-test integration

| Pattern | STRIDE | Standard Mitigation |
|---------|--------|---------------------|
| Test leaks state across runs | Tampering | Forge auto-resets state per test (`vm.createSelectFork` in `setUp` re-forks). [VERIFIED: forge-std behavior] |
| Test asserts against stale mainnet state | Repudiation | Pin the fork to a specific block via `vm.createSelectFork(rpc, blockNumber)` instead of chain-tip. Document the block in the test NatSpec. |
| Test impersonates an account that loses operator role post-fork-block | DoS | Pre-flight check via `cast call $EX "isOperator(address)" $OP` — orchestrator step. The test should assert `Auth(POLYGON_CTF_EXCHANGE).isOperator(POLYGON_V2_OPERATOR)` in `setUp`. |
| Test funds vault with PMCT in a way that breaks PMCT invariants (totalSupply skew) | Tampering | `vm.store` to write balance MUST also update totalSupply if assertions reach that. For trace-purposes (read-only balance checks), totalSupply skew is harmless. |

## Assumptions Log

| # | Claim | Section | Risk if Wrong |
|---|-------|---------|---------------|
| A1 | Solady `ERC20` has no `_afterTokenTransfer` or recipient-callback hook on standard `transfer` / `transferFrom`. | "Pattern 2 — Sell-side maker fill" | If solady DOES have a recipient hook somewhere (e.g., Permit2 integration), sell-side fills WOULD fire a callback. Mitigation: planner reads `lib/solady/src/tokens/ERC20.sol` for the canonical `_beforeTokenTransfer`/`_afterTokenTransfer` overrides. PMCT's source at `CollateralToken.sol:34-250` doesn't override these — verified.  |
| A2 | The `CollateralToken` (PMCT) bytecode at `0xC011…2DFB` on Polygon matches the source at `/tmp/poly-research/ctf-exchange-v2/src/collateral/CollateralToken.sol`. PMCT is a UUPS proxy; only the IMPLEMENTATION matters for transfer semantics. | "Component Responsibilities" | A live implementation upgrade could add a transfer callback. Mitigation: orchestrator can `cast code 0xC011…2DFB` and `cast implementation` at fork time; the trace test asserts `pmct.code.length > 0` and that a vanilla transfer doesn't revert. |
| A3 | `OrderFilled` event is emitted exactly once per maker fill and exactly once per taker order (via `_emitTakerFilledEvents` calling `_emitOrderFilledEvent`). | "Component Responsibilities — `Events._emitOrderFilledEvent`" | If V2 emits a different event topology for some match types, the per-fill counter logic in 5.1 has to track multiple topics. Mitigation: the trace test asserts event counts per scenario. |
| A4 | A current V2 Exchange operator address is identifiable via `cast call $EX "isOperator(address)" $CANDIDATE` against a finite list of candidate addresses. | "Recommended Replay-vs-Synthetic Strategy" | If no candidate operator is discoverable, the synthetic flow can fall back to admin-impersonation + `addOperator(test)`. Mitigation: the plan must include a fallback step. |
| A5 | The OZ v5 `ERC1155Holder` base declares `onERC1155Received` as `virtual`, so `TracingVault` can override it. | "Code Examples — Instrumented vault subclass" | If it's NOT virtual in OZ v5.1.0, the override needs a different mechanism (e.g., wrap the vault behind a forwarding contract). Mitigation: planner reads `lib/openzeppelin-contracts/contracts/token/ERC1155/utils/ERC1155Holder.sol` at plan-time. |
| A6 | Forge-std v1.16.1's `vm.deal` cheatcode handles solady-style ERC20 storage layout. (`deal(token, who, amount)` for ERC20 sets the balance slot.) | "Don't Hand-Roll — PMCT pre-funding" | If `deal` doesn't work on solady ERC20, the test falls back to `vm.store` with a manually-derived slot. Mitigation: low risk — `deal` works in most cases; planner runs a `deal`-then-`balanceOf` smoke test at plan-time. |
| A7 | The Polygon V2 Exchange admin (current as of chain tip) has not changed `userPauseBlockInterval` from the default 100 — irrelevant for the trace test, but flagged in case the spike notes recommend testing pause-during-trace. | "Pitfall 5" + future Phase 5.1 considerations | Default 100-block interval is documented in `UserPausable.sol:14`. Worth verifying via `cast call`. |
| A8 | The `OrderFilled` event signature in V2 (`Events.sol:14`) and the `bytes32` ABI-encoded topic0 match what forge-std's `Log` struct returns from `vm.getRecordedLogs()`. | "Recommended Trace-Recording Primitive — Primary" | If the topic-0 derivation differs (e.g., due to indexed parameter changes), the test's pattern-match on `OrderFilled` topics fails. Mitigation: copy the exact `keccak256("OrderFilled(…)")` constant from `Events.sol:13-14` into the test. |

## Open Questions

1. **Should the spike test also trace `_settleComplementary` (direct peer-to-peer) separately, or assume the complementary path is a structural subset of `_matchBuyOrders`/`_settleMakerOrders`?**
   - What we know: Complementary settlement bypasses the exchange custody hop for direct fills (`Trading.sol:151-199`); the vault still receives outcome tokens on a buy (hook fires) and PMCT on a sell (no hook). The asymmetry verdict holds for both routings.
   - What's unclear: Whether multi-maker complementary batches (rare — taker side opposite all makers, same tokenId) produce different hook-counts.
   - Recommendation: Add ONE complementary test case (test_ComplementaryBuyFill_HookFiresFromTaker) alongside the mint-routed cases, to confirm the `from` address in the hook differs but the count is still 1. Low-cost belt-and-braces.

2. **Does the spike's scope extend to tracing the `CtfCollateralAdapter` settlement path (split / merge / redeem on a live mainnet adapter), or stay strictly to matchOrders?**
   - What we know: Phase 4 Wave B retargeted Phase 3 entrypoints to route through the live adapter at `0xADa1…9718`. Those Wave-B tests run against a mock adapter offline. The live adapter has not been fork-tested.
   - What's unclear: Whether Phase 5 should bundle that fork-test (small) or carry it to Phase 7 audit-prep (cleaner separation).
   - Recommendation: Keep Phase 5 scope STRICTLY to matchOrders. Add to Phase 7's QUAL-02 fork integration coverage. Surface this in CONTEXT.md.

3. **Should the trace test pin a specific Polygon fork block (deterministic), or use chain-tip (more realistic)?**
   - What we know: Chain-tip is what `OrderHashParity.t.sol` does today (no block pin in `vm.createSelectFork`). Pinning protects against future Exchange admin changes (operator rotations, pause-interval changes) but ages the test.
   - What's unclear: Whether the orchestrator wants reproducibility (pin) vs currency (tip).
   - Recommendation: Pin to a block at plan-time and bump it on each spike rerun. Document the block in test NatSpec.

4. **Should the trace also verify the `OrdersMatched` event topology (taker-side aggregate) is what Phase 5.1's off-chain monitor would consume?**
   - What we know: `OrdersMatched(takerOrderHash, takerOrderMaker, side, tokenId, makerAmountFilled, takerAmountFilled)` per `Events.sol:65-76`.
   - What's unclear: Whether the off-chain monitor uses `OrderFilled` (per-maker, finer-grained) or `OrdersMatched` (per-tx, coarser).
   - Recommendation: Trace BOTH and document the difference in SPIKE-NOTES — Phase 5.1's off-chain monitor design can pick.

5. **Does the prescription for `_realizedLossUsdc` as owner-only setter conflict with the `WTHD-03` enumeration discipline ("no trading-key path moves assets out of the vault")?**
   - What we know: Owner-only setters are fine per WTHD-03 (the trading key can't reach them). The risk is reversal: if the owner's `recordRealizedLoss` setter is the load-bearing source-of-truth, a compromised owner could LIE about realized loss. But a compromised owner can already withdraw — owner integrity is assumed.
   - What's unclear: Whether to add a tradingKey-callable `proposeRealizedLoss` (with owner-only `confirm` second step) for separation-of-duty.
   - Recommendation: Out of scope for the spike. Surface in SPIKE-NOTES as a Phase 5.1 architecture question.

## Environment Availability

The trace test's dependencies are all already-installed or fork-RPC-provided. No new tools needed.

| Dependency | Required By | Available | Version | Fallback |
|------------|------------|-----------|---------|----------|
| `forge` (Foundry) | building + running the new test | ✓ | 1.2.2 | — |
| `forge-std` | `vm.recordLogs` etc. | ✓ | v1.16.1 (in `lib/`) | — |
| OZ Contracts | `ERC1155Holder` base for `TracingVault` override | ✓ | v5.1.0 (in `lib/`) | — |
| solady | PMCT storage layout for `vm.store` slot derivation | ✓ | v0.1.26 (in `lib/`) | — |
| Polygon RPC | `vm.createSelectFork` | (orchestrator-supplied) | — | None — fork required; orchestrator runs |
| `cast` | Pre-flight operator + admin discovery | ✓ (Foundry suite) | 1.2.2 | — |

**Missing dependencies with no fallback:** None.

**Missing dependencies with fallback:** None.

## Project Constraints (from CLAUDE.md)

Extracted from `/home/szhygulin/dev/poly-trader-owner-separation/CLAUDE.md` Build/Test section and Project Constraints:

1. **No `forge install` / `forge update` / `git clone` / `curl` / `npm install` from subagents.** Phase 5 plan author MUST NOT include these in any task action.
2. **No fork tests run by subagents** — they have no RPC. Plan tasks that touch `test/integration/**` MUST end at "write the file"; orchestrator runs them.
3. **Default `forge test` excludes `test/integration/**`.** The new `SettlementHookTrace.t.sol` MUST live under `test/integration/` to inherit this exclusion.
4. **`pragma solidity 0.8.24`** for any new Solidity in the repo (the `TracingVault` subclass and the test contract). `[profile.default]` evm_version = "paris"; `[profile.integration]` evm_version = "cancun" — already configured.
5. **Cloned reference source at `/tmp/poly-research/`** is the authoritative ground truth. The plan author MUST cite `/tmp/poly-research/ctf-exchange-v2/src/...` for every V2-mechanic claim.
6. **GSD workflow** — file changes go through GSD commands. This research is a `/gsd-research-phase` step; the next step is the planner consuming this file.
7. **Project skills:** none present under `.claude/skills/`, `.agents/skills/`, etc. — no skill loading required.
8. **Push-back discipline:** if the planner sees a request to add production state machinery in Phase 5 (e.g., implementing `_realizedLossUsdc`), they should push back — that work is deferred Phase 5.1.

## Sources

### Primary (HIGH confidence)

| Source | Topic | Citation |
|--------|-------|----------|
| `/tmp/poly-research/ctf-exchange-v2/src/exchange/CTFExchange.sol` | matchOrders external entry, onlyOperator/notPaused gating | lines 48-66, 110-112 |
| `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Trading.sol` | `_matchOrders` branching, `_settleComplementary`, `_settleMakerOrders`, `_prepareMakerOrder`, `_distributeBuyMakerProceeds`, `_distributeSellMakerProceeds`, `_isAllComplementary` (side at 0xC0 offset) | lines 78-147 (branching), 151-199 (complementary), 204-254 (per-maker complementary), 300-349 (buy taker path), 390-444 (settle makers 3-phase), 446-476 (_prepareMakerOrder maker→exchange pull), 482-506 (buy maker proceeds), 508-537 (sell maker proceeds), 593-608 (`_isAllComplementary`) |
| `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/AssetOperations.sol` | `_transfer` ID-branching, `_transferCollateral` ERC-20 path, `_transferCTF` ERC-1155 path | lines 25-28 (dispatch), 30-34 (collateral), 36-38 (CTF) |
| `/tmp/poly-research/ctf-exchange-v2/src/exchange/libraries/TransferHelper.sol` | Calls solady `SafeTransferLib.safeTransfer` / `safeTransferFrom` (no hooks) and `ERC1155.safeTransferFrom` (fires hook) | lines 14-25, 33-35 |
| `/tmp/poly-research/ctf-exchange-v2/src/collateral/CollateralToken.sol` | PMCT is solady `ERC20` + `UUPSUpgradeable` + roles; `wrap` / `unwrap` are `onlyRoles(WRAPPER_ROLE)`; no transfer callback overrides | lines 34-250 (full contract) |
| `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Signatures.sol` | `_verifyPoly1271Signature` byte-identical to V1; staticcall to `vault.isValidSignature(orderHash, signature)` | lines 156-163 |
| `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/UserPausable.sol` | `pauseUser` / `unpauseUser` / `isUserPaused` / `userPauseBlockInterval` (default 100) | lines 14, 21-23, 27-32, 35-38 |
| `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Events.sol` | `OrderFilled` event topic-0 derivation, parameter layout (per-fill granularity) | lines 13-14, 28-39, 48-61 |
| `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/ERC1155TokenReceiver.sol` | Hook handlers return their selector (the canonical accept pattern) | lines 10-22 |
| `/tmp/poly-research/ctf-exchange-v2/src/adapters/CtfCollateralAdapter.sol` | adapter splitPosition/mergePositions/redeemPositions paths (PMCT in, outcome out via legacy CTF) | lines 16-200 (full contract) |
| `/tmp/poly-research/ctf-exchange-v2/src/test/MatchOrders.t.sol` | matchOrders trigger pattern via `vm.prank(admin)` for unit tests; mint/merge/complementary scenarios | lines 1-200 |
| `/tmp/poly-research/ctf-exchange-v2/src/test/ERC1271Signature.t.sol` | 1271 wallet pattern for V2 test fixtures | lines 1-61 |
| `/tmp/poly-research/ctf-exchange-v2/src/test/BaseExchangeTest.sol` | V2 11-field Order construction, `_signMessage`, balance assertion patterns | lines 145-258 |
| `/home/szhygulin/dev/poly-trader-owner-separation/test/integration/OrderHashParity.t.sol` | Existing fork-test scaffolding pattern | lines 33-130 |
| `/home/szhygulin/dev/poly-trader-owner-separation/src/PolymarketVault.sol` | Vault surface, `isValidSignature` 9-step, Phase-5 insertion point | lines 33, 1016-1065 (isValidSignature), 1061 (step-8 placeholder) |
| `/home/szhygulin/dev/poly-trader-owner-separation/foundry.toml` | Default/integration profile separation, evm_version pins | lines 18, 37-40 |
| `/home/szhygulin/dev/poly-trader-owner-separation/lib/forge-std/src/Vm.sol` | `recordLogs` / `getRecordedLogs` / `expectCall` cheatcode signatures | lines 83 (Log struct), 707 (getRecordedLogs), 741 (recordLogs), 2373-2388 (expectCall family) |
| `/home/szhygulin/dev/poly-trader-owner-separation/.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md` | V1→V2 architecture delta, especially §6 (PMCT layer) and §9.3 (adapter routing) and §9.4 (fee-cap regression) | §§6, 9.3, 9.4 |
| `/home/szhygulin/dev/poly-trader-owner-separation/.planning/phases/04-eip-1271-clob-order-validation/04-V2-RETROFIT-WAVE-C-SUMMARY.md` | Threat flags carried forward to Phase 5 | "Threat Flags" section |
| `/home/szhygulin/dev/poly-trader-owner-separation/CLAUDE.md` | Build/Test constraints, subagent network policy, V2 collateral addresses | "Build, Test & Environment" section, project Constraints |

### Secondary (MEDIUM confidence)

None — the spike's claims are all line-cited against primary sources.

### Tertiary (LOW confidence)

| Claim | Why low confidence | How to verify |
|-------|-------------------|---------------|
| Forge-std `vm.deal` handles solady ERC20 layout | Not directly verified against forge-std source in this research session | Read `lib/forge-std/src/StdCheats.sol` `deal` implementation; if it falls back to slot probing, it should work for solady |
| `OrderFilled` topic-0 in Events.sol matches the on-chain selector | The constant is computed off the literal type string; assumed identical to on-chain emission | `cast keccak 'OrderFilled(bytes32,address,address,uint8,uint256,uint256,uint256,uint256,bytes32,bytes32)'` against the on-chain emission |
| Current V2 operator addresses are discoverable via `cast call $EX "isOperator(address)" $CANDIDATE` for a finite candidate list | Operator membership isn't public in the source; orchestrator pre-research required | `cast logs` against `NewOperator` event topic |

## Metadata

**Confidence breakdown:**
- Settlement call-graph (buy + sell): **HIGH** — every step cited against cloned V2 source.
- Hook-asymmetry verdict (vault sees 1 hook on buy, 0 on sell): **HIGH** — confirmed via three independent paths: `AssetOperations._transfer` ID-branching, `TransferHelper` ERC20-vs-ERC1155 selector, and `CollateralToken` solady ERC20 with no callback override.
- Atomicity verdict (single tx, N inner calls, all-or-nothing): **HIGH** — standard EVM tx semantics; no `try/catch` in `_settleMakerOrders`.
- Trace recording primitive (`vm.recordLogs` + instrumented hook): **MEDIUM** — primitives verified in forge-std source; full assertion shape requires plan-time refinement.
- Recommended synthetic-vs-replay (synthetic): **MEDIUM** — operator-discovery is an orchestrator pre-research step that hasn't been executed yet.
- Phase 5.1 SC #2 amendment text: **HIGH** — directly derived from the hook-asymmetry verdict.

**Research date:** 2026-05-23
**Valid until:** ~2026-06-22 (30 days) — assuming no V2 Exchange upgrade in that window. If `OrderFilled` topic-0 changes or `Trading.sol` is replaced, this research must be redone against the new source.

## RESEARCH COMPLETE
