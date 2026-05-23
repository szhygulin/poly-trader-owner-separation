// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { IERC1271 } from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { Order, Side, SignatureType } from "../../src/libraries/OrderStructs.sol";
import { OrderHashLib } from "../../src/libraries/OrderHashLib.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockExchange } from "./mocks/MockExchange.sol";

/// @title VaultLossGuardrailsTest
/// @notice Unit suite for the Phase 5.1 loss-guardrail surface added to
///         `PolymarketVault` by Plan 01. Covers every owner-only setter
///         (non-owner revert + owner success + emitted event), the
///         `recordFillSettlement` replay map, the breaker auto-trip + reset
///         cycle, and every isValidSignature step-8 sub-step (8a breaker,
///         8b zero-amount, 8c price-band Side-branched, 8d epoch cap with
///         lazy view-only rollover). Also includes the load-bearing
///         "owner-withdrawal succeeds when breaker is tripped" regression
///         (WTHD-01) and a Phase-4 happy-path regression that confirms the
///         9-step isValidSignature flow is byte-compatible after the
///         step-8 extension.
/// @dev    Self-contained — does NOT extend `VaultEip1271Test` (follows
///         the `VaultUserPause.t.sol` separation precedent). The setUp +
///         helpers mirror `VaultEip1271Test` byte-for-byte so the order
///         hashes match the Exchange's recipe and the trading-key sigs
///         recover under the same EIP-712 domain.
contract VaultLossGuardrailsTest is Test {
    PolymarketVault internal vault;
    MockConditionalTokens internal ctf;
    MockERC20 internal usdc;
    MockERC20 internal pmct;
    MockExchange internal exchange;

    address internal owner = makeAddr("owner");
    address internal attacker = makeAddr("attacker");

    // Trading key derived from a fixed private key so we can sign as it.
    uint256 internal constant TK_PRIVKEY = uint256(0xA11CE);
    address internal tradingKey;

    // One whitelisted binary market.
    bytes32 internal constant CONDITION = bytes32(uint256(0xC0FFEE));
    uint256 internal constant YES_ID = 7001;
    uint256 internal constant NO_ID = 7002;
    uint256 internal constant UNLISTED_TOKEN = 0xDEAD;

    // EIP-1271 magic value the success path returns.
    bytes4 internal constant MAGIC = 0x1626ba7e;
    bytes4 internal constant NOT_MAGIC = bytes4(0);

    function setUp() public {
        usdc = new MockERC20();
        pmct = new MockERC20();
        ctf = new MockConditionalTokens();
        exchange = new MockExchange();

        tradingKey = vm.addr(TK_PRIVKEY);
        vault = new PolymarketVault(owner, tradingKey);

        vm.startPrank(owner);
        vault.addMarket(CONDITION, YES_ID, NO_ID);
        vault.setCollateral(address(usdc));
        vault.setConditionalTokens(address(ctf));
        // V2 retrofit: PMCT must be configured before setExchange.
        vault.setPmct(address(pmct));
        vault.setExchange(address(exchange));
        vm.stopPrank();
    }

    // ---------- helpers (mirror VaultEip1271.t.sol) ----------

    /// @dev Builds a default-valid Order for the configured vault. V2
    ///      11-field shape. Default impliedBps = 1_000_000 * 10000 / 2_000_000 = 5000.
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

    /// @dev Signs `o` with `privKey`, returns the EIP-712 hash and the encoded
    ///      `(Order, tradingKeySig)` blob the vault decodes inside
    ///      `isValidSignature`.
    function _signedBlob(Order memory o, uint256 privKey) internal view returns (bytes32 h, bytes memory blob) {
        h = OrderHashLib.hashOrder(o, address(exchange), block.chainid);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privKey, h);
        bytes memory tkSig = abi.encodePacked(r, s, v);
        blob = abi.encode(o, tkSig);
    }

    // ============================================================
    // Section A — setEpochCap
    // ============================================================

    function test_SetEpochCap_NonOwner_Reverts() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setEpochCap(1);
    }

    function test_SetEpochCap_OwnerSets_StorageMutates() public {
        vm.prank(owner);
        vault.setEpochCap(1000);
        assertEq(vault.epochCap(), 1000, "epochCap not updated");
    }

    function test_SetEpochCap_EmitsEvent() public {
        vm.expectEmit(true, true, true, true, address(vault));
        emit PolymarketVault.EpochCapSet(0, 1000);
        vm.prank(owner);
        vault.setEpochCap(1000);
    }

    // ============================================================
    // Section B — setEpochLength (D-03 clean-state)
    // ============================================================

    function test_SetEpochLength_NonOwner_Reverts() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setEpochLength(3600);
    }

    function test_SetEpochLength_OwnerSets_StorageMutates_ZerosAccumulator() public {
        // Prime the accumulator first via recordFillSettlement (threshold left at 0
        // so no breaker trip).
        vm.startPrank(owner);
        vault.setEpochLength(3600); // give the epoch a non-zero length
        vault.recordFillSettlement(100, 0, keccak256("seed"));
        vm.stopPrank();

        (, uint64 lengthBefore, uint128 netBefore) = vault.epochState();
        assertEq(lengthBefore, 3600, "precondition: length not set");
        assertEq(netBefore, 100, "precondition: accumulator not primed");

        vm.warp(block.timestamp + 60); // advance time so startTime change is observable
        uint64 expectedStart = uint64(block.timestamp);

        vm.prank(owner);
        vault.setEpochLength(7200);

        (uint64 startAfter, uint64 lengthAfter, uint128 netAfter) = vault.epochState();
        assertEq(startAfter, expectedStart, "startTime not reset to block.timestamp");
        assertEq(lengthAfter, 7200, "length not updated");
        assertEq(netAfter, 0, "netDeployed not zeroed");
    }

    function test_SetEpochLength_EmitsEvent() public {
        vm.expectEmit(true, true, true, true, address(vault));
        emit PolymarketVault.EpochReset(0, 7200, uint64(block.timestamp));
        vm.prank(owner);
        vault.setEpochLength(7200);
    }

    // ============================================================
    // Section C — setLossThreshold (D-04 lock)
    // ============================================================

    function test_SetLossThreshold_NonOwner_Reverts() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setLossThreshold(500e6);
    }

    function test_SetLossThreshold_OwnerSets_StorageMutates() public {
        vm.prank(owner);
        vault.setLossThreshold(500e6);
        (, uint128 t) = vault.lossState();
        assertEq(t, 500e6, "threshold not updated");
    }

    function test_SetLossThreshold_EmitsEvent() public {
        vm.expectEmit(true, true, true, true, address(vault));
        emit PolymarketVault.LossThresholdSet(0, 500e6);
        vm.prank(owner);
        vault.setLossThreshold(500e6);
    }

    function test_SetLossThreshold_DoesNotAutoClearTrippedBreaker() public {
        vm.startPrank(owner);
        vault.setLossThreshold(100);
        vault.recordFillSettlement(0, 200, keccak256("trip"));
        vm.stopPrank();
        assertTrue(vault.lossBreakerTripped(), "precondition: breaker not tripped");

        vm.prank(owner);
        vault.setLossThreshold(10_000);

        // D-04: threshold change does NOT clear the tripped flag.
        assertTrue(vault.lossBreakerTripped(), "threshold change auto-cleared the breaker");
    }

    // ============================================================
    // Section D — setPriceBand (validation + opt-in)
    // ============================================================

    function test_SetPriceBand_NonOwner_Reverts() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setPriceBand(YES_ID, 100, 9000);
    }

    function test_SetPriceBand_RejectsZeroTokenId() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ZeroTokenId.selector);
        vault.setPriceBand(0, 100, 9000);
    }

    function test_SetPriceBand_RejectsUpperOver10000() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(PolymarketVault.PriceBandInvalid.selector, uint64(100), uint64(10001)));
        vault.setPriceBand(YES_ID, 100, 10001);
    }

    function test_SetPriceBand_RejectsLowerOverUpper() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(PolymarketVault.PriceBandInvalid.selector, uint64(9000), uint64(1000)));
        vault.setPriceBand(YES_ID, 9000, 1000);
    }

    function test_SetPriceBand_OwnerSets_StorageMutates() public {
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 1000, 9000);
        (uint64 lo, uint64 hi, bool cfg) = vault.priceBand(YES_ID);
        assertEq(lo, 1000, "lowerBp wrong");
        assertEq(hi, 9000, "upperBp wrong");
        assertTrue(cfg, "configured not flipped");
    }

    function test_SetPriceBand_AllowsEqualBounds() public {
        // Locked-price band: lowerBp == upperBp permitted.
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 5000, 5000);
        (uint64 lo, uint64 hi, bool cfg) = vault.priceBand(YES_ID);
        assertEq(lo, 5000);
        assertEq(hi, 5000);
        assertTrue(cfg);
    }

    function test_SetPriceBand_EmitsEvent() public {
        vm.expectEmit(true, true, true, true, address(vault));
        emit PolymarketVault.PriceBandSet(YES_ID, 1000, 9000);
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 1000, 9000);
    }

    // ============================================================
    // Section E — setMarketBand (D-02 convenience + atomic both-or-neither)
    // ============================================================

    function test_SetMarketBand_NonOwner_Reverts() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setMarketBand(CONDITION, 100, 9000, 100, 9000);
    }

    function test_SetMarketBand_RejectsUnknownCondition() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.setMarketBand(bytes32(uint256(0xDEAD)), 100, 9000, 100, 9000);
    }

    function test_SetMarketBand_OwnerSets_BothTokensWritten() public {
        vm.prank(owner);
        vault.setMarketBand(CONDITION, 1000, 9000, 2000, 8000);

        (uint64 yLo, uint64 yHi, bool yCfg) = vault.priceBand(YES_ID);
        assertEq(yLo, 1000, "YES lo wrong");
        assertEq(yHi, 9000, "YES hi wrong");
        assertTrue(yCfg, "YES not configured");

        (uint64 nLo, uint64 nHi, bool nCfg) = vault.priceBand(NO_ID);
        assertEq(nLo, 2000, "NO lo wrong");
        assertEq(nHi, 8000, "NO hi wrong");
        assertTrue(nCfg, "NO not configured");
    }

    function test_SetMarketBand_EmitsTwoEvents_YesFirst() public {
        vm.recordLogs();
        vm.prank(owner);
        vault.setMarketBand(CONDITION, 1000, 9000, 2000, 8000);

        Vm.Log[] memory logs = vm.getRecordedLogs();
        // Filter PriceBandSet events (topic0 == keccak256 of the event sig).
        bytes32 priceBandSetSig = keccak256("PriceBandSet(uint256,uint64,uint64)");
        uint256 found = 0;
        uint256 yesIdx = type(uint256).max;
        uint256 noIdx = type(uint256).max;
        for (uint256 i = 0; i < logs.length; ++i) {
            if (logs[i].topics.length > 0 && logs[i].topics[0] == priceBandSetSig) {
                if (uint256(logs[i].topics[1]) == YES_ID && yesIdx == type(uint256).max) {
                    yesIdx = i;
                } else if (uint256(logs[i].topics[1]) == NO_ID && noIdx == type(uint256).max) {
                    noIdx = i;
                }
                ++found;
            }
        }
        assertEq(found, 2, "expected exactly two PriceBandSet events");
        assertTrue(yesIdx != type(uint256).max, "YES event missing");
        assertTrue(noIdx != type(uint256).max, "NO event missing");
        assertLt(yesIdx, noIdx, "YES event was not emitted before NO event");
    }

    function test_SetMarketBand_RejectsInvalidYesBand() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(PolymarketVault.PriceBandInvalid.selector, uint64(9000), uint64(1000)));
        vault.setMarketBand(CONDITION, 9000, 1000, 100, 200);
    }

    function test_SetMarketBand_RejectsInvalidNoBand() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(PolymarketVault.PriceBandInvalid.selector, uint64(9000), uint64(1000)));
        vault.setMarketBand(CONDITION, 100, 200, 9000, 1000);
    }

    // ============================================================
    // Section F — recordFillSettlement (D-01 single)
    // ============================================================

    function test_RecordFillSettlement_NonOwner_Reverts() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.recordFillSettlement(100, 0, keccak256("x"));
    }

    function test_RecordFillSettlement_AdvancesCounters() public {
        vm.startPrank(owner);
        vault.setEpochCap(10_000);
        vault.recordFillSettlement(100, 50, keccak256("h1"));
        vm.stopPrank();

        (,, uint128 net) = vault.epochState();
        (uint128 loss,) = vault.lossState();
        assertEq(net, 100, "netDeployed not advanced");
        assertEq(loss, 50, "realizedLoss not advanced");
    }

    function test_RecordFillSettlement_EmitsEvent() public {
        bytes32 h = keccak256("h-emit");
        vm.expectEmit(true, true, true, true, address(vault));
        emit PolymarketVault.FillSettlementRecorded(h, 100, 50, 100, 50);
        vm.prank(owner);
        vault.recordFillSettlement(100, 50, h);
    }

    function test_RecordFillSettlement_ReplayReverts() public {
        bytes32 h = keccak256("dup");
        vm.startPrank(owner);
        vault.recordFillSettlement(100, 0, h);
        vm.expectRevert(abi.encodeWithSelector(PolymarketVault.FillAlreadyRecorded.selector, h));
        vault.recordFillSettlement(100, 0, h);
        vm.stopPrank();
    }

    function test_RecordFillSettlement_LazyMutatingRollover() public {
        // setEpochLength(3600) primes startTime = block.timestamp, length = 3600.
        vm.startPrank(owner);
        vault.setEpochLength(3600);
        vault.recordFillSettlement(100, 0, keccak256("h1"));
        vm.stopPrank();

        (,, uint128 netBefore) = vault.epochState();
        assertEq(netBefore, 100, "precondition");

        // Warp past the epoch boundary.
        vm.warp(block.timestamp + 3601);
        uint64 expectedNewStart = uint64(block.timestamp);

        vm.prank(owner);
        vault.recordFillSettlement(50, 0, keccak256("h2"));

        // Mutating lazy rollover MUST have zeroed netDeployed before adding 50 —
        // accumulator should be 50, NOT 150.
        (uint64 startAfter,, uint128 netAfter) = vault.epochState();
        assertEq(netAfter, 50, "lazy mutating rollover did not zero netDeployed before add");
        assertEq(startAfter, expectedNewStart, "lazy mutating rollover did not reset startTime");
    }

    // ============================================================
    // Section G — recordFillSettlements (D-01 batched)
    // ============================================================

    function test_RecordFillSettlements_NonOwner_Reverts() public {
        uint256[] memory d = new uint256[](1);
        uint256[] memory l = new uint256[](1);
        bytes32[] memory h = new bytes32[](1);
        d[0] = 1;
        l[0] = 0;
        h[0] = keccak256("h");
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.recordFillSettlements(d, l, h);
    }

    function test_RecordFillSettlements_LengthMismatchReverts() public {
        uint256[] memory d = new uint256[](2);
        uint256[] memory l = new uint256[](3);
        bytes32[] memory h = new bytes32[](3);
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ArrayLengthMismatch.selector);
        vault.recordFillSettlements(d, l, h);
    }

    function test_RecordFillSettlements_AdvancesPerElement() public {
        uint256[] memory d = new uint256[](3);
        uint256[] memory l = new uint256[](3);
        bytes32[] memory h = new bytes32[](3);
        d[0] = 10;
        d[1] = 20;
        d[2] = 30;
        l[0] = 1;
        l[1] = 2;
        l[2] = 3;
        h[0] = keccak256("b1");
        h[1] = keccak256("b2");
        h[2] = keccak256("b3");

        vm.prank(owner);
        vault.recordFillSettlements(d, l, h);

        (,, uint128 net) = vault.epochState();
        (uint128 loss,) = vault.lossState();
        assertEq(net, 60, "netDeployed != sum of deltas");
        assertEq(loss, 6, "realizedLoss != sum of deltas");
    }

    function test_RecordFillSettlements_IntraBatchDuplicateReverts() public {
        bytes32 hA = keccak256("A");
        bytes32 hB = keccak256("B");
        uint256[] memory d = new uint256[](3);
        uint256[] memory l = new uint256[](3);
        bytes32[] memory h = new bytes32[](3);
        d[0] = 1;
        d[1] = 1;
        d[2] = 1;
        l[0] = 0;
        l[1] = 0;
        l[2] = 0;
        h[0] = hA;
        h[1] = hB;
        h[2] = hA; // duplicate on the third element

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(PolymarketVault.FillAlreadyRecorded.selector, hA));
        vault.recordFillSettlements(d, l, h);
    }

    // ============================================================
    // Section H — resetLossBreaker (D-04)
    // ============================================================

    function test_ResetLossBreaker_NonOwner_Reverts() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.resetLossBreaker();
    }

    function test_ResetLossBreaker_ClearsState_PreservesThreshold() public {
        // Trip the breaker.
        vm.startPrank(owner);
        vault.setLossThreshold(100);
        vault.recordFillSettlement(0, 200, keccak256("trip"));
        vm.stopPrank();
        assertTrue(vault.lossBreakerTripped(), "precondition: not tripped");
        (uint128 lossBefore, uint128 thresholdBefore) = vault.lossState();
        assertEq(lossBefore, 200);
        assertEq(thresholdBefore, 100);

        // Reset.
        vm.prank(owner);
        vault.resetLossBreaker();

        (uint128 lossAfter, uint128 thresholdAfter) = vault.lossState();
        assertEq(lossAfter, 0, "realizedLoss not zeroed");
        assertFalse(vault.lossBreakerTripped(), "tripped flag not cleared");
        // D-04: threshold PERSISTS across reset.
        assertEq(thresholdAfter, 100, "threshold was modified by reset");
    }

    function test_ResetLossBreaker_EmitsEvent() public {
        vm.startPrank(owner);
        vault.setLossThreshold(100);
        vault.recordFillSettlement(0, 200, keccak256("trip-e"));
        vm.stopPrank();

        vm.expectEmit(true, true, true, true, address(vault));
        emit PolymarketVault.LossBreakerReset(uint64(block.timestamp), 200);
        vm.prank(owner);
        vault.resetLossBreaker();
    }

    function test_ResetLossBreaker_CanReTrip() public {
        // Trip → reset → trip again on a fresh loss that re-crosses the
        // (persisting) threshold. LossBreakerTripped MUST emit again.
        vm.startPrank(owner);
        vault.setLossThreshold(100);
        vault.recordFillSettlement(0, 200, keccak256("trip-1"));
        vault.resetLossBreaker();
        assertFalse(vault.lossBreakerTripped(), "precondition: reset did not clear");

        // After reset, threshold still 100. A loss of 150 re-trips.
        vm.expectEmit(true, true, true, true, address(vault));
        emit PolymarketVault.LossBreakerTripped(uint128(150), uint128(100));
        vault.recordFillSettlement(0, 150, keccak256("trip-2"));
        vm.stopPrank();

        assertTrue(vault.lossBreakerTripped(), "breaker not re-tripped");
    }

    // ============================================================
    // Section I — Step 8a: circuit breaker (GRD-02 + D-06 ordering)
    // ============================================================

    /// @notice Step 8a: with the breaker tripped, an otherwise-valid order
    ///         returns NOT_MAGIC. The order is well-formed (passes steps 1-7
    ///         and would pass 8b/8c/8d) — the only difference is the
    ///         lossBreakerTripped flag.
    function test_Step8a_BreakerTripped_RejectsAllSigs() public {
        vm.startPrank(owner);
        vault.setLossThreshold(100);
        vault.recordFillSettlement(0, 150, keccak256("seed-trip"));
        vm.stopPrank();
        assertTrue(vault.lossBreakerTripped(), "precondition: breaker not tripped");

        Order memory o = _buildOrder();
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, NOT_MAGIC, "tripped breaker did not reject");
    }

    /// @notice Step 8a — load-bearing WTHD-01 regression. With the breaker
    ///         tripped, the owner's withdrawERC20 path MUST succeed: the
    ///         breaker gates TRADING (isValidSignature), NOT WITHDRAWAL.
    ///         A regression that adds a `whenBreakerNotTripped` gate to
    ///         withdrawERC20 fails this test cleanly.
    function test_Step8a_BreakerTripped_OwnerWithdrawSucceeds() public {
        // Trip the breaker.
        vm.startPrank(owner);
        vault.setLossThreshold(100);
        vault.recordFillSettlement(0, 150, keccak256("trip-w"));
        vm.stopPrank();
        assertTrue(vault.lossBreakerTripped(), "precondition: breaker not tripped");

        // Fund the vault with USDC the owner can recover.
        usdc.mint(address(vault), 1_000_000);

        // Owner withdraws — must NOT revert.
        vm.prank(owner);
        vault.withdrawERC20(IERC20(address(usdc)), owner, 1_000_000);
        assertEq(usdc.balanceOf(owner), 1_000_000, "owner did not receive withdrawal");
        assertEq(usdc.balanceOf(address(vault)), 0, "vault still holds collateral");
    }

    // ============================================================
    // Section J — Step 8b: zero-amount guard (Pitfall 2)
    // ============================================================

    function test_Step8b_ZeroMakerAmount_RejectsCleanly() public view {
        Order memory o = _buildOrder();
        o.makerAmount = 0;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        // Wrap in staticcall to assert the function did NOT revert (Pitfall 2).
        (bool ok, bytes memory ret) =
            address(vault).staticcall(abi.encodeCall(IERC1271.isValidSignature, (h, blob)));
        assertTrue(ok, "isValidSignature reverted on zero makerAmount (Pitfall 2 regression)");
        assertEq(abi.decode(ret, (bytes4)), NOT_MAGIC, "zero makerAmount accepted");
    }

    function test_Step8b_ZeroTakerAmount_RejectsCleanly() public view {
        Order memory o = _buildOrder();
        o.takerAmount = 0;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        (bool ok, bytes memory ret) =
            address(vault).staticcall(abi.encodeCall(IERC1271.isValidSignature, (h, blob)));
        assertTrue(ok, "isValidSignature reverted on zero takerAmount (Pitfall 2 regression)");
        assertEq(abi.decode(ret, (bytes4)), NOT_MAGIC, "zero takerAmount accepted");
    }

    /// @notice Step 8b MUST run BEFORE step 8c so the price-band division
    ///         cannot panic on a zero denominator. If 8c ran first, the
    ///         staticcall would revert (division by zero) and `ok` would be
    ///         false. The active band would also reject the order — but for
    ///         the WRONG reason. This test discriminates the ordering.
    function test_Step8b_ZeroAmount_ShortCircuitsBeforePriceBand() public {
        // Configure a (1,1) locked band — would reject any non-zero-amount
        // order on its own, but the test is whether 8b runs first.
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 1, 1);

        Order memory o = _buildOrder();
        o.takerAmount = 0; // would cause div-by-zero in 8c if reached
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        (bool ok, bytes memory ret) =
            address(vault).staticcall(abi.encodeCall(IERC1271.isValidSignature, (h, blob)));
        assertTrue(ok, "8b did not short-circuit before 8c - division by zero panicked");
        assertEq(abi.decode(ret, (bytes4)), NOT_MAGIC, "zero amount accepted");
    }

    // ============================================================
    // Section K — Step 8c: price-band gate (CLOB-03 + Pitfall 4)
    // ============================================================

    function test_Step8c_PriceBand_Unconfigured_BypassesGate() public view {
        // No setPriceBand called. Default _buildOrder impliedBps=5000;
        // build an extreme one to demonstrate the gate is OPT-IN (D-02).
        Order memory o = _buildOrder();
        o.makerAmount = 9_999_000; // BUY, implied = 9999000*10000/2000000 ≈ 49995 bps (way over 10000)
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "unconfigured band should pass through");
    }

    function test_Step8c_PriceBand_BuyOverCap_Rejected() public {
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 3000, 6000);

        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 7_000_000;
        o.takerAmount = 10_000_000; // impliedBps = 7000 (> upperBp 6000)
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), NOT_MAGIC, "BUY over upperBp accepted");
    }

    function test_Step8c_PriceBand_BuyUnderFloor_Rejected() public {
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 3000, 6000);

        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 2_000_000;
        o.takerAmount = 10_000_000; // impliedBps = 2000 (< lowerBp 3000)
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), NOT_MAGIC, "BUY under lowerBp accepted");
    }

    function test_Step8c_PriceBand_BuyInBand_Accepted() public {
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 3000, 6000);

        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 5_000_000;
        o.takerAmount = 10_000_000; // impliedBps = 5000 (in [3000,6000])
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "in-band BUY rejected");
    }

    /// @notice Pitfall 4 load-bearing test: discriminates SELL formula from
    ///         BUY formula. Band (1500, 8500). SELL order maker=10e6, taker=4e6.
    ///         - SELL formula (correct): impliedBps = taker*10000/maker = 4000 → IN-BAND → MAGIC
    ///         - BUY formula  (wrong):   impliedBps = maker*10000/taker = 25000 → OUT-OF-BAND → NOT_MAGIC
    ///         If step 8c silently drops the Side branch and applies the BUY
    ///         formula uniformly, this test fails with NOT_MAGIC.
    function test_Step8c_PriceBand_SellInverted_DiscriminatesFromBuyFormula() public {
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 1500, 8500);

        Order memory o = _buildOrder();
        o.side = Side.SELL;
        o.makerAmount = 10_000_000;
        o.takerAmount = 4_000_000;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(
            vault.isValidSignature(h, blob),
            MAGIC,
            "SELL Side branch broken - BUY formula was applied to a SELL order"
        );
    }

    function test_Step8c_PriceBand_SellInBand_Accepted() public {
        vm.prank(owner);
        vault.setPriceBand(YES_ID, 3000, 6000);

        Order memory o = _buildOrder();
        o.side = Side.SELL;
        o.makerAmount = 10_000_000;
        o.takerAmount = 5_000_000; // SELL impliedBps = 5_000_000*10000/10_000_000 = 5000
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "in-band SELL rejected");
    }

    // ============================================================
    // Section L — Step 8d: epoch cap (GRD-01 + D-07 lazy view rollover)
    // ============================================================

    function test_Step8d_EpochCap_BuyOverCap_Rejected() public {
        vm.startPrank(owner);
        vault.setEpochCap(100_000_000);
        vault.setEpochLength(3600);
        vault.recordFillSettlement(80_000_000, 0, keccak256("prime"));
        vm.stopPrank();

        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 30_000_000; // 80M + 30M = 110M > 100M cap
        o.takerAmount = 60_000_000; // impliedBps = 5000 (no band configured anyway)
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), NOT_MAGIC, "BUY over cap accepted");
    }

    function test_Step8d_EpochCap_BuyAtCap_Accepted() public {
        vm.startPrank(owner);
        vault.setEpochCap(100_000_000);
        vault.setEpochLength(3600);
        vault.recordFillSettlement(80_000_000, 0, keccak256("prime"));
        vm.stopPrank();

        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 20_000_000; // 80M + 20M = 100M (== cap, NOT > cap)
        o.takerAmount = 40_000_000;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "BUY at cap (==) rejected");
    }

    function test_Step8d_EpochCap_BuyUnderCap_Accepted() public {
        vm.startPrank(owner);
        vault.setEpochCap(100_000_000);
        vault.setEpochLength(3600);
        vault.recordFillSettlement(80_000_000, 0, keccak256("prime"));
        vm.stopPrank();

        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 5_000_000; // 80M + 5M = 85M
        o.takerAmount = 10_000_000;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "BUY under cap rejected");
    }

    function test_Step8d_EpochCap_Disabled_BypassesGate() public view {
        // epochCap == 0 by default; the gate is opt-in.
        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 1_000_000_000_000; // huge; would smash any cap
        o.takerAmount = 2_000_000_000_000;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "disabled cap did not pass through");
    }

    /// @notice D-07: step 8d's lazy rollover is VIEW-ONLY — it computes
    ///         `effectiveNetDeployed = 0` after the boundary but does NOT
    ///         SSTORE. Storage stays stale until the next
    ///         `recordFillSettlement` runs the mutating-side rollover.
    function test_Step8d_EpochCap_LazyViewRollover_AcceptsAfterBoundary() public {
        vm.startPrank(owner);
        vault.setEpochCap(100_000_000);
        vault.setEpochLength(3600);
        vault.recordFillSettlement(80_000_000, 0, keccak256("prime"));
        vm.stopPrank();

        // Snapshot storage BEFORE the boundary warp.
        (uint64 startBefore,, uint128 netBefore) = vault.epochState();
        assertEq(netBefore, 80_000_000, "precondition: accumulator not primed");

        // Warp past the epoch boundary — view-only rollover applies.
        vm.warp(block.timestamp + 3601);

        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 30_000_000; // pre-boundary this would be over cap (80+30>100);
                                    // post-boundary effectiveNetDeployed = 0, so 30M ≤ 100M
        o.takerAmount = 60_000_000;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "view-only rollover did not reset effectiveNetDeployed");

        // D-07: confirm storage is UNCHANGED (no SSTORE happened in the view).
        (uint64 startAfter,, uint128 netAfter) = vault.epochState();
        assertEq(netAfter, 80_000_000, "view path SSTORE'd netDeployed (D-07 violation)");
        assertEq(startAfter, startBefore, "view path SSTORE'd startTime (D-07 violation)");
    }

    function test_Step8d_EpochCap_SellNetsDownClamped() public {
        // No price band on YES_ID so step 8c is a pass-through; step 8d is the
        // active gate.
        vm.startPrank(owner);
        vault.setEpochCap(100_000_000);
        vault.setEpochLength(3600);
        vault.recordFillSettlement(80_000_000, 0, keccak256("prime"));
        vm.stopPrank();

        Order memory o = _buildOrder();
        o.side = Side.SELL;
        o.makerAmount = 100_000_000; // outcome tokens being sold
        o.takerAmount = 200_000_000; // PMCT received; > 80M → clamps to 0
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "SELL clamp-to-zero did not pass");
    }

    // ============================================================
    // Section M — Phase 4 happy-path regression (step-8 extension did
    //              not break the 9-step contract)
    // ============================================================

    function test_FullPath_AllGatesPass_ReturnsMagic() public view {
        // No band, no cap, no breaker — mirrors VaultEip1271Test.test_IsValidSignature_HappyPath.
        Order memory o = _buildOrder();
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "Phase 4 happy path broken by step-8 extension");
    }

    function test_FullPath_AllGatesConfigured_InBoundsOrder_ReturnsMagic() public {
        vm.startPrank(owner);
        vault.setPriceBand(YES_ID, 1000, 9000);
        vault.setEpochCap(10_000_000);
        vault.setEpochLength(3600);
        vault.setLossThreshold(1_000_000);
        vm.stopPrank();

        Order memory o = _buildOrder();
        o.side = Side.BUY;
        o.makerAmount = 5_000_000;
        o.takerAmount = 10_000_000; // impliedBps 5000 ∈ [1000,9000]; 0+5M ≤ 10M cap
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "all-gates-on in-bounds order rejected");
    }
}
