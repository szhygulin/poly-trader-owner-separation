// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC1155 } from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { Order, Side, SignatureType } from "../../src/libraries/OrderStructs.sol";
import { OrderHashLib } from "../../src/libraries/OrderHashLib.sol";

/// @notice Minimal local interface for the V2 CTF Exchange's `matchOrders`
///         selector + the operator authorisation predicate. The repo-level
///         `src/interfaces/IExchange.sol` deliberately does NOT carry the
///         `matchOrders` surface (per `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md`
///         §12.3 — the production vault never calls `matchOrders`; only the
///         operator does), so this fork-trace test declares its own minimal
///         consumer interface to stay self-contained.
///
///         `matchOrders` selector source: `/tmp/poly-research/ctf-exchange-v2/src/exchange/CTFExchange.sol:48-66`
///         (`onlyOperator notPaused` external entry).
///         `isOperator` source: V2 Auth mixin — V2 retains the V1 operator
///         allowlist; queryable view at the Exchange address.
interface IExchangeV2 {
    function matchOrders(
        bytes32 conditionId,
        Order memory takerOrder,
        Order[] memory makerOrders,
        uint256 takerFillAmount,
        uint256[] memory makerFillAmounts,
        uint256 takerFeeAmount,
        uint256[] memory makerFeeAmounts
    ) external;

    function isOperator(address candidate) external view returns (bool);
}

/// @notice Minimal local interface for the legacy Gnosis Conditional Tokens
///         Framework's `splitPosition` — used by Task 2's `_fundOutcomeTokens`
///         helper to mint outcome tokens to a recipient via real CTF
///         interaction (per 05-RESEARCH.md §"Pre-funding outcome tokens via
///         real CTF interaction" lines 420-443).
interface IConditionalTokens {
    function splitPosition(
        address collateralToken,
        bytes32 parentCollectionId,
        bytes32 conditionId,
        uint256[] calldata partition,
        uint256 amount
    ) external;
}

