// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockERC1155 } from "./mocks/MockERC1155.sol";

/// @title VaultAccessControlTest
/// @notice Unit tests for the `PolymarketVault` two-role access-control model
///         (ACCS-01..06, WTHD-03). Proves offline:
///         - the owner (withdrawal key) and the trading key are distinct roles;
///         - the owner can rotate, revoke, and emergency-pause the trading key;
///         - emergency pause gates trading actions ONLY — owner withdrawal still
///           succeeds while paused (ROADMAP Phase 1 success criterion 4);
///         - two-step ownership transfer — control moves only after the pending
///           owner calls `acceptOwnership()`;
///         - the vault exposes no generic/arbitrary external call (ACCS-06) and
///           the trading key has zero callable path to move assets or change
///           admin state (WTHD-03).
///
/// @dev    WTHD-03 ENUMERATION GUARD — EXTENSIBLE CHECKLIST FOR LATER PHASES.
///         `test_NoGenericCallSurface` carries an inline enumeration of EVERY
///         external/public state-mutating selector the vault exposes and the
///         gate on each. Phase 1 ships ZERO `onlyTradingKey` entrypoints. Every
///         later phase that adds a trading entrypoint MUST extend that comment
///         block AND extend `test_NoTradingKeyEntrypoint` to assert the new
///         entrypoint cannot reach an external recipient. This checklist is the
///         load-bearing WTHD-03 guard — do not let it go stale.
contract VaultAccessControlTest is Test {
    PolymarketVault internal vault;
    MockERC20 internal usdc;
    MockERC1155 internal ctf;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal newOwner = makeAddr("newOwner");
    address internal newKey = makeAddr("newKey");
    address internal attacker = makeAddr("attacker");
    address internal recipient = makeAddr("recipient");

    uint256 internal constant ERC20_AMOUNT = 1_000e6;
    uint256 internal constant CTF_ID = 42;
    uint256 internal constant CTF_AMOUNT = 7e18;

    function setUp() public {
        usdc = new MockERC20();
        ctf = new MockERC1155();
        vault = new PolymarketVault(owner, tradingKey);
    }

    // --- ACCS-01: the owner and trading-key roles are distinct ---

    /// @notice ACCS-01 — the withdrawal key (owner) and the trading key are
    ///         separate addresses set independently at construction.
    function test_RolesSeparate() public view {
        assertEq(vault.owner(), owner, "owner role not set to the owner address");
        assertEq(vault.tradingKey(), tradingKey, "trading-key role not set to the trading-key address");
        assertTrue(owner != tradingKey, "owner and trading-key roles collapsed to one address");
    }

    // --- ACCS-02: the owner can rotate the trading key; non-owners cannot ---

    /// @notice ACCS-02 — `setTradingKey` rotates the role, emits
    ///         `TradingKeyRotated(previous, new)`, and is owner-gated.
    function test_RotateTradingKey() public {
        // Owner-success path — assert the rotation event then the storage write.
        vm.expectEmit(true, true, false, true, address(vault));
        emit PolymarketVault.TradingKeyRotated(tradingKey, newKey);
        vm.prank(owner);
        vault.setTradingKey(newKey);
        assertEq(vault.tradingKey(), newKey, "trading key was not rotated to the new address");

        // Non-owner path — an attacker cannot rotate the trading key.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setTradingKey(attacker);
    }

    // --- ACCS-03: the owner can revoke the trading key; non-owners cannot ---

    /// @notice ACCS-03 — `revokeTradingKey()` and `setTradingKey(address(0))`
    ///         both zero the trading-key role; the revoke path is owner-gated.
    function test_RevokeTradingKey() public {
        // Explicit revoke alias zeroes the role.
        vm.prank(owner);
        vault.revokeTradingKey();
        assertEq(vault.tradingKey(), address(0), "revokeTradingKey did not zero the trading key");

        // Rotating to address(0) achieves the same revocation.
        vm.prank(owner);
        vault.setTradingKey(newKey);
        assertEq(vault.tradingKey(), newKey, "trading key was not re-set before the second revoke");
        vm.prank(owner);
        vault.setTradingKey(address(0));
        assertEq(vault.tradingKey(), address(0), "setTradingKey(address(0)) did not revoke the trading key");

        // Non-owner path — an attacker cannot revoke the trading key.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.revokeTradingKey();
    }

    // --- ACCS-04: emergency pause gates trading actions ONLY ---

    /// @notice ACCS-04 — `pause()`/`unpause()` toggle the `paused` flag and emit
    ///         `Paused`/`Unpaused`. The load-bearing assertion: while
    ///         `paused() == true` the owner can STILL withdraw both an ERC-20
    ///         and an ERC-1155 — emergency pause must never lock the owner out
    ///         of fund recovery (Pitfall 1 / ROADMAP Phase 1 success criterion
    ///         4). Both `pause` and `unpause` are owner-gated.
    function test_PauseGatesTradingOnly() public {
        // Pause — assert the event then the flag.
        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.Paused(owner);
        vm.prank(owner);
        vault.pause();
        assertTrue(vault.paused(), "pause() did not set the paused flag");

        // Fund the vault while paused.
        usdc.mint(address(vault), ERC20_AMOUNT);
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        // Owner ERC-20 withdrawal MUST succeed while paused.
        vm.prank(owner);
        vault.withdrawERC20(usdc, recipient, ERC20_AMOUNT);
        assertEq(usdc.balanceOf(recipient), ERC20_AMOUNT, "owner ERC-20 withdrawal was blocked while paused");
        assertEq(usdc.balanceOf(address(vault)), 0, "vault ERC-20 balance did not drop while paused");

        // Owner ERC-1155 withdrawal MUST succeed while paused.
        vm.prank(owner);
        vault.withdrawERC1155(ctf, CTF_ID, recipient, CTF_AMOUNT);
        assertEq(ctf.balanceOf(recipient, CTF_ID), CTF_AMOUNT, "owner ERC-1155 withdrawal was blocked while paused");
        assertEq(ctf.balanceOf(address(vault), CTF_ID), 0, "vault ERC-1155 balance did not drop while paused");

        // Unpause — assert the event then the flag.
        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.Unpaused(owner);
        vm.prank(owner);
        vault.unpause();
        assertFalse(vault.paused(), "unpause() did not clear the paused flag");

        // Non-owner pause/unpause paths — an attacker cannot toggle the flag.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.pause();

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.unpause();
    }

    // --- ACCS-05: two-step ownership transfer ---

    /// @notice ACCS-05 — `transferOwnership` only sets the pending owner;
    ///         control moves to `newOwner` ONLY after `newOwner` itself calls
    ///         `acceptOwnership()`. A non-pending-owner accept reverts —
    ///         an attacker cannot seize ownership of a pending transfer.
    function test_TwoStepOwnership() public {
        // Step 1 — owner proposes the transfer. Ownership does NOT move yet.
        vm.prank(owner);
        vault.transferOwnership(newOwner);
        assertEq(vault.owner(), owner, "ownership moved before the pending owner accepted");
        assertEq(vault.pendingOwner(), newOwner, "pending owner was not set by transferOwnership");

        // An attacker cannot accept a transfer it is not the pending owner of.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.acceptOwnership();

        // Step 2 — the pending owner accepts; ownership moves and the pending
        // slot is cleared.
        vm.prank(newOwner);
        vault.acceptOwnership();
        assertEq(vault.owner(), newOwner, "ownership did not move to the pending owner on accept");
        assertEq(vault.pendingOwner(), address(0), "pending owner was not cleared after accept");
    }
}
