// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";

/// @title VaultCtfActionsTest
/// @notice Unit tests for the `PolymarketVault` Conditional-Tokens-Framework
///         entrypoints and the owner-only integration-address configuration
///         (CTFA-01 / CTFA-02 / CTFA-03 at the unit level). Proves offline:
///         - CTFA-01: the trading key can `splitPosition` USDC into a complete
///           binary outcome-token set for a whitelisted market — vault USDC
///           falls by `amount`, both outcome-token balances rise by `amount`.
///           Reverts for a non-whitelisted conditionId, for a non-trading-key
///           caller (owner included), and while `paused`.
///         - CTFA-02: `mergePositions` is the exact inverse of split — a
///           split+merge round-trip of the same `amount` leaves every balance
///           unchanged. Same whitelist / role / pause gates as split.
///         - CTFA-03: `redeemPositions` of a resolved condition burns the held
///           positions and credits payout USDC into the vault. Callable by the
///           trading key OR the owner; the trading-key path is paused-blocked
///           but the owner path succeeds while paused; redeem of an unresolved
///           condition reverts.
///         - integration config: owner-only `setConditionalTokens` /
///           `setCollateral` grant a max USDC allowance scoped to exactly the
///           configured CTF; reconfiguring the CTF zeroes the old CTF's
///           allowance first. The trading key has no allowance-granting or
///           address-changing path (threat T-03-T7).
///
/// @dev    The CTF mock pulls collateral via `transferFrom` during
///         `splitPosition`, so a vault allowance-bug regression cannot pass
///         this suite silently. The mock IS an ERC-1155, so the vault's
///         inherited `ERC1155Holder` receiver hooks are exercised offline.
contract VaultCtfActionsTest is Test {
    PolymarketVault internal vault;
    MockConditionalTokens internal ctf;
    MockConditionalTokens internal ctf2;
    MockERC20 internal usdc;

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

    // Initial vault USDC balance and the canonical split/merge amount.
    uint256 internal constant VAULT_USDC = 1_000_000e6;
    uint256 internal constant AMOUNT = 100_000e6;

    // The deterministic mock position ids for the whitelisted market's two
    // index sets (1 = YES, 2 = NO).
    uint256 internal yesPositionId;
    uint256 internal noPositionId;

    function setUp() public {
        usdc = new MockERC20();
        ctf = new MockConditionalTokens();
        ctf2 = new MockConditionalTokens();
        vault = new PolymarketVault(owner, tradingKey);

        // Whitelist one binary market.
        vm.prank(owner);
        vault.addMarket(CONDITION, YES_ID, NO_ID);

        // Owner-configure the integration addresses. Collateral first, then the
        // CTF — `setConditionalTokens` grants the scoped allowance once both are
        // set.
        vm.prank(owner);
        vault.setCollateral(address(usdc));
        vm.prank(owner);
        vault.setConditionalTokens(address(ctf));

        // Fund the vault with USDC so splits have collateral to convert.
        usdc.mint(address(vault), VAULT_USDC);

        // The mock derives position ids as keccak256(abi.encode(conditionId,
        // indexSet)); indexSet 1 = YES, 2 = NO.
        yesPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(1))));
        noPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(2))));
    }

    // --- integration config: scoped CTF allowance ---

    /// @notice config — after the owner sets both the collateral and the CTF,
    ///         the vault holds a max USDC allowance scoped to exactly the
    ///         configured CTF.
    function test_Config_GrantsScopedAllowance() public view {
        assertEq(
            usdc.allowance(address(vault), address(ctf)),
            type(uint256).max,
            "vault did not grant max USDC allowance to the configured CTF"
        );
    }

    /// @notice config — reconfiguring the CTF to a second mock zeroes the old
    ///         CTF's allowance and max-approves the new one. A stale max
    ///         allowance to a decommissioned CTF is threat T-03-T8.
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

    /// @notice config — `setConditionalTokens` and `setCollateral` revert
    ///         `OwnableUnauthorizedAccount` for the trading key and for a
    ///         generic attacker. The trading key has no address-changing or
    ///         allowance-granting path (threat T-03-T7).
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

    // --- CTFA-01: splitPosition ---

    /// @notice CTFA-01 — the trading key splits USDC into a complete binary
    ///         outcome-token set: the vault's USDC falls by `amount` and each
    ///         outcome-token balance rises by `amount`.
    function test_Split_TradingKeyConvertsCollateral() public {
        uint256 usdcBefore = usdc.balanceOf(address(vault));
        uint256 yesBefore = ctf.balanceOf(address(vault), yesPositionId);
        uint256 noBefore = ctf.balanceOf(address(vault), noPositionId);

        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        assertEq(usdc.balanceOf(address(vault)), usdcBefore - AMOUNT, "vault USDC did not fall by amount on split");
        assertEq(
            ctf.balanceOf(address(vault), yesPositionId), yesBefore + AMOUNT, "vault YES balance did not rise by amount"
        );
        assertEq(
            ctf.balanceOf(address(vault), noPositionId), noBefore + AMOUNT, "vault NO balance did not rise by amount"
        );
    }

    /// @notice CTFA-01 — `splitPosition` reverts `MarketNotWhitelisted` for a
    ///         conditionId the owner never `addMarket`'d. The trading key cannot
    ///         bypass the whitelist via the CTF path (threat T-03-T2).
    function test_Split_NonWhitelistedReverts() public {
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.splitPosition(UNLISTED, AMOUNT);
    }

    /// @notice CTFA-01 — `splitPosition` reverts for a non-trading-key caller:
    ///         the owner reverts `NotTradingKey` (the owner is not the trader),
    ///         and a generic attacker reverts `NotTradingKey`.
    function test_Split_NonTradingKeyReverts() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.NotTradingKey.selector);
        vault.splitPosition(CONDITION, AMOUNT);

        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKey.selector);
        vault.splitPosition(CONDITION, AMOUNT);
    }

    /// @notice CTFA-01 — `splitPosition` reverts `TradingPaused` while the vault
    ///         is emergency-paused.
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

    /// @notice CTFA-01 — `splitPosition` reverts `ZeroAmount` on a zero amount —
    ///         a no-op that would only emit a meaningless event.
    function test_Split_ZeroAmountReverts() public {
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.ZeroAmount.selector);
        vault.splitPosition(CONDITION, 0);
    }

    /// @notice CTFA-01 (WR-03) — `splitPosition` reverts the dedicated
    ///         `InsufficientCollateral` error when `amount` exceeds the vault's
    ///         USDC balance, rather than surfacing an opaque inner CTF revert —
    ///         so off-chain tooling can cleanly classify the failure mode.
    function test_Split_InsufficientCollateralReverts() public {
        uint256 overBalance = usdc.balanceOf(address(vault)) + 1;
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.InsufficientCollateral.selector);
        vault.splitPosition(CONDITION, overBalance);
    }

    // --- CTFA-02: mergePositions ---

    /// @notice CTFA-02 — `mergePositions` is the exact inverse of
    ///         `splitPosition`: a split followed by a merge of the same `amount`
    ///         leaves every vault balance (USDC + both outcome tokens)
    ///         unchanged.
    function test_Merge_IsInverseOfSplit() public {
        uint256 usdcBefore = usdc.balanceOf(address(vault));
        uint256 yesBefore = ctf.balanceOf(address(vault), yesPositionId);
        uint256 noBefore = ctf.balanceOf(address(vault), noPositionId);

        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);
        vm.prank(tradingKey);
        vault.mergePositions(CONDITION, AMOUNT);

        assertEq(usdc.balanceOf(address(vault)), usdcBefore, "vault USDC not restored after split+merge round-trip");
        assertEq(
            ctf.balanceOf(address(vault), yesPositionId), yesBefore, "vault YES balance not restored after round-trip"
        );
        assertEq(
            ctf.balanceOf(address(vault), noPositionId), noBefore, "vault NO balance not restored after round-trip"
        );
    }

    /// @notice CTFA-02 — `mergePositions` is gated identically to split: it
    ///         reverts `MarketNotWhitelisted` for a non-whitelisted conditionId,
    ///         `NotTradingKey` for the owner and for an attacker, and
    ///         `TradingPaused` while paused.
    function test_Merge_Gates() public {
        // Non-whitelisted conditionId.
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.mergePositions(UNLISTED, AMOUNT);

        // Non-trading-key caller: owner.
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.NotTradingKey.selector);
        vault.mergePositions(CONDITION, AMOUNT);

        // Non-trading-key caller: attacker.
        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKey.selector);
        vault.mergePositions(CONDITION, AMOUNT);

        // Paused.
        vm.prank(owner);
        vault.pause();
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.TradingPaused.selector);
        vault.mergePositions(CONDITION, AMOUNT);
    }

    /// @notice CTFA-02 — `mergePositions` emits `PositionsMerged(conditionId,
    ///         amount)`.
    function test_Merge_EmitsEvent() public {
        // The vault must hold a complete set to merge — split first.
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.PositionsMerged(CONDITION, AMOUNT);
        vm.prank(tradingKey);
        vault.mergePositions(CONDITION, AMOUNT);
    }

    // --- CTFA-03: redeemPositions ---

    /// @notice CTFA-03 — `redeemPositions` of a resolved condition burns the
    ///         vault's outcome-token positions and credits the resolved payout
    ///         USDC back into the vault. With a winner-take-all `[1,0]` payout
    ///         the redeemed USDC equals the YES-side balance and both sides
    ///         burn.
    function test_Redeem_ResolvedReturnsCollateral() public {
        // Split to give the vault positions; this also funds the mock with USDC
        // so the redeem payout has collateral to return.
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        uint256 usdcBefore = usdc.balanceOf(address(vault));

        // Resolve winner-take-all in favour of the YES outcome slot.
        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        ctf.resolve(CONDITION, numerators, 1);

        vm.prank(tradingKey);
        vault.redeemPositions(CONDITION);

        assertEq(usdc.balanceOf(address(vault)), usdcBefore + AMOUNT, "vault USDC did not rise by the resolved payout");
        assertEq(ctf.balanceOf(address(vault), yesPositionId), 0, "YES positions not burned on redeem");
        assertEq(ctf.balanceOf(address(vault), noPositionId), 0, "NO positions not burned on redeem");
    }

    /// @notice CTFA-03 — `redeemPositions` is callable by the owner; the owner
    ///         is not blocked by the trading-key-only gate.
    function test_Redeem_OwnerMayCall() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        ctf.resolve(CONDITION, numerators, 1);

        uint256 usdcBefore = usdc.balanceOf(address(vault));
        vm.prank(owner);
        vault.redeemPositions(CONDITION);
        assertEq(usdc.balanceOf(address(vault)), usdcBefore + AMOUNT, "owner redeem did not credit payout to the vault");
    }

    /// @notice CTFA-03 — `redeemPositions` is callable by the trading key and
    ///         reverts `NotTradingKeyOrOwner` for a generic attacker.
    function test_Redeem_CallerGate() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        ctf.resolve(CONDITION, numerators, 1);

        // Attacker is rejected.
        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKeyOrOwner.selector);
        vault.redeemPositions(CONDITION);

        // Trading key succeeds.
        uint256 usdcBefore = usdc.balanceOf(address(vault));
        vm.prank(tradingKey);
        vault.redeemPositions(CONDITION);
        assertEq(usdc.balanceOf(address(vault)), usdcBefore + AMOUNT, "trading-key redeem did not credit the payout");
    }

    /// @notice CTFA-03 — `redeemPositions` of an unresolved condition reverts;
    ///         the CTF itself rejects redemption before the oracle reports.
    function test_Redeem_UnresolvedReverts() public {
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);

        // CONDITION is never resolved — the mock mirrors the canonical Gnosis
        // revert string.
        vm.prank(tradingKey);
        vm.expectRevert(bytes("result for condition not received yet"));
        vault.redeemPositions(CONDITION);
    }

    /// @notice CTFA-03 — `redeemPositions` gating: reverts `MarketNotWhitelisted`
    ///         for a non-whitelisted conditionId; the trading-key path reverts
    ///         `TradingPaused` while paused; the OWNER path succeeds while
    ///         paused (redeem is an owner fund-recovery action).
    function test_Redeem_Gates() public {
        // Non-whitelisted conditionId — rejected before the resolution check.
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.redeemPositions(UNLISTED);

        // Set the vault up with a resolved position.
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);
        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        ctf.resolve(CONDITION, numerators, 1);

        // Pause the vault.
        vm.prank(owner);
        vault.pause();

        // Trading-key redeem is paused-blocked.
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.TradingPaused.selector);
        vault.redeemPositions(CONDITION);

        // Owner redeem succeeds while paused — fund recovery is never blocked.
        uint256 usdcBefore = usdc.balanceOf(address(vault));
        vm.prank(owner);
        vault.redeemPositions(CONDITION);
        assertEq(
            usdc.balanceOf(address(vault)), usdcBefore + AMOUNT, "owner redeem-while-paused did not credit the payout"
        );
    }

    /// @notice CTFA-03 (IN-01) — the whitelist gate on `redeemPositions` binds
    ///         the trading-key path only. After the owner `removeMarket`s a
    ///         market the vault still holds resolved positions in, the owner can
    ///         still redeem those positions for collateral — fund recovery must
    ///         always succeed and is not blocked by de-whitelisting. The
    ///         trading-key path stays whitelist-gated for the same market.
    function test_Redeem_OwnerMayRedeemDeWhitelistedMarket() public {
        // Split to give the vault resolved positions in CONDITION.
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, AMOUNT);
        uint256[] memory numerators = new uint256[](2);
        numerators[0] = 1;
        numerators[1] = 0;
        ctf.resolve(CONDITION, numerators, 1);

        // Owner de-whitelists the market while the vault still holds positions.
        vm.prank(owner);
        vault.removeMarket(CONDITION);
        assertFalse(vault.isConditionWhitelisted(CONDITION), "market should be de-whitelisted");

        // Trading-key redeem of the de-whitelisted market is still rejected —
        // the whitelist gate binds the trading key.
        vm.prank(tradingKey);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.redeemPositions(CONDITION);

        // Owner redeem of the same de-whitelisted-but-resolved market succeeds —
        // owner fund recovery is unconstrained by the whitelist (IN-01).
        uint256 usdcBefore = usdc.balanceOf(address(vault));
        vm.prank(owner);
        vault.redeemPositions(CONDITION);
        assertEq(
            usdc.balanceOf(address(vault)),
            usdcBefore + AMOUNT,
            "owner redeem of de-whitelisted resolved market did not credit the payout"
        );
        assertEq(ctf.balanceOf(address(vault), yesPositionId), 0, "YES positions not burned on owner redeem");
        assertEq(ctf.balanceOf(address(vault), noPositionId), 0, "NO positions not burned on owner redeem");
    }
}
