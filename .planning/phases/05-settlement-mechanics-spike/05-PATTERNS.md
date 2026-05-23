# Phase 5: Settlement-Mechanics Spike — Pattern Map

**Mapped:** 2026-05-23
**Files analyzed:** 2 new files
**Analogs found:** 2 / 2 (both with exact-role + closely-matched-data-flow analogs)

This is a **research SPIKE phase**. Deliverables are NOT production code — they are (1) a Polygon-fork Foundry test and (2) a markdown decision document. No `src/**` files are touched (SC #3).

---

## File Classification

| New File | Role | Data Flow | Closest Analog | Match Quality |
|----------|------|-----------|----------------|---------------|
| `test/integration/SettlementHookTrace.t.sol` | integration test (Polygon-fork, observer) | fork-RPC + cheatcode-driven event/balance capture (`vm.recordLogs` + balance snapshots) | `test/integration/OrderHashParity.t.sol` | exact-role; data-flow is broader (logs + balances + hook capture vs single `hashOrder` view call) |
| `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md` | planning artifact / phase decision document | derives from runtime trace output + cloned-source citations | `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md` | exact-role (in-phase decision/delta doc with numbered sections + cloned-source line citations + decision boxes) |

**Secondary analogs cited inline below:**
- For the .t.sol: `test/unit/VaultEip1271.t.sol` (constructor + `setUp` wiring shape for `PolymarketVault`), `test/unit/VaultUserPause.t.sol` (multi-vault setUp pattern + WTHD-03-style NatSpec discipline), `test/unit/VaultCustody.t.sol` (mock-based balance assertion shape).
- For the .md: `.planning/phases/04-eip-1271-clob-order-validation/04-VERIFICATION.md` (SC-numbered closeout structure), `.planning/phases/04-eip-1271-clob-order-validation/04-RESEARCH.md` (research-doc styling).

---

## Pattern Assignments

### File 1: `test/integration/SettlementHookTrace.t.sol`

**Role:** integration test (Polygon-fork, observer / trace-recorder)
**Data flow:** forks Polygon at chain tip (or pinned block) → instantiates a `TracingVault` (subclass of `PolymarketVault` overriding `onERC1155Received`) → pre-funds vault with PMCT (via `vm.store` or `deal`) and outcome tokens (via real CTF `splitPosition` impersonating a USDC.e whale) → impersonates a current V2 operator via `vm.prank` → calls `IExchangeV2(POLYGON_CTF_EXCHANGE).matchOrders(...)` → asserts (a) `vm.getRecordedLogs()` topology, (b) per-asset balance deltas, (c) `TracingVault.hookCallCount()`.

**Primary analog:** `test/integration/OrderHashParity.t.sol`

#### A. License + pragma + import block

**Excerpt — `test/integration/OrderHashParity.t.sol:1-7`:**
```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { OrderHashLib } from "../../src/libraries/OrderHashLib.sol";
import { Order, Side, SignatureType } from "../../src/libraries/OrderStructs.sol";
import { IExchange } from "../../src/interfaces/IExchange.sol";
```

**Apply to new file:** Same SPDX-MIT line. Same `pragma solidity 0.8.24` (CLAUDE.md "Build, Test & Environment" pins this and `[profile.integration]` flips evm_version to cancun). Same `forge-std/Test.sol` import. **Additionally import** (because the new file records logs + does ERC-1155 hook capture):
- `import { Vm } from "forge-std/Vm.sol";` — for the `Vm.Log[]` struct returned by `vm.getRecordedLogs()` (signature at `lib/forge-std/src/Vm.sol:707`; struct at `:83-90`).
- `import { PolymarketVault } from "../../src/PolymarketVault.sol";` — the base class for `TracingVault`.
- `import { Order, Side, SignatureType } from "../../src/libraries/OrderStructs.sol";` — same V2 11-field struct already imported in the analog.
- `import { OrderHashLib } from "../../src/libraries/OrderHashLib.sol";` — order hash for ECDSA signing.
- `import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";` — `balanceOf` for PMCT/USDC.e snapshots.
- `import { IERC1155 } from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";` — `balanceOf` for outcome tokens.

**Do NOT import** `IExchange` from `src/interfaces/IExchange.sol` — that interface (per `04-V2-DELTA.md §12.3`) does NOT declare `matchOrders`. Define a local minimal `IExchangeV2` interface inside the .t.sol carrying the `matchOrders(bytes32, Order, Order[], uint256, uint256[], uint256, uint256[])` selector. This is consistent with how the spike test stays self-contained (per `RESEARCH.md §"Don't Hand-Roll"`: no shared fixture; single-file test).

#### B. NatSpec @title / @notice / @dev block

**Excerpt — `test/integration/OrderHashParity.t.sol:9-32`:**
```solidity
/// @title OrderHashParityTest
/// @notice FORK TEST — DO NOT RUN IN SUBAGENT CONTEXT.
///         Subagents have no Polygon RPC; this file lives under
///         `test/integration/` so the default `forge test` profile
///         (`no_match_path = "test/integration/**"` in `foundry.toml`) skips
///         it. The orchestrator runs the integration suite with
///         `FOUNDRY_PROFILE=integration forge test --fork-url $POLYGON_RPC_URL`
///         after this plan ships.
///
///         Closes ROADMAP Phase 4 success criterion 1: …
/// @dev    Two assertions: …
```

**Apply to new file:** Replicate the verbatim "FORK TEST — DO NOT RUN IN SUBAGENT CONTEXT" stanza (same `foundry.toml:18` citation, same `FOUNDRY_PROFILE=integration` command). Rephrase the closes/dev sections for Phase 5:
- `@notice` body explains the spike's purpose: **trace V2 matchOrders settlement from the vault POV, record hook callbacks + balance deltas + event topics, prove the BUY/SELL hook asymmetry to gate Phase 5.1's counter design.**
- `@notice` calls out the load-bearing finding: **SELL fills fire ZERO `onERC1155Received` callbacks on the vault** (vault is sender on the outcome-token leg; PMCT is callback-free per solady ERC20 — per `RESEARCH.md §"Pattern 2"`).
- `@dev` enumerates the four `test_*` cases the file delivers (per `05-VALIDATION.md` task IDs 05-01-01 .. 05-01-04): `test_BuyFill_FiresHookOnce`, `test_SellFill_FiresNoHook`, `test_BatchAtomicity`, `test_OrderFilledIsUniversal`.

#### C. Constant address declarations (top-of-contract)

**Excerpt — `test/integration/OrderHashParity.t.sol:34-44`:**
```solidity
    /// @notice Verified Polygon mainnet CTF Exchange V2 address. Source:
    ///         V2 README at `/tmp/poly-research/ctf-exchange-v2/README.md`
    ///         line 18 (`CTFExchangeV2 — 0xE111180000d2663C0091e4f400237545B87B996B`).
    ///         The V1 Exchange at `0x4bFb…982E` is archived and does not
    ///         expose POLY_1271.
    address constant POLYGON_CTF_EXCHANGE = 0xE111180000d2663C0091e4f400237545B87B996B;

    /// @notice Polygon mainnet chain id — pinned so a misconfigured RPC
    ///         (e.g. Mumbai testnet) trips the `require` in `setUp` instead
    ///         of silently producing the wrong domain hash.
    uint256 constant POLYGON_CHAIN_ID = 137;
```

**Apply to new file:** Same `address constant FOO = 0x…` pattern, same per-constant `@notice` with source-citation NatSpec. The new file needs MORE constants — list all the V2 integration addresses from `RESEARCH.md §"Existing fork-test scaffolding pattern (cite-and-extend)" (RESEARCH.md:453-460)` and from `04-V2-DELTA.md §6.1` (PMCT layer):

| Constant name | Value | Source citation |
|---------------|-------|-----------------|
| `POLYGON_CTF_EXCHANGE` | `0xE111180000d2663C0091e4f400237545B87B996B` | OrderHashParity.t.sol:39 |
| `POLYGON_CHAIN_ID` | `137` | OrderHashParity.t.sol:44 |
| `POLYGON_PMCT` | `0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB` | CLAUDE.md; 04-V2-DELTA.md §6.1 |
| `POLYGON_USDCE` | `0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174` | CLAUDE.md |
| `POLYGON_CTF` (Gnosis CTF) | `0x4D97DCd97eC945f40cF65F87097ACe5EA0476045` | 04-V2-DELTA.md §6.3 |
| `POLYGON_CT_ONRAMP` | `0x93070a847efEf7F70739046A929D47a521F5B8ee` | CLAUDE.md; 04-V2-DELTA.md §6.1 |
| `POLYGON_CT_OFFRAMP` | `0x2957922Eb93258b93368531d39fAcCA3B4dC5854` | CLAUDE.md; 04-V2-DELTA.md §6.1 |
| `POLYGON_CTF_ADAPTER` | `0xADa100874d00e3331D00F2007a9c336a65009718` | 04-V2-DELTA.md §6.1 |
| `POLYGON_V2_OPERATOR` | TBD by orchestrator pre-research | `cast call $EX "isOperator(addr)"` — see `RESEARCH.md §"Pitfall 5"` and the §"Recommended Replay-vs-Synthetic Strategy" |

Match the OrderHashParity.t.sol convention: `address constant NAME = 0x…` declared together at the top of the contract, each preceded by a `///` NatSpec block naming the source file the address came from. Do NOT use `internal constant` or store in variables.

#### D. `setUp()` pattern: fork + chain-pin + vault wiring

**Excerpt — `test/integration/OrderHashParity.t.sol:54-58`:**
```solidity
    function setUp() public {
        // Fork Polygon mainnet — orchestrator supplies POLYGON_RPC_URL.
        vm.createSelectFork(vm.envString("POLYGON_RPC_URL"));
        require(block.chainid == POLYGON_CHAIN_ID, "wrong chain - POLYGON_RPC_URL must point at Polygon mainnet (137)");
    }
```

**Apply to new file:** Same first two lines (createSelectFork + chain-id require). Then the new file ADDS vault construction and wiring (the analog does not need a vault — only a static call). Pattern the wiring block on `RESEARCH.md §"Existing fork-test scaffolding pattern (cite-and-extend)" (RESEARCH.md:467-487)`:

```solidity
    function setUp() public {
        vm.createSelectFork(vm.envString("POLYGON_RPC_URL"));
        require(block.chainid == POLYGON_CHAIN_ID, "wrong chain - POLYGON_RPC_URL must point at Polygon mainnet (137)");

        // Derive a deterministic trading-key PK so the test can sign as the
        // trading key. Pattern from VaultEip1271.t.sol:35-36,54.
        tradingKey = vm.addr(TK_PRIVKEY);
        vault = new TracingVault(owner, tradingKey);

        // Owner-wires the vault. V2 retrofit ordering (per 04-V2-DELTA.md §12.4):
        // setPmct BEFORE setExchange (the PMCT allowance is granted inside setExchange).
        vm.startPrank(owner);
        vault.setCollateral(POLYGON_USDCE);
        vault.setPmct(POLYGON_PMCT);
        vault.setCollateralOnramp(POLYGON_CT_ONRAMP);
        vault.setCollateralOfframp(POLYGON_CT_OFFRAMP);
        vault.setConditionalTokens(POLYGON_CTF);
        vault.setCtfAdapter(POLYGON_CTF_ADAPTER);
        vault.setExchange(POLYGON_CTF_EXCHANGE);
        vault.addMarket(testConditionId, testYesId, testNoId);
        vm.stopPrank();

        // Pre-flight per RESEARCH.md §"Pitfall 5": assert the chosen operator
        // is still authorized at the fork block. If not, fall back to
        // admin-impersonation + addOperator(this), per Assumption A4.
        // (Concrete fallback shape — see RESEARCH.md §"Pitfall 5"
        //  "How to avoid".)
    }
```

**Critical wiring-order constraint** (per Phase 4 Wave A retrofit summary; verify against `src/PolymarketVault.sol` `setExchange` body): `setPmct` MUST be called before `setExchange`, otherwise the `setExchange`-time PMCT allowance grant skips and BUY fills fail with `TransferFromFailed()`. This ordering is encoded in `test/unit/VaultEip1271.t.sol:57-66` and `test/unit/VaultUserPause.t.sol:60` (V2-retrofit comment); copy that comment style.

**Trading-key PK pattern** — `test/unit/VaultEip1271.t.sol:35-36, 54`:
```solidity
    uint256 internal constant TK_PRIVKEY = uint256(0xA11CE);
    address internal tradingKey;
    // …
    tradingKey = vm.addr(TK_PRIVKEY);
```
Reuse this exact constant + derivation so the trading-key signing helper (Pattern §F below) is byte-identical to the unit suite's `_signedBlob`.

#### E. The `TracingVault` subclass (in-file, NOT a separate .sol)

**Per `RESEARCH.md §"Code Examples — Instrumented vault subclass" (lines 347-373)`:** the `TracingVault` MUST live INSIDE the .t.sol file as a contract declared below the test contract. This keeps the spike artifact self-contained — no production-code touches (SC #3), and no `src/test/` directory pollution.

**Override surface** confirmed against `lib/openzeppelin-contracts/contracts/token/ERC1155/utils/ERC1155Holder.sol:23-31` — OZ v5.1.0 declares `onERC1155Received` as `public virtual override`, so a subclass MAY override it. (Assumption A5 from `RESEARCH.md` confirmed by direct read of the OZ source.)

**Pattern to mirror — verbatim shape from `RESEARCH.md:352-373`:**
```solidity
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

    function onERC1155Received(
        address operator, address from, uint256 id, uint256 amount, bytes calldata data
    ) public override returns (bytes4) {
        hookCalls.push(HookCall(operator, from, id, amount));
        return super.onERC1155Received(operator, from, id, amount, data);
    }
    // Mirror for onERC1155BatchReceived if multi-fill batches ever use safeBatchTransferFrom
}
```

**Constructor argument forwarding** mirrors `src/PolymarketVault.sol:317`:
```solidity
constructor(address owner_, address tradingKey_) Ownable(owner_) { … }
```
TracingVault forwards both arguments verbatim to the parent constructor — no new state, no new initialization. Reentrancy posture: the override pushes to the test contract's storage (via `hookCalls` array) — per `RESEARCH.md §"Pitfall 1"`, this is the test-side state-write equivalent of a view-from-reentrancy-perspective (no external call, no production storage write). DO NOT add `nonReentrant` to the override — that conflicts with the load-bearing observation that this is a *passive observer*.

**`bytes memory` vs `bytes calldata`** — note: OZ v5.1.0 declares the hook with `bytes memory data` (`ERC1155Holder.sol:28`). The override in `RESEARCH.md:367` uses `bytes calldata data` — VERIFY at plan-time whether `calldata` is accepted in the override (Solidity allows widening from `calldata` to `memory` in overrides since 0.8.18; the reverse may fail). If `bytes calldata` causes a compiler error, switch to `bytes memory` to match the parent.

#### F. Test-method naming convention (CRITICAL — project DIVERGES from Foundry-default)

**Project convention surveyed across `test/unit/*.t.sol` + `test/integration/*.t.sol`:**
- Happy path: `test_<Scenario>` (e.g., `test_HashParity_StaticFixture`, `test_IsValidSignature_HappyPath`).
- Fuzz: `testFuzz_<Scenario>` (e.g., `testFuzz_HashParity`).
- Revert path: `test_<Scenario>_<RevertReason>` — INLINE suffix, NOT a `test_RevertWhen_` prefix. Examples: `test_AddMarket_NonOwnerReverts`, `test_AddMarket_DuplicateMarketReverts`, `test_Merge_RevertsWhenAdapterUnset`, `test_PauseUserOnExchange_ExchangeNotSet`.

**This is the OPPOSITE of the default Foundry `test_RevertWhen_FunctionName` style.** The pattern-mapping prompt mentions `test_RevertWhen_` as a candidate — the planner MUST use the project's inline `Reverts<Reason>` convention.

**For Phase 5's four canonical tests** (per `05-VALIDATION.md` task IDs):

| Task ID | Test name (project-convention) | Anchor |
|---------|-------------------------------|--------|
| 05-01-01 | `test_BuyFill_FiresHookOnce` | SC #1 (buy hook) |
| 05-01-02 | `test_SellFill_FiresNoHook` | SC #1 (sell hook asymmetry) |
| 05-01-03 | `test_BatchAtomicity` | SC #1(c) (atomicity) |
| 05-01-04 | `test_OrderFilledIsUniversal` | SC #1 (universal observable) |

The validation file already uses these exact names — match them. Suggested extra discovery test from `RESEARCH.md §"Open Questions" Q1`: `test_ComplementaryBuyFill_HookFiresFromTaker` (low-cost belt-and-braces for the direct-peer-to-peer routing variant).

#### G. Core test-body pattern: `vm.recordLogs` + balance snapshot + matchOrders trigger

**Analog gap:** OrderHashParity.t.sol does NOT use `vm.recordLogs` — it only does a single static view call. The new file DIVERGES from the analog here. The pattern to use comes from `RESEARCH.md §"Operator impersonation + matchOrders trigger" (lines 326-343)` + forge-std cheatcode signatures verified at `lib/forge-std/src/Vm.sol:707, 741, 83-90`:

```solidity
// Pattern from RESEARCH.md:334-342 + Vm.sol:707/741.
function _triggerMatchAndCapture(/* args */) internal returns (Vm.Log[] memory logs, VaultBalances memory pre, VaultBalances memory post) {
    pre = _snapshot(address(vault), testYesId, testNoId);
    vm.recordLogs();                               // cheatcode at Vm.sol:741
    vm.prank(POLYGON_V2_OPERATOR);                 // operator-gated per CTFExchange.sol:48,56
    IExchangeV2(POLYGON_CTF_EXCHANGE).matchOrders(
        conditionId, takerOrder, makerOrders, takerFillAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts
    );
    logs = vm.getRecordedLogs();                   // cheatcode at Vm.sol:707
    post = _snapshot(address(vault), testYesId, testNoId);
}
```

**Balance-snapshot helper** per `RESEARCH.md §"Balance-snapshot helper pattern" (lines 380-394)`:
```solidity
struct VaultBalances {
    uint256 pmct;
    uint256 usdce;
    uint256 outcomeYes;
    uint256 outcomeNo;
}
function _snapshot(address who, uint256 yesId, uint256 noId) internal view returns (VaultBalances memory b) {
    b.pmct       = IERC20(POLYGON_PMCT).balanceOf(who);
    b.usdce      = IERC20(POLYGON_USDCE).balanceOf(who);
    b.outcomeYes = IERC1155(POLYGON_CTF).balanceOf(who, yesId);
    b.outcomeNo  = IERC1155(POLYGON_CTF).balanceOf(who, noId);
}
```

**Per-test assertion shape** per `RESEARCH.md §"Recommended Trace-Recording Primitive — Primary"`:
- `test_BuyFill_FiresHookOnce`: `assertEq(vault.hookCallCount(), 1)`; `assertGt(post.outcomeYes, pre.outcomeYes)`; `assertLt(post.pmct, pre.pmct)`; iterate `logs[]` for at least one `OrderFilled` topic-0 with `topics[2] == bytes32(uint256(uint160(address(vault))))` (maker indexed).
- `test_SellFill_FiresNoHook`: `assertEq(vault.hookCallCount(), 0)` — **the load-bearing assertion of the spike**; `assertGt(post.pmct, pre.pmct)`; `assertLt(post.outcomeYes, pre.outcomeYes)`; same `OrderFilled` topic check.

#### H. Order-construction + signature helper

**Source — `test/unit/VaultEip1271.t.sol:74-99`** (`_buildOrder` + `_signedBlob`):
```solidity
function _buildOrder() internal view returns (Order memory o) {
    o = Order({
        salt: 1,
        maker: address(vault),
        signer: address(vault),
        tokenId: YES_ID,
        makerAmount: 1_000_000,
        takerAmount: 2_000_000,
        side: Side.BUY,
        signatureType: SignatureType.POLY_1271,
        timestamp: 1_700_000_000_000, // ms
        metadata: bytes32(0),
        builder: bytes32(0),
        signature: ""
    });
}

function _signedBlob(Order memory o, uint256 privKey) internal view returns (bytes32 h, bytes memory blob) {
    h = OrderHashLib.hashOrder(o, address(exchange), block.chainid);
    (uint8 v, bytes32 r, bytes32 s) = vm.sign(privKey, h);
    bytes memory tkSig = abi.encodePacked(r, s, v);
    blob = abi.encode(o, tkSig);
}
```

**Apply to new file:** Copy this helper VERBATIM with two changes:
1. `address(exchange)` → `POLYGON_CTF_EXCHANGE` (live address, not the mock).
2. Add a `_buildOrder(Side side, uint256 tokenId)` overload so the same helper can build both buy and sell variants for the four tests.

This is the exact V2 11-field shape — same `timestamp/metadata/builder` field ordering, same `signature: ""` empty placeholder for the hash computation.

#### I. Counterparty + pre-funding pattern

**Source — `RESEARCH.md §"Pre-funding outcome tokens via real CTF interaction" (lines 430-443)`** — use a USDC.e whale + real CTF `splitPosition` for sell-side test setup. **Source — `RESEARCH.md §"Pre-funding PMCT via vm.store" (lines 408-413)`** — bypass the `WRAPPER_ROLE`-gated onramp and write the PMCT balance slot directly.

**Slot-derivation caveat** (Assumption A1 + A6 in `RESEARCH.md`): the planner / executor MUST read `lib/solady/src/tokens/ERC20.sol` at plan-time to confirm the `_BALANCE_SLOT_SEED` derivation. If `vm.deal(POLYGON_PMCT, vault, amount)` works (forge-std's `deal` has special-case handling for solady ERC20), prefer that — it's a one-liner. Falls back to `vm.store` against the keccak-derived slot otherwise.

**Operator-discovery fallback** (Assumption A4): if `cast call $EX "isOperator(addr)" $CANDIDATE` returns false for the orchestrator-supplied candidate at the fork block, the test must impersonate the V2 admin and `addOperator(address(this))` at the top of `setUp` — see `RESEARCH.md §"Don't Hand-Roll → Operator impersonation"`.

#### J. Error-handling and assertion style

**Excerpt — `test/integration/OrderHashParity.t.sol:84, 88-89`:**
```solidity
assertEq(local, live, "EIP-712 order hash parity broken (static fixture)");
// …
assertEq(local, V2_STATIC_FIXTURE_EXPECTED_HASH, "OrderHashLib diverges from expected V2 hash");
assertEq(live, V2_STATIC_FIXTURE_EXPECTED_HASH, "Live V2 hashOrder diverges from expected");
```

**Apply to new file:** Every `assertEq` / `assertGt` / `assertLt` / `assertTrue` carries a human-readable failure message describing the load-bearing claim — never bare assertions. Match this discipline across all four tests. Examples per `05-VALIDATION.md` SC anchors:
- `assertEq(vault.hookCallCount(), 0, "SELL fill fired an onERC1155Received callback on vault — asymmetry verdict broken")`
- `assertEq(buyHookCount, 1, "BUY fill did not fire exactly one onERC1155Received callback")`
- `assertTrue(orderFilledFound, "OrderFilled event missing from matchOrders trace — universal signal claim broken")`

#### K. What this file should DIVERGE from the analog on

| Concern | Analog (OrderHashParity.t.sol) | New file (SettlementHookTrace.t.sol) |
|---------|--------------------------------|--------------------------------------|
| Cheatcodes used | `vm.createSelectFork`, `vm.envString` only | ADDS `vm.recordLogs`, `vm.getRecordedLogs`, `vm.prank`, `vm.startPrank`/`stopPrank`, `vm.store` (or `deal`), `vm.sign`, `vm.addr` |
| Imports | `Test`, `OrderHashLib`, `OrderStructs`, `IExchange` | ADDS `Vm` (for `Log[]`), `PolymarketVault` (base for `TracingVault`), `IERC20`, `IERC1155` |
| Vault construction | None — pure view call against live exchange | Full vault wiring (`setPmct` → `setExchange` order critical, per Wave A retrofit) |
| Sub-contracts in file | None | `TracingVault is PolymarketVault` declared INSIDE the .t.sol file (per RESEARCH.md §"Code Examples"); plus a local minimal `interface IExchangeV2 { function matchOrders(...); }` |
| Tx-trigger surface | `view`-only `hashOrder` call | State-changing `matchOrders` call requiring operator impersonation |
| Fuzz | One `testFuzz_HashParity` | None planned — the spike's four tests are scenario-driven, not fuzzed (scenario-shape is the unknown, not input-space coverage) |
| Pre-funding | Not needed | PMCT via `vm.store` / `deal`; outcome tokens via real CTF `splitPosition` impersonating a USDC.e whale |

#### L. Validation profile inheritance

Per `foundry.toml:18` and `:37-40`:
- File MUST be placed under `test/integration/` (auto-excluded from default `forge test` per `no_match_path = "test/integration/**"`).
- The `[profile.integration]` config flips `evm_version = "cancun"` (`foundry.toml:40`) — required for V2's MCOPY bytecode (per 04-V2-DELTA.md §"V2 retrofit Wave C" + commit `3199431`).
- Subagents MUST NOT attempt to run this file — they have no Polygon RPC. The planner's task action ends at "write the file"; orchestrator runs `FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL"`.

---

### File 2: `.planning/phases/05-settlement-mechanics-spike/05-SPIKE-NOTES.md`

**Role:** planning artifact / phase decision document (the spike's load-bearing analytical deliverable beyond the trace test)
**Data flow:** derived from the trace test's runtime output + cloned-V2-source citations + `RESEARCH.md` findings → prescriptions for Phase 5.1's storage primitives + amendment text for Phase 5.1 SC #2.

**Primary analog:** `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md`

#### A. Document header pattern

**Excerpt — `04-V2-DELTA.md:1-15`:**
```markdown
# Phase 4 — V1 → V2 Delta Report

**Author:** Phase researcher
**Date:** 2026-05-23
**Status:** Concrete pre-implementation delta. Phase 4 was built against V1; this report tells the next executor exactly what to change to target V2.

V1 source: `/tmp/poly-research/ctf-exchange/`
V2 source: `/tmp/poly-research/ctf-exchange-v2/`
Project root: `/home/szhygulin/dev/poly-trader-owner-separation/`

V1 mainnet address: `0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E` (archived; does **not** expose POLY_1271)
V2 mainnet address: `0xE111180000d2663C0091e4f400237545B87B996B` (Quantstamp + Cantina, March 2026)
```

**Apply to new file:**
```markdown
# Phase 5 — Settlement-Mechanics Spike Notes

**Author:** Phase executor (derived from `05-RESEARCH.md` + `test/integration/SettlementHookTrace.t.sol` orchestrator run output)
**Date:** 2026-05-23
**Status:** Decision document. Records what the V2 matchOrders fork trace showed and prescribes the storage primitives + ROADMAP amendment text Phase 5.1 must absorb.

V2 source: `/tmp/poly-research/ctf-exchange-v2/`
Project root: `/home/szhygulin/dev/poly-trader-owner-separation/`
V2 mainnet address: `0xE111180000d2663C0091e4f400237545B87B996B`
Trace test: `test/integration/SettlementHookTrace.t.sol`
```

#### B. Numbered section structure (load-bearing — `05-VALIDATION.md` task 05-02-01 grep-asserts `## Hook-Fire Matrix`)

**`04-V2-DELTA.md` section skeleton (sampled from `grep -nE "^#{1,3} " `):**
```
## TL;DR
## 1. Order struct — field-by-field diff
## 2. `ORDER_TYPEHASH` — literal type string
## 3. EIP-712 domain — name, version, separator exposure
## 4. `SignatureType` enum
## 5. EIP-1271 validation flow — `_verifyPoly1271Signature`
## 6. Wrapped collateral layer (PMCT)
### 6.1 The flow
### 6.2 What the vault approves the Exchange to spend
### 6.3 What the vault approves the CTF Adapter to spend
## 7. Cancellation surface
## 8. NegRiskCtfExchangeV2
## 9. Impact on earlier phases
### 9.1 Phase 1 — Vault skeleton + custody
### 9.2 Phase 2 — Market whitelist
### 9.3 Phase 3 — CTF actions
### 9.4 Phase 4 — Order validation (this phase)
### 9.5 Phase 5 — Price band + guardrails
## 10. Risk / audit posture
## 11. What survives unchanged
## 12. Concrete file-by-file change list
## 13. Implementation plan (ordered)
## 14. Verification
```

**Apply to new file — derived from `RESEARCH.md §"Recommended Output Format for `05-SPIKE-NOTES.md`" (lines 568-651)`:**
```
## TL;DR
## 1. Trace Test Setup
### 1.1 Fork block + operator + pre-funding
### 1.2 Synthetic-flow rationale (replay rejected, per RESEARCH.md §"Recommended Replay-vs-Synthetic Strategy")
## 2. Call-Graph: vault-as-BUY maker
### 2.1 ASCII diagram (mirror RESEARCH.md §"System Architecture Diagram" but pruned to the buy path)
### 2.2 Per-fill hook fires (table)
### 2.3 Per-fill events emitted (table)
### 2.4 Balance-delta verdict
## 3. Call-Graph: vault-as-SELL maker
### 3.1 ASCII diagram (sell path)
### 3.2 Per-fill hook fires — ZERO hooks (load-bearing)
### 3.3 Per-fill events emitted
### 3.4 Balance-delta verdict
## 4. Multi-Fill Batch
### 4.1 Atomicity verdict (single tx, N inner calls, all-or-nothing)
### 4.2 Worked example: 3-maker batch with mixed sides
### 4.3 `_settleMakerOrders` 3-phase ordering
## 5. Hook-Fire Matrix      ← grep-asserted by 05-VALIDATION.md task 05-02-01
## 6. Prescriptions for Phase 5.1
### 6.1 Storage primitive: per-epoch net-USDC counter (GRD-01)
### 6.2 Storage primitive: cumulative realized USDC loss (GRD-02)
### 6.3 Where the counters update — `isValidSignature` step 8 vs hook vs off-chain monitor
## 7. Amendment to deferred Phase 5.1 ROADMAP SC #2
## 8. Open Questions Carried Forward (from RESEARCH.md §"Open Questions")
## 9. Phase 5 Plan Handoff
```

The **`## Hook-Fire Matrix`** heading text MUST be exact-substring `## Hook-Fire Matrix` — `05-VALIDATION.md` task 05-02-01 runs `grep -q '## Hook-Fire Matrix'` against this file as the doc-existence check.

#### C. Decision-box / table styling

**Excerpt — `04-V2-DELTA.md:68-77`:** a `| Action | Field | Notes |` table summarizing per-field changes. Same shape for the Hook-Fire Matrix (already pre-formatted in `RESEARCH.md:597-599`):

```markdown
| Side | Asset out (vault loses) | Asset in (vault gains) | Hook on vault? | Canonical signal |
|------|-------------------------|-------------------------|---------------|------------------|
| BUY  | PMCT                    | outcome tokens          | YES (1x per fill, on outcome leg) | `onERC1155Received` + `OrderFilled` |
| SELL | outcome tokens          | PMCT                    | NO            | `OrderFilled` only                 |
```

Use this table verbatim — it is the load-bearing finding of the spike.

#### D. File:line citation discipline (CRITICAL)

**Pattern surveyed across `04-V2-DELTA.md`:** every V2-mechanic claim carries a `/tmp/poly-research/ctf-exchange-v2/src/...:LINE` citation. Examples:
- `(Trading.sol:151-199)`
- `(AssetOperations.sol:25-28)`
- `(Signatures.sol:156-163)`
- `(Events.sol:48-61)`

`05-RESEARCH.md §"Component Responsibilities"` (lines 192-208) carries the same citation style. **Apply VERBATIM:** every claim in 05-SPIKE-NOTES.md MUST cite either (a) a cloned-V2 source line, or (b) a `SettlementHookTrace.t.sol` test-output line, or (c) a `RESEARCH.md` section. Per `RESEARCH.md §"Sources"` (lines 803-822), the line ranges to cite are pre-enumerated — pick the right one per claim.

#### E. Amendment text — the load-bearing prescriptive output

**Source — `RESEARCH.md §"Amendment to deferred Phase 5.1 ROADMAP SC #2" (lines 635-641)`:**

> "The realized-loss counter is updated via owner-only `recordRealizedLoss(uint256)` calls driven by an off-chain `OrderFilled` event monitor. The hook-based path is rejected because PMCT is ERC-20 (no recipient callback) and SELL fills produce zero vault-side hooks (the vault is the ERC-1155 sender on the outcome-token leg). The per-epoch net-USDC cap is enforced on the PRE-trade path inside `isValidSignature` step 8, against the order's `makerAmount`."

Per `05-VALIDATION.md §"Manual-Only Verifications"`, the owner must verify the amendment is **copy-pasteable into the ROADMAP Phase 5.1 entry without further editing.** Wrap the amendment text in a `> blockquote` and a `## 7. Amendment to deferred Phase 5.1 ROADMAP SC #2` section as shown in `RESEARCH.md:635-643`.

#### F. Closing handoff section

**Excerpt — `04-V2-DELTA.md` precedent:** ends with `## 14. Verification` describing what the next phase must do. `04-VERIFICATION.md` line 32-39 is the actual closeout SC-by-SC pass.

**Apply to new file — pattern from `RESEARCH.md:645-650`:**
```markdown
## 9. Phase 5 Plan Handoff

- Trace test confirmed the hook asymmetry (HIGH confidence).
- Storage primitives ready for Phase 5.1 PLAN.md.
- ROADMAP amendment text ready for owner review (Manual-Only Verification — 05-VALIDATION.md).
- No production code changed (SC #3 verified — `git diff --name-only` shows zero `src/**` touches).
```

#### G. What this file should DIVERGE from the analog on

| Concern | Analog (04-V2-DELTA.md) | New file (05-SPIKE-NOTES.md) |
|---------|-------------------------|-------------------------------|
| Direction of comparison | V1 → V2 migration delta (two source trees compared) | V2 settlement mechanics description (single source tree; the comparison is "predicted from source" vs "observed in fork trace") |
| Length | 850+ lines, exhaustive file-by-file change list | Concise — RESEARCH.md already carries the exhaustive cloned-source analysis; SPIKE-NOTES restates the verdict + Phase 5.1 prescriptions |
| Voice | Pre-implementation prescriptive ("the next executor should…") | Post-trace descriptive ("the trace observed…") + Phase 5.1 prescriptive ("Phase 5.1 should…") |
| Sections 12-14 | File-by-file change list + implementation order + verification commands | NOT applicable — there are no `src/**` changes in this phase (SC #3); the "implementation" output of this spike IS the SPIKE-NOTES document itself |
| ASCII diagrams | One large flow diagram | TWO smaller side-specific diagrams (buy + sell), each a pruned subset of `RESEARCH.md §"System Architecture Diagram"` |

---

## Shared Patterns

### Pattern S1: FORK TEST NatSpec banner (subagent network policy)

**Source:** `test/integration/OrderHashParity.t.sol:9-16`
**Apply to:** `SettlementHookTrace.t.sol` `@notice` block (verbatim, only the closing "Closes ROADMAP Phase X criterion" line is per-phase-specific).
**Why load-bearing:** CLAUDE.md "Build, Test & Environment" requires the integration profile constraint to be surfaced in-file so a future reader knows why the file is in `test/integration/` and not `test/unit/`.

### Pattern S2: V2-retrofit setExchange wiring order

**Source:** `test/unit/VaultEip1271.t.sol:57-66`, `test/unit/VaultUserPause.t.sol:60` (V2 retrofit comment), and `04-V2-DELTA.md §6.2`.
**Apply to:** `SettlementHookTrace.t.sol` `setUp()`.
**Rule:** `vault.setPmct(POLYGON_PMCT)` MUST precede `vault.setExchange(POLYGON_CTF_EXCHANGE)`. Same constraint applies to `vault.setCtfAdapter(POLYGON_CTF_ADAPTER)` ordering relative to PMCT.

### Pattern S3: Trading-key PK derivation (deterministic)

**Source:** `test/unit/VaultEip1271.t.sol:35-36, 54`.
**Apply to:** Both new test files (only the .t.sol — the .md doesn't sign anything).
**Excerpt:**
```solidity
uint256 internal constant TK_PRIVKEY = uint256(0xA11CE);
// …
tradingKey = vm.addr(TK_PRIVKEY);
```

### Pattern S4: Cloned-source line citation in NatSpec / markdown

**Source:** `test/unit/VaultUserPause.t.sol:25-28`:
```solidity
///         keys on `msg.sender` (verified
///         `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/UserPausable.sol:27-38`)
```

And `04-V2-DELTA.md` table-cell citations: `(Trading.sol:151-199)`, `(AssetOperations.sol:25-28)`.

**Apply to:** Every load-bearing claim in both new files. The planner SHOULD enumerate, in the PLAN.md `<read_first>` block, the exact `/tmp/poly-research/ctf-exchange-v2/src/...` line ranges the executor will cite — `RESEARCH.md §"Sources"` (lines 803-815) is the master list.

### Pattern S5: Hook-Fire Matrix table (load-bearing, grep-asserted)

**Source:** Pre-formatted in `RESEARCH.md:597-599`. Identical shape to `04-V2-DELTA.md:68-77` (per-field change table) and `04-VERIFICATION.md:91-97` (per-SC verification table).
**Apply to:** `05-SPIKE-NOTES.md §5` only. The `## Hook-Fire Matrix` heading text is grep-asserted by `05-VALIDATION.md` task 05-02-01.

### Pattern S6: Test-method naming (project-convention, NOT Foundry-default)

**Source:** Survey of `test/unit/*.t.sol` + `test/integration/*.t.sol`. Project uses `test_<Scenario>` (happy / generic) and `test_<Scenario>_<RevertReason>` (revert) — NOT `test_RevertWhen_<FunctionName>`.
**Apply to:** `SettlementHookTrace.t.sol` exclusively. The four core test names are pre-named in `05-VALIDATION.md` (rows 05-01-01 .. 05-01-04) and the planner MUST use those names verbatim.

### Pattern S7: Project-constraints surface in the file's header

**Source:** `test/integration/OrderHashParity.t.sol:9-16` calls out the subagent-network constraint inline. `test/unit/VaultUserPause.t.sol:12-32` carries an unusually long `@notice` describing WHAT is being proved + WHY each part is load-bearing.
**Apply to:** `SettlementHookTrace.t.sol` @notice MUST explicitly surface (a) "FORK TEST — DO NOT RUN IN SUBAGENT CONTEXT" banner, (b) the V2 retrofit context (PMCT not USDC, V2 not V1), (c) the asymmetry verdict the test is built to expose.

---

## No Analog Found

**None.** Both files have closely-matched analogs in the repo. The trace test has ONE divergence from its analog (it ADDS `vm.recordLogs` + balance-snapshot + an in-file `TracingVault` subclass that the analog does not need) — this is documented under Pattern Assignment §K above.

---

## Concrete File Paths the Planner Will Quote

`<read_first>` block files (read before drafting tasks):
- `/home/szhygulin/dev/poly-trader-owner-separation/test/integration/OrderHashParity.t.sol` (lines 1-130 — primary .t.sol analog)
- `/home/szhygulin/dev/poly-trader-owner-separation/test/unit/VaultEip1271.t.sol` (lines 25-99 — setUp + helpers)
- `/home/szhygulin/dev/poly-trader-owner-separation/test/unit/VaultUserPause.t.sol` (lines 11-60 — NatSpec discipline + V2 retrofit comment)
- `/home/szhygulin/dev/poly-trader-owner-separation/foundry.toml` (lines 18, 37-40 — integration profile config)
- `/home/szhygulin/dev/poly-trader-owner-separation/lib/openzeppelin-contracts/contracts/token/ERC1155/utils/ERC1155Holder.sol` (lines 23-31 — virtual hook surface, assumption A5 confirmed)
- `/home/szhygulin/dev/poly-trader-owner-separation/lib/forge-std/src/Vm.sol` (lines 83-90 `Log` struct; lines 707/741 `getRecordedLogs`/`recordLogs`)
- `/home/szhygulin/dev/poly-trader-owner-separation/.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md` (header + numbered section structure; §6 PMCT layer)
- `/home/szhygulin/dev/poly-trader-owner-separation/.planning/phases/04-eip-1271-clob-order-validation/04-VERIFICATION.md` (lines 32-100 — SC closeout discipline)
- `/home/szhygulin/dev/poly-trader-owner-separation/.planning/phases/05-settlement-mechanics-spike/05-RESEARCH.md` (entire — all section-numbered citations for SPIKE-NOTES content)
- `/home/szhygulin/dev/poly-trader-owner-separation/.planning/phases/05-settlement-mechanics-spike/05-VALIDATION.md` (lines 38-48 — per-task verification map drives the four test names)

V2 cloned-source files (read for citation, do NOT copy verbatim):
- `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Trading.sol` (lines 78-147, 151-199, 204-254, 390-444, 446-476, 482-506, 508-537, 593-608)
- `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/AssetOperations.sol` (lines 25-38)
- `/tmp/poly-research/ctf-exchange-v2/src/exchange/libraries/TransferHelper.sol` (lines 14-25, 33-35)
- `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Signatures.sol` (lines 156-163)
- `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Events.sol` (lines 13-14, 28-39, 48-61)
- `/tmp/poly-research/ctf-exchange-v2/src/collateral/CollateralToken.sol` (lines 34-250 — confirm solady ERC20 callback-free)

---

## Metadata

**Analog search scope:**
- `/home/szhygulin/dev/poly-trader-owner-separation/test/` (10 unit + 3 invariant + 1 integration file scanned)
- `/home/szhygulin/dev/poly-trader-owner-separation/.planning/phases/04-eip-1271-clob-order-validation/` (15 files scanned; 04-V2-DELTA.md selected as primary analog for 05-SPIKE-NOTES.md)
- `/home/szhygulin/dev/poly-trader-owner-separation/foundry.toml` (profile-shape constraints)
- `/home/szhygulin/dev/poly-trader-owner-separation/lib/openzeppelin-contracts/contracts/token/ERC1155/utils/ERC1155Holder.sol` (override-virtuality, assumption A5)
- `/home/szhygulin/dev/poly-trader-owner-separation/lib/forge-std/src/Vm.sol` (cheatcode signatures)

**Files scanned:** ~30

**Pattern extraction date:** 2026-05-23

**Confidence:** HIGH for both files — both have direct analogs in the repo with closely-matched roles and data flows. The trace test's load-bearing divergence (recording logs + hook capture, not done by any existing test) is well-documented by `RESEARCH.md §"Code Examples"` and the cited forge-std cheatcode signatures.

## PATTERN MAPPING COMPLETE
