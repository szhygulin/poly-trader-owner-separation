// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { IERC1155 } from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockExchange } from "./mocks/MockExchange.sol";

/// @title VaultExchangeConfigTest
/// @notice Unit tests for the owner-only Exchange integration setters added in
///         Phase 4 Plan 02 — `setExchange` and `setMaxFeeRateBps`.
/// @dev    Mirrors `VaultCtfActions.t.sol`'s style — `is Test`, `makeAddr`
///         helpers, `MockERC20`, `MockConditionalTokens`. Two `MockExchange`
///         instances let the "reconfig revokes old, grants new" assertion be
///         direct: after the second `setExchange` the OLD exchange must hold
///         zero allowance and the NEW exchange must hold max.
contract VaultExchangeConfigTest is Test {
    PolymarketVault internal vault;
    MockConditionalTokens internal ctf;
    MockERC20 internal usdc;
    MockExchange internal exchange1;
    MockExchange internal exchange2;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal attacker = makeAddr("attacker");

    /// @notice Event signatures the tests assert against — copied verbatim
    ///         from `PolymarketVault` so a renamed signature trips the test.
    event ExchangeSet(address indexed previous, address indexed current);
    event MaxFeeRateBpsSet(uint256 previous, uint256 current);

    function setUp() public {
        usdc = new MockERC20();
        ctf = new MockConditionalTokens();
        exchange1 = new MockExchange();
        exchange2 = new MockExchange();
        vault = new PolymarketVault(owner, tradingKey);
    }

    // ---------- setExchange ----------

    /// @notice setExchange — owner can set; non-owner (attacker) and the
    ///         trading key are both rejected with `OwnableUnauthorizedAccount`.
    function test_SetExchange_AccessControl() public {
        // owner can set
        vm.prank(owner);
        vault.setExchange(address(exchange1));
        assertEq(vault.exchange(), address(exchange1), "owner setExchange did not stick");

        // attacker — non-owner
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vm.prank(attacker);
        vault.setExchange(address(exchange2));

        // trading key is explicitly NOT the owner
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vm.prank(tradingKey);
        vault.setExchange(address(exchange2));
    }

    /// @notice setExchange — the first call emits `ExchangeSet(0, new)`.
    function test_SetExchange_EmitsEvent() public {
        vm.expectEmit(true, true, false, true, address(vault));
        emit ExchangeSet(address(0), address(exchange1));
        vm.prank(owner);
        vault.setExchange(address(exchange1));
    }

    /// @notice setExchange — after configuring collateral + CTF + exchange,
    ///         the configured Exchange holds max USDC allowance AND the
    ///         vault's ERC-1155 setApprovalForAll on the CTF.
    function test_SetExchange_GrantsAllowances() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setConditionalTokens(address(ctf));
        vault.setExchange(address(exchange1));
        vm.stopPrank();

        assertEq(
            usdc.allowance(address(vault), address(exchange1)),
            type(uint256).max,
            "USDC allowance to exchange1 not granted"
        );
        assertTrue(
            IERC1155(address(ctf)).isApprovedForAll(address(vault), address(exchange1)),
            "ERC-1155 approval to exchange1 not granted"
        );
    }

    /// @notice setExchange — on reconfig the OLD exchange's allowances are
    ///         revoked first, THEN the new exchange is granted (T-04-07 /
    ///         Pitfall 6).
    function test_SetExchange_RevokesOldAllowances() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setConditionalTokens(address(ctf));
        vault.setExchange(address(exchange1));
        // Confirm exchange1 is fully approved before the reconfig.
        assertEq(usdc.allowance(address(vault), address(exchange1)), type(uint256).max);
        assertTrue(IERC1155(address(ctf)).isApprovedForAll(address(vault), address(exchange1)));

        vault.setExchange(address(exchange2));
        vm.stopPrank();

        // OLD exchange: every allowance zeroed
        assertEq(
            usdc.allowance(address(vault), address(exchange1)), 0, "OLD exchange USDC allowance was not revoked"
        );
        assertFalse(
            IERC1155(address(ctf)).isApprovedForAll(address(vault), address(exchange1)),
            "OLD exchange ERC-1155 approval was not revoked"
        );
        // NEW exchange: max grant
        assertEq(
            usdc.allowance(address(vault), address(exchange2)),
            type(uint256).max,
            "NEW exchange USDC allowance not granted"
        );
        assertTrue(
            IERC1155(address(ctf)).isApprovedForAll(address(vault), address(exchange2)),
            "NEW exchange ERC-1155 approval not granted"
        );
    }

    /// @notice setExchange — when collateral AND conditionalTokens are both
    ///         unconfigured, the call still succeeds and updates storage
    ///         without any allowance side-effects (deferred grant — mirrors
    ///         Phase 3 setConditionalTokens precedent).
    function test_SetExchange_DeferredGrantWhenCollateralUnset() public {
        // Neither collateral nor CTF is set in setUp.
        vm.prank(owner);
        vault.setExchange(address(exchange1));
        assertEq(vault.exchange(), address(exchange1), "exchange storage not updated");
        // No allowance can have been granted to exchange1 because USDC and CTF
        // are still zero — there is no `collateral` or `conditionalTokens` to
        // call `forceApprove` / `setApprovalForAll` on.
        //
        // We additionally confirm that the call did not revert; reaching this
        // point already proves that.
    }

    /// @notice setExchange — passing `address(0)` to a configured vault
    ///         revokes the old exchange's allowances and clears storage.
    function test_SetExchange_ZeroAddressClearsIntegration() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setConditionalTokens(address(ctf));
        vault.setExchange(address(exchange1));
        vault.setExchange(address(0));
        vm.stopPrank();

        assertEq(vault.exchange(), address(0), "exchange storage not cleared");
        assertEq(
            usdc.allowance(address(vault), address(exchange1)),
            0,
            "old exchange USDC allowance not revoked on zero-set"
        );
        assertFalse(
            IERC1155(address(ctf)).isApprovedForAll(address(vault), address(exchange1)),
            "old exchange ERC-1155 approval not revoked on zero-set"
        );
    }

    // ---------- setMaxFeeRateBps ----------

    /// @notice setMaxFeeRateBps — owner can set; non-owner is rejected with
    ///         `OwnableUnauthorizedAccount`.
    function test_SetMaxFeeRateBps_AccessControl() public {
        vm.prank(owner);
        vault.setMaxFeeRateBps(50);
        assertEq(vault.maxFeeRateBps(), 50, "owner setMaxFeeRateBps did not stick");

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vm.prank(attacker);
        vault.setMaxFeeRateBps(100);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vm.prank(tradingKey);
        vault.setMaxFeeRateBps(100);
    }

    /// @notice setMaxFeeRateBps — any value above the Exchange's
    ///         MAX_FEE_RATE_BIPS (1000) reverts; 1000 is the inclusive
    ///         boundary.
    function test_SetMaxFeeRateBps_RejectAboveExchangeMax() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(PolymarketVault.FeeCapExceedsExchangeMax.selector, uint256(1001)));
        vault.setMaxFeeRateBps(1001);

        // 1000 succeeds — inclusive boundary
        vm.prank(owner);
        vault.setMaxFeeRateBps(1000);
        assertEq(vault.maxFeeRateBps(), 1000, "boundary value 1000 rejected");
    }

    /// @notice setMaxFeeRateBps — emits `MaxFeeRateBpsSet(prev, new)` and
    ///         stores the new value.
    function test_SetMaxFeeRateBps_EmitsEventAndStores() public {
        vm.expectEmit(false, false, false, true, address(vault));
        emit MaxFeeRateBpsSet(0, 50);
        vm.prank(owner);
        vault.setMaxFeeRateBps(50);
        assertEq(vault.maxFeeRateBps(), 50, "maxFeeRateBps storage not updated");
    }
}