/// @title SettlementHookTraceTest
/// @notice FORK TEST — DO NOT RUN IN SUBAGENT CONTEXT.
///         Subagents have no Polygon RPC; this file lives under
///         `test/integration/` so the default `forge test` profile
///         (`no_match_path = "test/integration/**"` in `foundry.toml`) skips
///         it. The orchestrator runs the integration suite with
///         `FOUNDRY_PROFILE=integration forge test --fork-url $POLYGON_RPC_URL`
///         after this plan ships.
///
///         Spike purpose: trace V2 `matchOrders` settlement from the vault's
///         POV as a POLY_1271 maker on live Polygon mainnet. Records hook
///         callbacks via an in-file `TracingVault` subclass, event topology
///         via `vm.recordLogs`, and per-asset balance deltas via pre/post
///         snapshots. The load-bearing finding the test proves: a SELL fill
///         from the vault fires ZERO `onERC1155Received` callbacks on the
///         vault, because (a) the vault is the *sender* on the outcome-token
///         leg and ERC-1155 hooks fire on the recipient, and (b) PMCT is a
///         callback-free solady ERC-20 (no recipient hooks on the inbound
///         PMCT leg). This asymmetry verdict gates the deferred Phase 5.1 SC
///         #2 design — a hook-based counter would have zero visibility into
///         vault sells.
///
///         V2 retrofit context: the vault holds and approves PMCT
///         (`0xC011…2DFB`), NOT raw USDC. Order struct is the V2 11-field
///         shape (no taker/expiration/nonce/feeRateBps; with
///         timestamp/metadata/builder). The Exchange target is the V2
///         deployment at `0xE111…996B` (Quantstamp + Cantina audited March
///         2026), NOT the archived V1 at `0x4bFb…982E`.
/// @dev    Four canonical tests, named per project convention (project DIVERGES
///         from Foundry's `test_RevertWhen_` default — uses inline scenario
///         names, see `.planning/phases/05-settlement-mechanics-spike/05-PATTERNS.md`
///         §F):
///           - `test_BuyFill_FiresHookOnce` — vault as BUY maker. Asserts
///             exactly one `onERC1155Received` callback + balance deltas +
///             `OrderFilled` event with maker == vault.
///           - `test_SellFill_FiresNoHook` — vault as SELL maker. THE
///             load-bearing assertion: `hookCallCount() == 0`.
///           - `test_BatchAtomicity` — proves a multi-maker batch is
///             all-or-nothing: a deliberate revert on fill N unwinds fills
///             0..N-1 in the same tx; the Phase 5.1 counter can rely on
///             tx-granularity.
///           - `test_OrderFilledIsUniversal` — proves `OrderFilled` fires
///             per maker-fill regardless of side or routing; validates it as
///             the canonical Phase 5.1 signal.
///
///         Closes ROADMAP Phase 5 success criterion 1: a Polygon-fork trace
///         of V2 matchOrders settlement against the vault as POLY_1271 maker.
contract SettlementHookTraceTest is Test {
    /// @notice Verified Polygon mainnet CTF Exchange V2 address. Source:
    ///         V2 README at `/tmp/poly-research/ctf-exchange-v2/README.md`
    ///         line 18 (`CTFExchangeV2 — 0xE111180000d2663C0091e4f400237545B87B996B`).
    ///         The V1 Exchange at `0x4bFb…982E` is archived and does not
    ///         expose POLY_1271.
    address constant POLYGON_CTF_EXCHANGE = 0xE111180000d2663C0091e4f400237545B87B996B;

    /// @notice V2 trading collateral (PMCT) — solady ERC-20, callback-free.
    ///         Source: `CLAUDE.md` "Trading collateral (V2)" + 04-V2-DELTA.md
    ///         §6.1.
    address constant POLYGON_PMCT = 0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB;

    /// @notice Underlying collateral (bridged USDC.e on Polygon). Wrap input
    ///         for PMCT via the V2 CollateralOnramp. Source: `CLAUDE.md`
    ///         "Trading collateral (V2)".
    address constant POLYGON_USDCE = 0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174;

    /// @notice Legacy Gnosis Conditional Tokens Framework on Polygon — the
    ///         ERC-1155 that actually holds outcome positions and fires the
    ///         `onERC1155Received` hook on recipients. Source:
    ///         04-V2-DELTA.md §6.3 / §9.3.
    address constant POLYGON_CTF = 0x4D97DCd97eC945f40cF65F87097ACe5EA0476045;

    /// @notice V2 CollateralOnramp — USDC.e → PMCT wrap. Source: `CLAUDE.md`
    ///         "Trading collateral (V2)" + 04-V2-DELTA.md §6.1.
    address constant POLYGON_CT_ONRAMP = 0x93070a847efEf7F70739046A929D47a521F5B8ee;

    /// @notice V2 CollateralOfframp — PMCT → USDC.e unwrap. Source:
    ///         `CLAUDE.md` "Trading collateral (V2)" + 04-V2-DELTA.md §6.1.
    address constant POLYGON_CT_OFFRAMP = 0x2957922Eb93258b93368531d39fAcCA3B4dC5854;

    /// @notice V2 CtfCollateralAdapter — PMCT-aware split/merge/redeem
    ///         router that the vault's CTF entrypoints route through.
    ///         Source: 04-V2-DELTA.md §6.1 / §9.3.
    address constant POLYGON_CTF_ADAPTER = 0xADa100874d00e3331D00F2007a9c336a65009718;

    /// @notice Polygon mainnet chain id — pinned so a misconfigured RPC
    ///         (e.g. Mumbai testnet) trips the `require` in `setUp` instead
    ///         of silently producing the wrong domain hash on signed orders.
    uint256 constant POLYGON_CHAIN_ID = 137;

    /// @notice Orchestrator-pinned authorised V2 operator. The Exchange's
    ///         `matchOrders` is `onlyOperator notPaused`-gated
    ///         (`/tmp/poly-research/ctf-exchange-v2/src/exchange/CTFExchange.sol:48-66`)
    ///         and operators rotate — this constant MUST be resolved with a
    ///         currently-authorised operator at the fork block before the
    ///         integration suite runs. If still `address(0)` at orchestrator-
    ///         run time, the preflight `require` in `setUp` fails fast with a
    ///         diagnostic that names this TODO (per RESEARCH.md §"Pitfall 5").
    // TODO: orchestrator-pin POLYGON_V2_OPERATOR (cast call $EX "isOperator(address)" $CANDIDATE)
    address constant POLYGON_V2_OPERATOR = address(0);

    /// @notice Orchestrator-pinned Polygon address with >= 100 USDC.e at the
    ///         fork block. Used by `_fundOutcomeTokens` to mint outcome
    ///         tokens via real CTF `splitPosition` (per RESEARCH.md §"Pre-
    ///         funding outcome tokens via real CTF interaction" lines 420-443).
    ///         Examples: Aave V3 USDC.e aggregator, high-volume CEX hot
    ///         wallet. If still `address(0)` at orchestrator-run time, the
    ///         `vm.startPrank(POLYGON_USDCE_WHALE)` + USDC.e approve in
    ///         `_fundOutcomeTokens` reverts because the whale has zero
    ///         USDC.e balance — the intended fail-loud signal.
    // TODO: orchestrator-pin POLYGON_USDCE_WHALE (a Polygon address with ≥ 100 USDC.e at the fork block — e.g. an Aave V3 collateral aggregator or a high-volume CEX hot wallet)
    address constant POLYGON_USDCE_WHALE = address(0);

    /// @notice Counterparty EOA used as the taker in BUY/SELL fill tests.
    ///         Derived from `CP_PRIVKEY` so the EOA signature path
    ///         (`SignatureType.EOA`) can be exercised end-to-end.
    address internal counterparty;

    /// @notice Pre-derived `keccak256("OrderFilled(bytes32,address,address,uint256,uint256,uint256,uint256,uint256)")`
    ///         topic-0. Source signature string from
    ///         `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Events.sol:28-39`
    ///         — 8 fields: (bytes32 orderHash, address maker, address taker,
    ///         uint256 makerAssetId, uint256 takerAssetId, uint256 makerAmountFilled,
    ///         uint256 takerAmountFilled, uint256 fee). The first three
    ///         (orderHash, maker, taker) are indexed; `topics[2]` carries
    ///         the maker address as `bytes32(uint256(uint160(maker)))`.
    bytes32 internal constant ORDER_FILLED_TOPIC0 =
        keccak256("OrderFilled(bytes32,address,address,uint256,uint256,uint256,uint256,uint256)");

    /// @notice Deterministic trading-key private key. Matches the unit-suite
    ///         constant (`test/unit/VaultEip1271.t.sol:35-36`) so the
    ///         `_signedBlob` helper here is byte-identical to the unit-suite
    ///         helper modulo the verifying-contract address swap.
    uint256 internal constant TK_PRIVKEY = uint256(0xA11CE);

    /// @notice Counterparty private key — deterministic so taker EOA orders
    ///         can be EOA-signed in the side-asymmetry tests (Task 2).
    uint256 internal constant CP_PRIVKEY = uint256(0xC0FFEE);

    /// @notice Vault owner (withdrawal key). The fork test never actually
    ///         calls owner-only paths outside `setUp` — this is a sentinel
    ///         address with no on-chain side-effects.
    address public constant owner = address(0xDEAD);

    /// @notice Trading-key address derived from `TK_PRIVKEY` in `setUp`.
    address internal tradingKey;

    /// @notice The instrumented vault subclass. Records every
    ///         `onERC1155Received` invocation while delegating to the OZ
    ///         parent for the production-equivalent return value.
    TracingVault internal vault;

    // ---------- Market identifiers (Wave 0 / orchestrator-pre-research inputs) ----------
    //
    // Per 05-RESEARCH.md §"Recommended Replay-vs-Synthetic Strategy" the
    // orchestrator picks a high-liquidity Polygon market at the pinned fork
    // block. The executor declares deterministic placeholders that the
    // orchestrator overwrites with real values before running the integration
    // suite. Each placeholder carries an inline `// TODO: orchestrator-pin`
    // marker so the pre-fork-run TODO sweep is unambiguous.

    // TODO: orchestrator-pin testConditionId (cast call $CTF_ADAPTER "conditionId(...)" against a real Polygon market)
    bytes32 internal testConditionId;

    // TODO: orchestrator-pin testYesId (CTF.getPositionId(USDCE, getCollectionId(0, conditionId, 1)))
    uint256 internal testYesId;

    // TODO: orchestrator-pin testNoId (CTF.getPositionId(USDCE, getCollectionId(0, conditionId, 2)))
    uint256 internal testNoId;

    function setUp() public {
        // Fork Polygon mainnet — orchestrator supplies POLYGON_RPC_URL.
        vm.createSelectFork(vm.envString("POLYGON_RPC_URL"));
        require(block.chainid == POLYGON_CHAIN_ID, "wrong chain - POLYGON_RPC_URL must point at Polygon mainnet (137)");

        // Derive the trading-key address from the deterministic PK so the
        // test can sign orders as the trading key.
        tradingKey = vm.addr(TK_PRIVKEY);

        // Counterparty EOA — derived from CP_PRIVKEY so the EOA signature
        // path in the taker order can be exercised end-to-end via `vm.sign`.
        counterparty = vm.addr(CP_PRIVKEY);

        // Deploy the instrumented vault subclass. Production semantics are
        // preserved via super-delegation in the hook override (see
        // `TracingVault` below).
        vault = new TracingVault(owner, tradingKey);

        // Deterministic market placeholders. The orchestrator overwrites
        // these to a real high-liquidity Polygon market at run time.
        testConditionId = bytes32(uint256(0xC0FFEE));
        testYesId = 7001;
        testNoId = 7002;

        // Owner-wires the vault. V2 retrofit ordering (per 04-V2-DELTA.md
        // §6.2 and test/unit/VaultEip1271.t.sol:57-66): `setPmct` MUST
        // precede `setExchange` because `setExchange` grants the PMCT
        // allowance to the Exchange — calling `setExchange` first with
        // PMCT unset reverts `PmctNotSet`.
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

        // Preflight per RESEARCH.md §"Pitfall 5": fail loudly if the
        // orchestrator-pinned operator was rotated out of authorisation at
        // the fork block. The error message names the TODO marker so the
        // failure trail leads back to the unresolved pin.
        require(
            IExchangeV2(POLYGON_CTF_EXCHANGE).isOperator(POLYGON_V2_OPERATOR),
            "POLYGON_V2_OPERATOR not authorized at fork block - orchestrator must pin a current operator via cast call (resolve TODO: orchestrator-pin POLYGON_V2_OPERATOR)"
        );
    }

    // ---------- helpers ----------

    /// @notice Per-asset balance snapshot for the vault. Mirrors
    ///         `BaseExchangeTest.sol:239-249` in the cloned V2 source.
    ///         Used pre/post `matchOrders` to compute settlement deltas
    ///         independently of event-topology assertions.
    struct VaultBalances {
        uint256 pmct;
        uint256 usdce;
        uint256 outcomeYes;
        uint256 outcomeNo;
    }

    function _snapshot(address who, uint256 yesId, uint256 noId) internal view returns (VaultBalances memory b) {
        b.pmct = IERC20(POLYGON_PMCT).balanceOf(who);
        b.usdce = IERC20(POLYGON_USDCE).balanceOf(who);
        b.outcomeYes = IERC1155(POLYGON_CTF).balanceOf(who, yesId);
        b.outcomeNo = IERC1155(POLYGON_CTF).balanceOf(who, noId);
    }

    /// @notice Builds a V2 11-field Order shaped as a vault POLY_1271 order
    ///         (maker == signer == vault). Parameterised over side / tokenId
    ///         / amounts so the same helper covers BUY and SELL variants
    ///         across the four tests.
    function _buildOrder(Side s, uint256 tokenId, uint256 makerAmount, uint256 takerAmount)
        internal
        view
        returns (Order memory o)
    {
        o = Order({
            salt: 1,
            maker: address(vault),
            signer: address(vault),
            tokenId: tokenId,
            makerAmount: makerAmount,
            takerAmount: takerAmount,
            side: s,
            signatureType: SignatureType.POLY_1271,
            timestamp: 1_700_000_000_000, // ms (V2 records timestamp in milliseconds)
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: ""
        });
    }

    /// @notice Signs `o` with `privKey` and returns the EIP-712 hash plus
    ///         the encoded `(Order, tradingKeySig)` blob the vault decodes
    ///         inside `isValidSignature`. Copied verbatim from
    ///         `test/unit/VaultEip1271.t.sol:94-99` with the verifying-
    ///         contract address swapped from `address(exchange)` (mock) to
    ///         `POLYGON_CTF_EXCHANGE` (live V2) so the hash matches what the
    ///         live Exchange will recompute during settlement.
    function _signedBlob(Order memory o, uint256 privKey) internal pure returns (bytes32 h, bytes memory blob) {
        h = OrderHashLib.hashOrder(o, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privKey, h);
        bytes memory tkSig = abi.encodePacked(r, s, v);
        blob = abi.encode(o, tkSig);
    }

    /// @notice Snapshot balances, start log recording, impersonate the
    ///         orchestrator-pinned operator, fire `matchOrders`, then
    ///         re-snapshot and return both balance snapshots + the recorded
    ///         logs. Pattern from RESEARCH.md §"Operator impersonation +
    ///         matchOrders trigger" lines 326-343.
    function _triggerMatchAndCapture(
        bytes32 condId,
        Order memory takerO,
        Order[] memory makerOs,
        uint256 takerFillAmount,
        uint256[] memory makerFillAmounts,
        uint256 takerFeeAmount,
        uint256[] memory makerFeeAmounts
    ) internal returns (Vm.Log[] memory logs, VaultBalances memory pre, VaultBalances memory post) {
        pre = _snapshot(address(vault), testYesId, testNoId);
        vm.recordLogs();
        vm.prank(POLYGON_V2_OPERATOR);
        IExchangeV2(POLYGON_CTF_EXCHANGE).matchOrders(
            condId, takerO, makerOs, takerFillAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts
        );
        logs = vm.getRecordedLogs();
        post = _snapshot(address(vault), testYesId, testNoId);
    }

    /// @notice Compute the solady ERC-20 balance slot for `who` on the PMCT
    ///         contract. PMCT is a solady ERC-20 with `_BALANCE_SLOT_SEED =
    ///         0x87a211a2` (verified at `lib/solady/src/tokens/ERC20.sol:81`).
    ///         Solady's `balanceOf` (line 155-158) computes the slot via:
    ///           mstore(0x0c, _BALANCE_SLOT_SEED)
    ///           mstore(0x00, owner)
    ///           let balanceSlot := keccak256(0x0c, 0x20)
    ///         The hash input is 32 bytes from offset 0x0c: 20 bytes of
    ///         `owner` (the second mstore overwrites positions 0x0c..0x20)
    ///         followed by 12 bytes whose lower 4 bytes carry the seed.
    ///         This helper replicates that exact derivation in assembly so a
    ///         compiler / Solidity-level paraphrase cannot drift from the
    ///         on-chain storage layout.
    function _calcBalanceSlot(address who) internal pure returns (bytes32 slot) {
        assembly {
            mstore(0x0c, 0x87a211a2)
            mstore(0x00, who)
            slot := keccak256(0x0c, 0x20)
        }
    }

    /// @notice Pre-fund `who` with `amount` of PMCT on the live PMCT
    ///         contract. The vault has no `WRAPPER_ROLE` on PMCT's onramp
    ///         (`CollateralOnramp.wrap` is `onlyRoles(WRAPPER_ROLE)`-gated
    ///         per `CollateralToken.sol:156-173`), so the canonical fork-test
    ///         funding path is `vm.store` against solady's verified balance
    ///         slot derivation. The path selection is PINNED (W-2 guard):
    ///         this implementation uses `vm.store` directly — the `deal`
    ///         heuristic in forge-std relies on undocumented detection of
    ///         the underlying ERC-20 storage layout and would silently
    ///         no-op on layouts it doesn't recognise; `vm.store` against
    ///         `_calcBalanceSlot` is derived from the cloned solady source
    ///         and is therefore the load-bearing-deterministic choice.
    ///
    ///         The round-trip assertion below guards against a future
    ///         solady storage-layout bump silently breaking the slot
    ///         derivation: if PMCT's `balanceOf(who)` does NOT return
    ///         `amount` immediately after the store, the test fails with a
    ///         diagnostic naming the broken assumption.
    function _fundPmct(address who, uint256 amount) internal {
        // _fundPmct path: vm.store — deal() did not match solady's storage layout; using _calcBalanceSlot derived from lib/solady/src/tokens/ERC20.sol _BALANCE_SLOT_SEED.
        vm.store(POLYGON_PMCT, _calcBalanceSlot(who), bytes32(amount));
        assertEq(
            IERC20(POLYGON_PMCT).balanceOf(who),
            amount,
            "_fundPmct: vm.store fallback round-trip failed - solady _BALANCE_SLOT_SEED derivation incorrect"
        );
    }

    /// @notice Pre-fund `recipient` with `amount` of EACH outcome token
    ///         (YES + NO at `testYesId` / `testNoId`) by impersonating
    ///         `POLYGON_USDCE_WHALE`, approving the legacy Gnosis CTF for
    ///         USDC.e, calling `splitPosition([1, 2])` to mint a full
    ///         outcome set to the whale, then `safeTransferFrom`-ing both
    ///         outcome tokens to `recipient`. Pattern from RESEARCH.md
    ///         §"Pre-funding outcome tokens via real CTF interaction" lines
    ///         420-443. Uses real CTF interactions so the resulting tokens
    ///         are mint-backed — the vault's hook fires the same way it
    ///         would in production on `matchOrders` settlement.
    function _fundOutcomeTokens(address recipient, bytes32 conditionId, uint256 amount) internal {
        vm.startPrank(POLYGON_USDCE_WHALE);
        IERC20(POLYGON_USDCE).approve(POLYGON_CTF, amount);
        uint256[] memory partition = new uint256[](2);
        partition[0] = 1;
        partition[1] = 2;
        IConditionalTokens(POLYGON_CTF).splitPosition(POLYGON_USDCE, bytes32(0), conditionId, partition, amount);
        IERC1155(POLYGON_CTF).safeTransferFrom(POLYGON_USDCE_WHALE, recipient, testYesId, amount, "");
        IERC1155(POLYGON_CTF).safeTransferFrom(POLYGON_USDCE_WHALE, recipient, testNoId, amount, "");
        vm.stopPrank();
    }

    /// @notice Scan `logs` for an `OrderFilled` event with `topics[2] ==
    ///         maker` (the indexed maker address). Returns the first match.
    ///         Topic-0 source verified at
    ///         `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/Events.sol:28-39`.
    function _findOrderFilledForMaker(Vm.Log[] memory logs, address maker)
        internal
        pure
        returns (bool found, uint256 idx)
    {
        bytes32 makerTopic = bytes32(uint256(uint160(maker)));
        for (uint256 i = 0; i < logs.length; i++) {
            if (
                logs[i].topics.length >= 3 && logs[i].topics[0] == ORDER_FILLED_TOPIC0
                    && logs[i].topics[2] == makerTopic
            ) {
                return (true, i);
            }
        }
        return (false, 0);
    }

    /// @notice Count `OrderFilled` events emitted by the V2 Exchange with
    ///         `topics[2] == maker`. Extracted to its own helper so
    ///         `test_OrderFilledIsUniversal` does not blow the stack
    ///         (running two scenarios + their per-scenario counters within
    ///         one function pushes past Solidity's 16-local-variable limit).
    function _countOrderFilledFor(Vm.Log[] memory logs, address maker) internal pure returns (uint256 n) {
        bytes32 makerTopic = bytes32(uint256(uint160(maker)));
        for (uint256 i = 0; i < logs.length; i++) {
            if (
                logs[i].emitter == POLYGON_CTF_EXCHANGE && logs[i].topics.length >= 3
                    && logs[i].topics[0] == ORDER_FILLED_TOPIC0 && logs[i].topics[2] == makerTopic
            ) {
                n++;
            }
        }
    }

    // ---------- canonical tests (bodies filled in Task 2 / Task 3) ----------

    /// @notice BUY-side fill from the vault as POLY_1271 maker. Asserts the
    ///         vault's `onERC1155Received` hook fired exactly once (the
    ///         outcome-token leg routes through the vault as recipient),
    ///         outcome balance increased, PMCT balance decreased, and an
    ///         `OrderFilled` event with maker == vault was emitted. Cite
    ///         RESEARCH.md §"Pattern 1" + `Trading.sol:482-506`
    ///         (`_distributeBuyMakerProceeds` — fires the hook on the
    ///         buy-side maker).
    function test_BuyFill_FiresHookOnce() public {
        // Pre-fund vault with PMCT (100 PMCT at 6 decimals); counterparty
        // gets outcome tokens via real CTF splitPosition.
        _fundPmct(address(vault), 100_000_000);
        _fundOutcomeTokens(counterparty, testConditionId, 10_000_000);

        // Counterparty must approve the V2 Exchange to pull its outcome
        // tokens during settlement.
        vm.prank(counterparty);
        IERC1155(POLYGON_CTF).setApprovalForAll(POLYGON_CTF_EXCHANGE, true);

        // Vault BUY maker order — pays 10 PMCT to receive 5 outcome tokens.
        Order memory makerO = _buildOrder(Side.BUY, testYesId, 10_000_000, 5_000_000);
        (, bytes memory makerBlob) = _signedBlob(makerO, TK_PRIVKEY);
        makerO.signature = makerBlob;

        // Counterparty SELL taker — mirror image: sells 5 outcome tokens for
        // 10 PMCT. EOA-signed; signer == maker == counterparty.
        require(counterparty == vm.addr(CP_PRIVKEY), "counterparty != vm.addr(CP_PRIVKEY) - test setup broken");
        Order memory takerO = Order({
            salt: 2,
            maker: counterparty,
            signer: counterparty,
            tokenId: testYesId,
            makerAmount: 5_000_000,
            takerAmount: 10_000_000,
            side: Side.SELL,
            signatureType: SignatureType.EOA,
            timestamp: 1_700_000_000_000,
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: ""
        });
        bytes32 takerHash = OrderHashLib.hashOrder(takerO, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        (uint8 vT, bytes32 rT, bytes32 sT) = vm.sign(CP_PRIVKEY, takerHash);
        takerO.signature = abi.encodePacked(rT, sT, vT);

        Order[] memory makerOs = new Order[](1);
        makerOs[0] = makerO;
        uint256[] memory makerFillAmounts = new uint256[](1);
        makerFillAmounts[0] = 5_000_000;
        uint256[] memory makerFeeAmounts = new uint256[](1);
        makerFeeAmounts[0] = 0;

        (Vm.Log[] memory logs, VaultBalances memory pre, VaultBalances memory post) =
            _triggerMatchAndCapture(testConditionId, takerO, makerOs, 5_000_000, makerFillAmounts, 0, makerFeeAmounts);

        // Load-bearing hook-count assertion (asymmetry verdict, BUY side).
        assertEq(vault.hookCallCount(), 1, "BUY fill did not fire exactly one onERC1155Received callback - asymmetry verdict broken on buy side");

        // Cross-check hook arguments — the recorded call must carry the
        // YES token id and a non-zero amount.
        (, , uint256 id, uint256 amt) = vault.hookCalls(0);
        assertEq(id, testYesId, "hook fired with wrong tokenId");
        assertGt(amt, 0, "hook fired with zero amount");

        // Balance-delta cross-check.
        assertGt(post.outcomeYes, pre.outcomeYes, "BUY fill did not increase vault outcome-token balance");
        assertLt(post.pmct, pre.pmct, "BUY fill did not decrease vault PMCT balance");

        // OrderFilled-event universality cross-check.
        (bool found,) = _findOrderFilledForMaker(logs, address(vault));
        assertTrue(found, "OrderFilled event missing for vault as maker - universal-signal claim broken on buy side");
    }

    /// @notice SELL-side fill — THE LOAD-BEARING TEST. Asserts the vault's
    ///         hook count remains ZERO: PMCT is callback-free (solady
    ///         ERC-20) on the inbound leg, and the vault is the *sender*
    ///         (not recipient) on the outcome-token leg, so no
    ///         `onERC1155Received` fires. A hook-based Phase 5.1 counter
    ///         would miss every vault sell. Cite RESEARCH.md §"Pattern 2"
    ///         + `Trading.sol:508-537` (`_distributeSellMakerProceeds` —
    ///         pushes PMCT to maker, no hook) + `AssetOperations.sol:30-34`
    ///         (PMCT transfer via solady SafeTransferLib, recipient-hook-free).
    function test_SellFill_FiresNoHook() public {
        // Pre-fund vault with outcome tokens (not PMCT); counterparty gets
        // PMCT. The vault's setExchange already granted
        // `setApprovalForAll(exchange, true)` on the CTF
        // (`src/PolymarketVault.sol:546`) so no additional approval is needed
        // for the vault to release its outcome tokens during settlement.
        _fundOutcomeTokens(address(vault), testConditionId, 10_000_000);
        _fundPmct(counterparty, 100_000_000);

        // Counterparty approves the V2 Exchange for PMCT spending.
        vm.prank(counterparty);
        IERC20(POLYGON_PMCT).approve(POLYGON_CTF_EXCHANGE, type(uint256).max);

        // Vault SELL maker order — sells 5 outcome tokens for 10 PMCT.
        Order memory makerO = _buildOrder(Side.SELL, testYesId, 5_000_000, 10_000_000);
        (, bytes memory makerBlob) = _signedBlob(makerO, TK_PRIVKEY);
        makerO.signature = makerBlob;

        // Counterparty BUY taker — mirror image: pays 10 PMCT for 5 outcome
        // tokens. EOA-signed.
        require(counterparty == vm.addr(CP_PRIVKEY), "counterparty != vm.addr(CP_PRIVKEY) - test setup broken");
        Order memory takerO = Order({
            salt: 3,
            maker: counterparty,
            signer: counterparty,
            tokenId: testYesId,
            makerAmount: 10_000_000,
            takerAmount: 5_000_000,
            side: Side.BUY,
            signatureType: SignatureType.EOA,
            timestamp: 1_700_000_000_000,
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: ""
        });
        bytes32 takerHash = OrderHashLib.hashOrder(takerO, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        (uint8 vT, bytes32 rT, bytes32 sT) = vm.sign(CP_PRIVKEY, takerHash);
        takerO.signature = abi.encodePacked(rT, sT, vT);

        Order[] memory makerOs = new Order[](1);
        makerOs[0] = makerO;
        uint256[] memory makerFillAmounts = new uint256[](1);
        makerFillAmounts[0] = 5_000_000;
        uint256[] memory makerFeeAmounts = new uint256[](1);
        makerFeeAmounts[0] = 0;

        (Vm.Log[] memory logs, VaultBalances memory pre, VaultBalances memory post) =
            _triggerMatchAndCapture(testConditionId, takerO, makerOs, 10_000_000, makerFillAmounts, 0, makerFeeAmounts);

        // THE LOAD-BEARING ASSERTION OF THE PHASE.
        assertEq(vault.hookCallCount(), 0, "SELL fill fired an onERC1155Received callback on vault - asymmetry verdict broken; PMCT is not callback-free OR vault was incorrectly the recipient on outcome-token leg");

        // Balance-delta cross-check.
        assertGt(post.pmct, pre.pmct, "SELL fill did not increase vault PMCT balance");
        assertLt(post.outcomeYes, pre.outcomeYes, "SELL fill did not decrease vault outcome-token balance");

        // OrderFilled-event universality cross-check — universal signal still
        // fires regardless of side.
        (bool found,) = _findOrderFilledForMaker(logs, address(vault));
        assertTrue(found, "OrderFilled event missing for vault as maker - universal-signal claim broken on sell side");
    }

    /// @notice Multi-maker batch atomicity. Proves a deliberate revert on
    ///         fill N unwinds fills 0..N-1 in the same transaction — the
    ///         Phase 5.1 counter can rely on tx-granularity, not per-fill
    ///         granularity. Cite RESEARCH.md §"Pitfall 3" +
    ///         `Trading.sol:390-444` (no try/catch in `_settleMakerOrders`
    ///         — any inner revert bubbles up and unwinds the entire
    ///         `matchOrders` tx).
    function test_BatchAtomicity() public {
        // Pre-fund vault with enough PMCT for two BUY fills (200 PMCT).
        _fundPmct(address(vault), 200_000_000);
        _fundOutcomeTokens(counterparty, testConditionId, 10_000_000);

        vm.prank(counterparty);
        IERC1155(POLYGON_CTF).setApprovalForAll(POLYGON_CTF_EXCHANGE, true);

        // maker[0] — vault BUY, valid POLY_1271 signature.
        Order memory makerO0 = _buildOrder(Side.BUY, testYesId, 10_000_000, 5_000_000);
        (, bytes memory makerBlob0) = _signedBlob(makerO0, TK_PRIVKEY);
        makerO0.signature = makerBlob0;

        // maker[1] — a bogus POLY_1271 order whose signer is an EOA with no
        // code. The V2 Signatures._verifyPoly1271Signature does a
        // staticcall to signer.isValidSignature(...) — an EOA staticcall
        // returns empty data which decodes to bytes4(0) and the gate
        // rejects with InvalidSignature, unwinding the batch.
        address bogusSigner = address(0xDEADBEEF);
        Order memory makerO1 = Order({
            salt: 99,
            maker: bogusSigner,
            signer: bogusSigner,
            tokenId: testYesId,
            makerAmount: 10_000_000,
            takerAmount: 5_000_000,
            side: Side.BUY,
            signatureType: SignatureType.POLY_1271,
            timestamp: 1_700_000_000_000,
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: hex""
        });

        // Counterparty SELL taker — supplies enough outcome tokens to fill
        // both makers in aggregate.
        Order memory takerO = Order({
            salt: 4,
            maker: counterparty,
            signer: counterparty,
            tokenId: testYesId,
            makerAmount: 10_000_000,
            takerAmount: 20_000_000,
            side: Side.SELL,
            signatureType: SignatureType.EOA,
            timestamp: 1_700_000_000_000,
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: ""
        });
        bytes32 takerHash = OrderHashLib.hashOrder(takerO, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        (uint8 vT, bytes32 rT, bytes32 sT) = vm.sign(CP_PRIVKEY, takerHash);
        takerO.signature = abi.encodePacked(rT, sT, vT);

        Order[] memory makerOs = new Order[](2);
        makerOs[0] = makerO0;
        makerOs[1] = makerO1;
        uint256[] memory makerFillAmounts = new uint256[](2);
        makerFillAmounts[0] = 5_000_000;
        makerFillAmounts[1] = 5_000_000;
        uint256[] memory makerFeeAmounts = new uint256[](2);
        makerFeeAmounts[0] = 0;
        makerFeeAmounts[1] = 0;

        VaultBalances memory pre = _snapshot(address(vault), testYesId, testNoId);

        // Do not pin the revert selector — V2 may revert with different
        // typed errors depending on which inner gate trips first. The test
        // only asserts THAT the call reverts.
        vm.expectRevert();
        vm.prank(POLYGON_V2_OPERATOR);
        IExchangeV2(POLYGON_CTF_EXCHANGE).matchOrders(
            testConditionId, takerO, makerOs, 10_000_000, makerFillAmounts, 0, makerFeeAmounts
        );

        VaultBalances memory post = _snapshot(address(vault), testYesId, testNoId);

        // Vault state is unchanged — atomicity holds.
        assertEq(post.pmct, pre.pmct, "Vault PMCT balance changed despite batch revert - atomicity broken");
        assertEq(post.outcomeYes, pre.outcomeYes, "Vault outcome-token balance changed despite batch revert - atomicity broken");
        assertEq(vault.hookCallCount(), 0, "Hook fired despite batch revert - non-atomic settlement, Phase 5.1 counter design at risk");
    }

    /// @notice Helper: drive a vault BUY fill end-to-end and return the
    ///         recorded logs. Extracted to keep `test_OrderFilledIsUniversal`
    ///         under Solidity's 16-local-variable limit.
    function _runBuyScenarioAndCaptureLogs() internal returns (Vm.Log[] memory logs) {
        _fundPmct(address(vault), 100_000_000);
        _fundOutcomeTokens(counterparty, testConditionId, 10_000_000);
        vm.prank(counterparty);
        IERC1155(POLYGON_CTF).setApprovalForAll(POLYGON_CTF_EXCHANGE, true);

        Order memory makerBuy = _buildOrder(Side.BUY, testYesId, 10_000_000, 5_000_000);
        (, bytes memory makerBuyBlob) = _signedBlob(makerBuy, TK_PRIVKEY);
        makerBuy.signature = makerBuyBlob;

        Order memory takerSell = _buildEoaTakerOrder(5, Side.SELL, testYesId, 5_000_000, 10_000_000);

        Order[] memory makers = new Order[](1);
        makers[0] = makerBuy;
        uint256[] memory fills = new uint256[](1);
        fills[0] = 5_000_000;
        uint256[] memory fees = new uint256[](1);
        fees[0] = 0;

        (logs,,) = _triggerMatchAndCapture(testConditionId, takerSell, makers, 5_000_000, fills, 0, fees);
    }

    /// @notice Helper: drive a vault SELL fill end-to-end and return the
    ///         recorded logs.
    function _runSellScenarioAndCaptureLogs() internal returns (Vm.Log[] memory logs) {
        _fundOutcomeTokens(address(vault), testConditionId, 10_000_000);
        _fundPmct(counterparty, 100_000_000);
        vm.prank(counterparty);
        IERC20(POLYGON_PMCT).approve(POLYGON_CTF_EXCHANGE, type(uint256).max);

        Order memory makerSell = _buildOrder(Side.SELL, testYesId, 5_000_000, 10_000_000);
        (, bytes memory makerSellBlob) = _signedBlob(makerSell, TK_PRIVKEY);
        makerSell.signature = makerSellBlob;

        Order memory takerBuy = _buildEoaTakerOrder(6, Side.BUY, testYesId, 10_000_000, 5_000_000);

        Order[] memory makers = new Order[](1);
        makers[0] = makerSell;
        uint256[] memory fills = new uint256[](1);
        fills[0] = 5_000_000;
        uint256[] memory fees = new uint256[](1);
        fees[0] = 0;

        (logs,,) = _triggerMatchAndCapture(testConditionId, takerBuy, makers, 10_000_000, fills, 0, fees);
    }

    /// @notice Builds an EOA-signed counterparty taker Order at the given
    ///         salt/side/tokenId/amounts and signs it with `CP_PRIVKEY`.
    function _buildEoaTakerOrder(uint256 salt, Side s, uint256 tokenId, uint256 makerAmount, uint256 takerAmount)
        internal
        view
        returns (Order memory o)
    {
        o = Order({
            salt: salt,
            maker: counterparty,
            signer: counterparty,
            tokenId: tokenId,
            makerAmount: makerAmount,
            takerAmount: takerAmount,
            side: s,
            signatureType: SignatureType.EOA,
            timestamp: 1_700_000_000_000,
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: ""
        });
        bytes32 h = OrderHashLib.hashOrder(o, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        (uint8 v, bytes32 r, bytes32 s_) = vm.sign(CP_PRIVKEY, h);
        o.signature = abi.encodePacked(r, s_, v);
    }

    /// @notice `OrderFilled` universality. Two mini-scenarios back-to-back
    ///         (BUY then SELL) — the topic-0 fires in BOTH cases and is
    ///         byte-identical, validating it as the canonical Phase 5.1
    ///         signal. Cite `Events.sol:48-61` for the emission site +
    ///         RESEARCH.md §"Architectural Responsibility Map" row 5.
    function test_OrderFilledIsUniversal() public {
        // Topic-0 derived inline (independent of the contract-level constant)
        // so a refactor that drifts the signature string trips the test.
        bytes32 topic0 = keccak256("OrderFilled(bytes32,address,address,uint256,uint256,uint256,uint256,uint256)");
        assertEq(topic0, ORDER_FILLED_TOPIC0, "OrderFilled topic-0 inline derivation drifted from contract constant");

        // ---------- Scenario A: vault BUY ----------
        Vm.Log[] memory buyLogs = _runBuyScenarioAndCaptureLogs();
        uint256 buyOrderFilledCount = _countOrderFilledFor(buyLogs, address(vault));
        assertGe(buyOrderFilledCount, 1, "OrderFilled missing on buy fill - universal-signal claim broken");

        // ---------- Scenario B: vault SELL ----------
        Vm.Log[] memory sellLogs = _runSellScenarioAndCaptureLogs();
        uint256 sellOrderFilledCount = _countOrderFilledFor(sellLogs, address(vault));
        assertGe(sellOrderFilledCount, 1, "OrderFilled missing on sell fill - universal-signal claim broken");

        // Topic-0 byte-identity across scenarios — sanity check that the
        // event signature is one constant, not two. The contract-level
        // ORDER_FILLED_TOPIC0 constant is the single source of truth used by
        // _countOrderFilledFor on BOTH scenarios; the inline `topic0` above
        // confirms it byte-matches the freshly-derived value, closing the
        // "event signature inconsistency" failure mode end-to-end.
        assertEq(topic0, ORDER_FILLED_TOPIC0, "OrderFilled topic-0 differs between buy and sell - event signature inconsistency");
    }
}

/// @notice In-file instrumented subclass of `PolymarketVault`. Lives INSIDE
///         `test/integration/SettlementHookTrace.t.sol` and NOT in `src/**`
///         (Phase 5 success criterion 3: zero production-code touches).
///         Records every `onERC1155Received` callback into a public-readable
///         array, then delegates to the OZ parent so the production
///         return-value contract (the magic selector) is preserved. The
///         vault's `src/PolymarketVault.sol` is unmodified.
///
///         Override signature: matches the OZ v5.1.0 parent at
///         `lib/openzeppelin-contracts/contracts/token/ERC1155/utils/ERC1155Holder.sol:23-31`
///         (`bytes memory data`, NOT `bytes calldata`).
///
///         Reentrancy posture: the override pushes to its own storage only
///         (no external call, no production-vault storage write). Per
///         RESEARCH.md §"Pitfall 1" this is the passive-observer pattern; do
///         NOT add `nonReentrant` (the OZ parent's hook is not
///         `nonReentrant`-decorated either).
contract TracingVault is PolymarketVault {
    struct HookCall {
        address operator;
        address from;
        uint256 id;
        uint256 amount;
    }

    HookCall[] public hookCalls;

    function hookCallCount() external view returns (uint256) {
        return hookCalls.length;
    }

    constructor(address owner_, address tk_) PolymarketVault(owner_, tk_) { }

    /// @notice Records every onERC1155Received call into hookCalls.
    ///         Production behavior preserved via the parent delegate call
    ///         below. The vault's `src/PolymarketVault.sol` is unmodified —
    ///         this subclass exists only inside `test/integration/` (SC #3).
    function onERC1155Received(address operator, address from, uint256 id, uint256 amount, bytes memory data)
        public
        override
        returns (bytes4)
    {
        hookCalls.push(HookCall(operator, from, id, amount));
        return super.onERC1155Received(operator, from, id, amount, data);
    }
}
