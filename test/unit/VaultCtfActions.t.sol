// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockCtfCollateralAdapter } from "./mocks/MockCtfCollateralAdapter.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";

/// @title VaultCtfActionsTest
/// @notice Unit tests for the `PolymarketVault` Conditional-Tokens-Framework
///         entrypoints and the owner-only integration-address configuration
///         (CTFA-01 / CTFA-02 / CTFA-03 at the unit level).
///
///         V2 RETROFIT (WAVE B): split / merge / redeem are routed through
///         `CtfCollateralAdapter`, not the Gnosis CTF directly. The asset the
///         vault pulls / receives on these paths is PMCT — the V2 trading
///         collateral — not raw USDC.e. Balance assertions in this suite have
///         been retargeted to PMCT accordingly. The legacy `conditionalTokens`
///         storage slot is RETAINED (the Gnosis CTF address is unchanged
///         across V1/V2), so the legacy integration-config tests
///         (`setConditionalTokens` / `setCollateral` allowance grants on the
///         USDC underlying) survive unchanged.
///
///         Proves offline:
///         - CTFA-01: the trading key can `splitPosition` PMCT into a
///           complete binary outcome-token set for a whitelisted market via
///           the adapter — vault PMCT falls by `amount`, both outcome-token
///           balances on the adapter mock rise by `amount`. Reverts for a
///           non-whitelisted conditionId, for a non-trading-key caller, and
///           while `paused`. Adds `AdapterNotSet` revert when the adapter is
///           not configured.
///         - CTFA-02: `mergePositions` is the exact inverse via the adapter
///           — a split+merge round-trip of the same `amount` leaves every
///           balance unchanged. Same whitelist / role / pause / AdapterNotSet
///           gates as split.
///         - CTFA-03: `redeemPositions` of a resolved condition burns the
///           held positions and credits PMCT payout into the vault. Callable
///           by the trading key OR the owner; trading-key path is
///           paused-blocked but the owner path succeeds while paused;
///           redeem of an unresolved condition reverts.
///         - legacy integration config: owner-only `setConditionalTokens` /
///           `setCollateral` STILL grant a max USDC allowance scoped to
///           exactly the configured CTF (the storage slots were retained
///           through the V2 retrofit). The trading key has no
///           allowance-granting or address-changing path (threat T-03-T7).
///         - new V2 integration config: owner-only `setCtfAdapter` grants
///           max PMCT allowance + ERC-1155 setApprovalForAll on the CTF;
///           revoke-then-grant on reconfigure; trading key has no
///           callable path; reverts `PmctNotSet` if PMCT is not configured.
///
/// @dev    The adapter mock pulls PMCT via `transferFrom` during
///         `splitPosition`, so a vault allowance-bug regression cannot pass
///         this suite silently. The mock IS an ERC-1155 (and an
///         ERC1155Holder), so the vault's inherited `ERC1155Holder` receiver
///         hooks are exercised offline.
contract VaultCtfActionsTest is Test {
    PolymarketVault internal vault;
    MockConditionalTokens internal ctf;
    MockConditionalTokens internal ctf2;
    MockCtfCollateralAdapter internal adapter;
    MockCtfCollateralAdapter internal adapter2;
    MockERC20 internal usdc;
    MockERC20 internal pmct;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal attacker = makeAddr("attacker");

    // One whitelisted binary market — all ids non-zero and pairwise distinct.
    bytes32 internal constant CONDITION = bytes32(uint256(0xC0FFEE));
    uint256 internal constant YES_ID = 7001;
    uint256 internal constant NO_ID = 7002;

    // A conditionId the owner never whitelists — every CTF entrypoint must
    // reject it.
    bytes32 internal constant UNLISTED = bytes32(uint256(0xDEAD));

    // Initial vault PMCT balance and the canonical split/merge amount.
    uint256 internal constant VAULT_PMCT = 1_000_000e6;
    uint256 internal constant AMOUNT = 100_000e6;

    // The deterministic mock position ids for the whitelisted market's two
    // index sets (1 = YES, 2 = NO). MockCtfCollateralAdapter._positionId
    // matches MockConditionalTokens._positionId byte-for-byte.
    uint256 internal yesPositionId;
    uint256 internal noPositionId;

    function setUp() public {
        usdc = new MockERC20();
        pmct = new MockERC20();
        ctf = new MockConditionalTokens();
        ctf2 = new MockConditionalTokens();
        adapter = new MockCtfCollateralAdapter(IERC20(address(pmct)));
        adapter2 = new MockCtfCollateralAdapter(IERC20(address(pmct)));
        vault = new PolymarketVault(owner, tradingKey);

        // Whitelist one binary market.
        vm.prank(owner);
        vault.addMarket(CONDITION, YES_ID, NO_ID);

        // Owner-configure the integration addresses. Legacy storage first
        // (collateral + Gnosis CTF) — the `setConditionalTokens` allowance
        // grant on the underlying still fires and is asserted in the
        // legacy-config tests below. Then the V2 surfaces: PMCT (required
        // before setCtfAdapter), then the adapter itself.
        vm.prank(owner);
        vault.setCollateral(address(usdc));
        vm.prank(owner);
        vault.setConditionalTokens(address(ctf));
        vm.prank(owner);
        vault.setPmct(address(pmct));
        vm.prank(owner);
        vault.setCtfAdapter(address(adapter));

        // Fund the vault with PMCT so splits have collateral to convert.
        pmct.mint(address(vault), VAULT_PMCT);

        // The mock derives position ids as keccak256(abi.encode(conditionId,
        // indexSet)); indexSet 1 = YES, 2 = NO.
        yesPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(1))));
        noPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(2))));
    }

    // --- legacy integration config: scoped CTF allowance (unchanged) ---

    /// @notice legacy config — after the owner sets both the underlying USDC
    ///         and the legacy Gnosis CTF, the vault holds a max USDC allowance
    ///         scoped to exactly the configured CTF. RETAINED through the V2
    ///         retrofit because the `conditionalTokens` storage slot is
    ///         retained.
    function test_Config_GrantsScopedAllowance() public view {
        assertEq(
            usdc.allowance(address(vault), address(ctf)),
            type(uint256).max,
            "vault did not grant max USDC allowance to the configured CTF"
        );
    }

    /// @notice legacy config — reconfiguring the CTF to a second mock zeroes
    ///         the old CTF's allowance and max-approves the new one. T-03-T8.
    function test_Config_ReapprovalZeroesOldCtf() public {
        vm.prank(owner);
        vault.setConditionalTokens(address(ctf2));

        assertEq(usdc.allowance(address(vault), address(ctf)), 0, "old CTF allowance not zeroed on reconfiguration");
        assertEq(
            usdc.allowance(address(vault), address(ctf2)),
            type(uint256).max,
            "new CTF did not receive the max allowance on reconfiguration"
        );
    }

    /// @notice legacy config — `setConditionalTokens` and `setCollateral`
    ///         revert `OwnableUnauthorizedAccount` for the trading key and
    ///         for a generic attacker. The trading key has no
    ///         address-changing or allowance-granting path (threat T-03-T7).
    function test_Config_NonOwnerReverts() public {
        vm.prank(tradingKey);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vault.setConditionalTokens(address(ctf2));

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setConditionalTokens(address(ctf2));

        vm.prank(tradingKey);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vault.setCollateral(address(usdc));

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setCollateral(address(usdc));
    }

    // --- V2 adapter integration config (NEW for Wave B) ---

    /// @notice V2 config — after the owner sets PMCT and then the adapter,
    ///         the vault grants the adapter a max PMCT allowance AND an
    ///         ERC-1155 setApprovalForAll on the legacy Gnosis CTF.
    function test_Config_SetCtfAdapter_GrantsAllowances() public view {
        assertEq(
            pmct.allowance(address(vault), address(adapter)),
            type(uint256).max,
            "vault did not grant max PMCT allowance to the configured adapter"
        );
        assertTrue(
            ctf.isApprovedForAll(address(vault), address(adapter)),
            "vault did not setApprovalForAll(adapter, true) on the legacy Gnosis CTF"
        );
    }

    /// @notice V2 config — reconfiguring the adapter to a second mock zeroes
    ///         the old adapter's PMCT allowance and clears its CTF approval;
    ///         the new adapter receives both. Revoke-then-grant precedent.
    function test_Config_SetCtfAdapter_RevokeThenGrant() public {
        vm.prank(owner);
        vault.setCtfAdapter(address(adapter2));

        assertEq(
            pmct.allowance(address(vault), address(adapter)),
            0,
            "old adapter PMCT allowance not zeroed on reconfiguration"
        );
        assertFalse(
            ctf.isApprovedForAll(address(vault), address(adapter)),
            "old adapter CTF approval not cleared on reconfiguration"
        );
        assertEq(
            pmct.allowance(address(vault), address(adapter2)),
            type(uint256).max,
            "new adapter did not receive the max PMCT allowance on reconfiguration"
        );
        assertTrue(
            ctf.isApprovedForAll(address(vault), address(adapter2)),
            "new adapter did not receive the CTF approval on reconfiguration"
        );
    }

    /// @notice V2 config — `setCtfAdapter` reverts `PmctNotSet` when called
    ///         before PMCT is configured. Mirrors the `setExchange` gate.
    function test_Config_SetCtfAdapter_RevertsWhenPmctUnset() public {
        // Fresh vault — PMCT not configured.
        PolymarketVault freshVault = new PolymarketVault(owner, tradingKey);
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.PmctNotSet.selector);
        freshVault.setCtfAdapter(address(adapter));
    }

    /// @notice V2 config — `setCtfAdapter` emits `CtfAdapterSet(prev, curr)`.
    function test_Config_SetCtfAdapter_EmitsEvent() public {
        vm.expectEmit(true, true, false, true, address(vault));
        emit PolymarketVault.CtfAdapterSet(address(adapter), address(adapter2));
        vm.prank(owner);
        vault.setCtfAdapter(address(adapter2));
    }

    /// @notice V2 config — `setCtfAdapter` is `OwnableUnauthorizedAccount` for
    ///         the trading key and for an attacker. The trading key has no
    ///         callable path here (threat T-03-T7).
    function test_Config_SetCtfAdapter_NonOwnerReverts() public {
        vm.prank(tradingKey);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vault.setCtfAdapter(address(adapter2));

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setCtfAdapter(address(adapter2));
    }

    // --- CTFA-01: splitPosition (via adapter) ---

    /// @notice CTFA-01 — the trading key splits PMCT into a complete binary
    ///         outcome-token set via the adapter: the vault's PMCT falls by
    ///         `amount` and each outcome-token balance (held on the adapter
    ///         mock) rises by `amount`. The adapter records the call with
    ///         the vault as msg.sender.
    function test_Split_TradingKeyConvertsCollateral() public {
        uint256 pmctBefore = pmct.balanceOf(address(vault));
        uint256 yesBefore = adapter.balanceOf(address(vault), yesPositionId);
        uint256 noBefore = adapter.balanceOf(address(vault), noPositionId);
        uint256 splitCountBefore = adapter.splitCount();

        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        assertEq(pmct.balanceOf(address(vault)), pmctBefore - AMOUNT, "vault PMCT did not fall by amount on split");
        assertEq(
            adapter.balanceOf(address(vault), yesPositionId),
            yesBefore + AMOUNT,
            "vault YES balance did not rise by amount"
        );
        assertEq(
            adapter.balanceOf(address(vault), noPositionId),
            noBefore + AMOUNT,
            "vault NO balance did not rise by amount"
        );
        assertEq(adapter.splitCount(), splitCountBefore + 1, "adapter did not record the split call");
        assertEq(
            adapter.splitSenders(adapter.splitSendersLength() - 1),
            address(vault),
            "adapter did not see the vault as msg.sender for split"
        );
        assertEq(adapter.splitConditionIds(splitCountBefore), CONDITION, "adapter recorded wrong conditionId");
        assertEq(adapter.splitAmounts(splitCountBefore), AMOUNT, "adapter recorded wrong amount");
    }

    /// @notice CTFA-01 — `splitPosition` reverts `MarketNotWhitelisted` for a
    ///         conditionId the owner never `addMarket`'d. The trading key
    ///         cannot bypass the whitelist via the adapter path (T-03-T2).
    function test_Split_NonWhitelistedReverts() public {
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.splitPosition(UNLISTED, AMOUNT);
    }

    /// @notice CTFA-01 — `splitPosition` reverts for a non-trading-key caller.
    function test_Split_NonTradingKeyReverts() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.NotTradingKey.selector);
        vault.splitPosition(CONDITION, AMOUNT);

        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKey.selector);
        vault.splitPosition(CONDITION, AMOUNT);
    }

    /// @notice CTFA-01 — `splitPosition` reverts `TradingPaused` while paused.
    function test_Split_PausedReverts() public {
        vm.prank(owner);
        vault.pause();

        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.TradingPaused.selector);
        vault.splitPosition(CONDITION, AMOUNT);
    }

    /// @notice CTFA-01 — `splitPosition` emits `PositionsSplit(conditionId,
    ///         amount)`.
    function test_Split_EmitsEvent() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.PositionsSplit(CONDITION, AMOUNT);
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);
    }

    /// @notice CTFA-01 — `splitPosition` reverts `ZeroAmount` on a zero amount.
    function test_Split_ZeroAmountReverts() public {
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.ZeroAmount.selector);
        vault.splitPosition(CONDITION, 0);
    }

    /// @notice CTFA-01 (WR-03) — `splitPosition` reverts
    ///         `InsufficientCollateral` when `amount` exceeds the vault's
    ///         PMCT balance, instead of surfacing an opaque inner adapter
    ///         transferFrom revert — typed-error precedent preserved.
    function test_Split_InsufficientCollateralReverts() public {
        uint256 overBalance = pmct.balanceOf(address(vault)) + 1;
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.InsufficientCollateral.selector);
        vault.splitPosition(CONDITION, overBalance);
    }

    /// @notice CTFA-01 (V2 retrofit) — `splitPosition` reverts
    ///         `AdapterNotSet` when the adapter is not configured. Surfaces
    ///         the missing-wiring failure mode as a typed vault-side error.
    function test_Split_RevertsWhenAdapterUnset() public {
        // Fresh vault with whitelist + PMCT funding but NO adapter.
        PolymarketVault freshVault = new PolymarketVault(owner, tradingKey);
        vm.prank(owner);
        freshVault.addMarket(CONDITION, YES_ID, NO_ID);
        vm.prank(owner);
        freshVault.setPmct(address(pmct));
        pmct.mint(address(freshVault), VAULT_PMCT);

        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.AdapterNotSet.selector);
        freshVault.splitPosition(CONDITION, AMOUNT);
    }

    // --- CTFA-02: mergePositions (via adapter) ---

    /// @notice CTFA-02 — `mergePositions` is the exact inverse of
    ///         `splitPosition`: a split followed by a merge of the same
    ///         `amount` leaves every vault balance unchanged.
    function test_Merge_IsInverseOfSplit() public {
        uint256 pmctBefore = pmct.balanceOf(address(vault));
        uint256 yesBefore = adapter.balanceOf(address(vault), yesPositionId);
        uint256 noBefore = adapter.balanceOf(address(vault), noPositionId);

        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);
        vm.prank(tradingKey);
        vault.mergePositions(CONDITION, AMOUNT);

        assertEq(pmct.balanceOf(address(vault)), pmctBefore, "vault PMCT not restored after split+merge round-trip");
        assertEq(
            adapter.balanceOf(address(vault), yesPositionId),
            yesBefore,
            "vault YES balance not restored after round-trip"
        );
        assertEq(
            adapter.balanceOf(address(vault), noPositionId), noBefore, "vault NO balance not restored after round-trip"
        );
    }

    /// @notice CTFA-02 — `mergePositions` is gated identically to split.
    function test_Merge_Gates() public {
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.mergePositions(UNLISTED, AMOUNT);

        vm.prank(owner);
        vm.expectRevert(PolymarketVault.NotTradingKey.selector);
        vault.mergePositions(CONDITION, AMOUNT);

        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKey.selector);
        vault.mergePositions(CONDITION, AMOUNT);

        vm.prank(owner);
        vault.pause();
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.TradingPaused.selector);
        vault.mergePositions(CONDITION, AMOUNT);
    }

    /// @notice CTFA-02 — `mergePositions` emits
    ///         `PositionsMerged(conditionId, amount)`.
    function test_Merge_EmitsEvent() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.PositionsMerged(CONDITION, AMOUNT);
        vm.prank(tradingKey);
        vault.mergePositions(CONDITION, AMOUNT);
    }

    /// @notice CTFA-02 (V2 retrofit) — `mergePositions` reverts
    ///         `AdapterNotSet` when the adapter is not configured.
    function test_Merge_RevertsWhenAdapterUnset() public {
        PolymarketVault freshVault = new PolymarketVault(owner, tradingKey);
        vm.prank(owner);
        freshVault.addMarket(CONDITION, YES_ID, NO_ID);
        vm.prank(owner);
        freshVault.setPmct(address(pmct));

        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.AdapterNotSet.selector);
        freshVault.mergePositions(CONDITION, AMOUNT);
    }

    // --- CTFA-03: redeemPositions (via adapter) ---

    /// @notice CTFA-03 — `redeemPositions` of a resolved condition burns the
    ///         vault's outcome-token positions and credits the resolved
    ///         payout PMCT back into the vault. Winner-take-all `[1,0]` payout.
    function test_Redeem_ResolvedReturnsCollateral() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        uint256 pmctBefore = pmct.balanceOf(address(vault));

        // Resolve winner-take-all in favour of the YES outcome slot.
        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        adapter.resolve(CONDITION, numerators, 1);

        vm.prank(tradingKey);
        vault.redeemPositions(CONDITION);

        assertEq(pmct.balanceOf(address(vault)), pmctBefore + AMOUNT, "vault PMCT did not rise by the resolved payout");
        assertEq(adapter.balanceOf(address(vault), yesPositionId), 0, "YES positions not burned on redeem");
        assertEq(adapter.balanceOf(address(vault), noPositionId), 0, "NO positions not burned on redeem");
    }

    /// @notice CTFA-03 — `redeemPositions` is callable by the owner.
    function test_Redeem_OwnerMayCall() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        adapter.resolve(CONDITION, numerators, 1);

        uint256 pmctBefore = pmct.balanceOf(address(vault));
        vm.prank(owner);
        vault.redeemPositions(CONDITION);
        assertEq(pmct.balanceOf(address(vault)), pmctBefore + AMOUNT, "owner redeem did not credit payout to the vault");
    }

    /// @notice CTFA-03 — caller gate: trading key succeeds; attacker reverts
    ///         `NotTradingKeyOrOwner`.
    function test_Redeem_CallerGate() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        adapter.resolve(CONDITION, numerators, 1);

        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKeyOrOwner.selector);
        vault.redeemPositions(CONDITION);

        uint256 pmctBefore = pmct.balanceOf(address(vault));
        vm.prank(tradingKey);
        vault.redeemPositions(CONDITION);
        assertEq(pmct.balanceOf(address(vault)), pmctBefore + AMOUNT, "trading-key redeem did not credit the payout");
    }

    /// @notice CTFA-03 — `redeemPositions` of an unresolved condition reverts;
    ///         the adapter mock mirrors the canonical Gnosis revert string.
    function test_Redeem_UnresolvedReverts() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        vm.prank(tradingKey);
        vm.expectRevert(bytes("result for condition not received yet"));
        vault.redeemPositions(CONDITION);
    }

    /// @notice CTFA-03 — gating: non-whitelisted conditionId reverts; trading-key
    ///         redeem paused-blocked; OWNER path succeeds while paused.
    function test_Redeem_Gates() public {
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.redeemPositions(UNLISTED);

        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);
        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        adapter.resolve(CONDITION, numerators, 1);

        vm.prank(owner);
        vault.pause();

        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.TradingPaused.selector);
        vault.redeemPositions(CONDITION);

        uint256 pmctBefore = pmct.balanceOf(address(vault));
        vm.prank(owner);
        vault.redeemPositions(CONDITION);
        assertEq(
            pmct.balanceOf(address(vault)), pmctBefore + AMOUNT, "owner redeem-while-paused did not credit the payout"
        );
    }

    /// @notice CTFA-03 (IN-01) — whitelist gate binds the trading-key path
    ///         only; the owner can redeem a de-whitelisted resolved market.
    function test_Redeem_OwnerMayRedeemDeWhitelistedMarket() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);
        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        adapter.resolve(CONDITION, numerators, 1);

        vm.prank(owner);
        vault.removeMarket(CONDITION);
        assertFalse(vault.isConditionWhitelisted(CONDITION), "market should be de-whitelisted");

        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.redeemPositions(CONDITION);

        uint256 pmctBefore = pmct.balanceOf(address(vault));
        vm.prank(owner);
        vault.redeemPositions(CONDITION);
        assertEq(
            pmct.balanceOf(address(vault)),
            pmctBefore + AMOUNT,
            "owner redeem of de-whitelisted resolved market did not credit the payout"
        );
        assertEq(adapter.balanceOf(address(vault), yesPositionId), 0, "YES positions not burned on owner redeem");
        assertEq(adapter.balanceOf(address(vault), noPositionId), 0, "NO positions not burned on owner redeem");
    }

    /// @notice CTFA-03 (V2 retrofit) — `redeemPositions` reverts
    ///         `AdapterNotSet` (after the role/whitelist gates pass) when
    ///         the adapter is not configured. Exercised via the OWNER path
    ///         to bypass the whitelist gate cleanly.
    function test_Redeem_RevertsWhenAdapterUnset() public {
        PolymarketVault freshVault = new PolymarketVault(owner, tradingKey);
        vm.prank(owner);
        freshVault.addMarket(CONDITION, YES_ID, NO_ID);
        vm.prank(owner);
        freshVault.setPmct(address(pmct));

        vm.prank(owner);
        vm.expectRevert(PolymarketVault.AdapterNotSet.selector);
        freshVault.redeemPositions(CONDITION);
    }
}
