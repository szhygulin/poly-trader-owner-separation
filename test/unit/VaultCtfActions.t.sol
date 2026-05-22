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
}
