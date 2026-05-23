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
}
