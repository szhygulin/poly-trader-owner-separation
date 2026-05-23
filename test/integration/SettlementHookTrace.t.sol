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

    // ---------- canonical tests (bodies filled in Task 2 / Task 3) ----------

    /// @notice BUY-side fill from the vault as POLY_1271 maker. Asserts the
    ///         vault's `onERC1155Received` hook fired exactly once (the
    ///         outcome-token leg routes through the vault as recipient),
    ///         outcome balance increased, PMCT balance decreased, and an
    ///         `OrderFilled` event with maker == vault was emitted. Cite
    ///         RESEARCH.md §"Pattern 1" + Trading.sol:482-506 for the
    ///         buy-side hook.
    function test_BuyFill_FiresHookOnce() public {
        // Body filled in Task 2
        vm.skip(true);
    }

    /// @notice SELL-side fill — THE LOAD-BEARING TEST. Asserts the vault's
    ///         hook count remains ZERO: PMCT is callback-free (solady
    ///         ERC-20) on the inbound leg, and the vault is the *sender*
    ///         (not recipient) on the outcome-token leg, so no
    ///         `onERC1155Received` fires. A hook-based Phase 5.1 counter
    ///         would miss every vault sell. Cite RESEARCH.md §"Pattern 2"
    ///         + Trading.sol:508-537 + AssetOperations.sol:30-34.
    function test_SellFill_FiresNoHook() public {
        // Body filled in Task 2
        vm.skip(true);
    }

    /// @notice Multi-maker batch atomicity. Proves a deliberate revert on
    ///         fill N unwinds fills 0..N-1 in the same transaction — the
    ///         Phase 5.1 counter can rely on tx-granularity, not per-fill
    ///         granularity. Cite RESEARCH.md §"Pitfall 3" + Trading.sol:390-444
    ///         (no try/catch in `_settleMakerOrders`).
    function test_BatchAtomicity() public {
        // Body filled in Task 3
        vm.skip(true);
    }

    /// @notice `OrderFilled` universality. Proves the event fires per
    ///         maker-fill regardless of side or routing — the canonical
    ///         Phase 5.1 signal. Cite RESEARCH.md §"Architectural
    ///         Responsibility Map" row 5 + Events.sol:48-61.
    function test_OrderFilledIsUniversal() public {
        // Body filled in Task 3
        vm.skip(true);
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
