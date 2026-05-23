// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockExchange } from "./mocks/MockExchange.sol";
import { MockOnramp } from "./mocks/MockOnramp.sol";
import { MockOfframp } from "./mocks/MockOfframp.sol";

/// @title VaultCollateralModelTest
/// @notice Unit tests for the V2 retrofit Wave A collateral model — the new
///         PMCT / CollateralOnramp / CollateralOfframp surface on
///         `PolymarketVault`. Proves offline:
///         - `setPmct` is owner-only, updates storage, and emits `PmctSet`.
///         - `setCollateralOnramp` is owner-only and grants / revokes the
///           underlying's allowance to the onramp (revoke-then-grant).
///         - `setCollateralOfframp` is owner-only and grants / revokes the
///           PMCT allowance to the offramp.
///         - `setExchange` reverts `PmctNotSet` when PMCT is unconfigured,
///           AND on success grants PMCT (not the underlying) to the Exchange.
///         - `wrapCollateral` is owner-only, forwards the right (asset, to,
///           amount) tuple to the configured onramp with `address(this)` as
///           the recipient, and reverts the typed missing-config errors.
///         - `unwrapCollateral` is the symmetric counterpart of
///           `wrapCollateral`.
/// @dev    Style mirrors `VaultExchangeConfig.t.sol`. The MockOnramp /
///         MockOfframp record-only fixtures let the assertions inspect the
///         exact parameters the vault forwarded.
contract VaultCollateralModelTest is Test {
    PolymarketVault internal vault;
    MockERC20 internal usdc; // the underlying (USDC.e under V2)
    MockERC20 internal pmct; // the V2 trading collateral
    MockERC20 internal pmct2; // a second PMCT to drive reconfig assertions on offramp
    MockConditionalTokens internal ctf;
    MockExchange internal exchange;
    MockOnramp internal onramp1;
    MockOnramp internal onramp2;
    MockOfframp internal offramp1;
    MockOfframp internal offramp2;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal attacker = makeAddr("attacker");

    /// @notice Event signatures copied verbatim from `PolymarketVault`.
    event PmctSet(address indexed previous, address indexed current);
    event CollateralOnrampSet(address indexed previous, address indexed current);
    event CollateralOfframpSet(address indexed previous, address indexed current);
    event CollateralWrapped(uint256 amount);
    event CollateralUnwrapped(uint256 amount);

    function setUp() public {
        usdc = new MockERC20();
        pmct = new MockERC20();
        pmct2 = new MockERC20();
        ctf = new MockConditionalTokens();
        exchange = new MockExchange();
        onramp1 = new MockOnramp();
        onramp2 = new MockOnramp();
        offramp1 = new MockOfframp();
        offramp2 = new MockOfframp();
        vault = new PolymarketVault(owner, tradingKey);
    }

    // ---------- setPmct ----------

    /// @notice setPmct — owner can set; non-owner and trading key both revert
    ///         `OwnableUnauthorizedAccount`.
    function test_SetPmct_AccessControl() public {
        vm.prank(owner);
        vault.setPmct(address(pmct));
        assertEq(vault.pmct(), address(pmct), "owner setPmct did not stick");

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vm.prank(attacker);
        vault.setPmct(address(pmct2));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vm.prank(tradingKey);
        vault.setPmct(address(pmct2));
    }

    /// @notice setPmct — emits `PmctSet(prev, new)` on the storage transition.
    function test_SetPmct_EmitsEvent() public {
        vm.expectEmit(true, true, false, false, address(vault));
        emit PmctSet(address(0), address(pmct));
        vm.prank(owner);
        vault.setPmct(address(pmct));
    }

    /// @notice setPmct — does NOT grant any allowance on its own. The
    ///         Exchange-side allowance lives in `setExchange`; the
    ///         offramp-side allowance lives in `setCollateralOfframp`.
    function test_SetPmct_DoesNotGrantAllowances() public {
        vm.prank(owner);
        vault.setPmct(address(pmct));
        assertEq(pmct.allowance(address(vault), address(exchange)), 0, "setPmct unexpectedly granted Exchange allowance");
        assertEq(
            pmct.allowance(address(vault), address(offramp1)), 0, "setPmct unexpectedly granted offramp allowance"
        );
    }

    // ---------- setExchange + PMCT interaction ----------

    /// @notice setExchange — reverts `PmctNotSet` if PMCT is not configured.
    function test_SetExchange_RevertsWithoutPmct() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.PmctNotSet.selector);
        vault.setExchange(address(exchange));
    }

    /// @notice setExchange — after PMCT is configured, the Exchange receives
    ///         max PMCT allowance. The underlying (USDC) is NOT granted to
    ///         the Exchange under V2.
    function test_SetExchange_GrantsPmctNotUsdc() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setPmct(address(pmct));
        vault.setExchange(address(exchange));
        vm.stopPrank();

        assertEq(
            pmct.allowance(address(vault), address(exchange)),
            type(uint256).max,
            "Exchange did not receive PMCT max allowance"
        );
        assertEq(
            usdc.allowance(address(vault), address(exchange)),
            0,
            "Exchange unexpectedly received an allowance on the underlying USDC"
        );
    }

    // ---------- setCollateralOnramp ----------

    /// @notice setCollateralOnramp — owner can set; non-owner reverts
    ///         `OwnableUnauthorizedAccount`.
    function test_SetCollateralOnramp_AccessControl() public {
        vm.prank(owner);
        vault.setCollateralOnramp(address(onramp1));
        assertEq(vault.collateralOnramp(), address(onramp1), "owner setCollateralOnramp did not stick");

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vm.prank(attacker);
        vault.setCollateralOnramp(address(onramp2));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vm.prank(tradingKey);
        vault.setCollateralOnramp(address(onramp2));
    }

    /// @notice setCollateralOnramp — when collateral is configured, the
    ///         onramp receives max allowance on the underlying.
    function test_SetCollateralOnramp_GrantsUnderlyingAllowance() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setCollateralOnramp(address(onramp1));
        vm.stopPrank();

        assertEq(
            usdc.allowance(address(vault), address(onramp1)),
            type(uint256).max,
            "onramp1 did not receive max USDC allowance"
        );
    }

    /// @notice setCollateralOnramp — when collateral is NOT yet configured,
    ///         the call succeeds (storage updates, event fires) but no
    ///         allowance is granted (deferred grant — mirrors setExchange
    ///         when CTF is unset).
    function test_SetCollateralOnramp_DeferredWhenCollateralUnset() public {
        vm.prank(owner);
        vault.setCollateralOnramp(address(onramp1));
        assertEq(vault.collateralOnramp(), address(onramp1), "storage not updated");
        // No allowance grant — collateral is still address(0).
        assertEq(usdc.allowance(address(vault), address(onramp1)), 0, "deferred allowance unexpectedly granted");
    }

    /// @notice setCollateralOnramp — reconfig revokes the OLD onramp's
    ///         allowance on the underlying FIRST, then grants the NEW onramp.
    function test_SetCollateralOnramp_RevokesOldOnReconfig() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setCollateralOnramp(address(onramp1));
        assertEq(usdc.allowance(address(vault), address(onramp1)), type(uint256).max);

        vault.setCollateralOnramp(address(onramp2));
        vm.stopPrank();

        assertEq(
            usdc.allowance(address(vault), address(onramp1)),
            0,
            "OLD onramp underlying allowance was not revoked"
        );
        assertEq(
            usdc.allowance(address(vault), address(onramp2)),
            type(uint256).max,
            "NEW onramp underlying allowance was not granted"
        );
    }

    /// @notice setCollateralOnramp — emits `CollateralOnrampSet(prev, new)`.
    function test_SetCollateralOnramp_EmitsEvent() public {
        vm.expectEmit(true, true, false, false, address(vault));
        emit CollateralOnrampSet(address(0), address(onramp1));
        vm.prank(owner);
        vault.setCollateralOnramp(address(onramp1));
    }

    // ---------- setCollateralOfframp ----------

    /// @notice setCollateralOfframp — owner can set; non-owner reverts.
    function test_SetCollateralOfframp_AccessControl() public {
        vm.prank(owner);
        vault.setCollateralOfframp(address(offramp1));
        assertEq(vault.collateralOfframp(), address(offramp1), "owner setCollateralOfframp did not stick");

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vm.prank(attacker);
        vault.setCollateralOfframp(address(offramp2));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vm.prank(tradingKey);
        vault.setCollateralOfframp(address(offramp2));
    }

    /// @notice setCollateralOfframp — when PMCT is configured, the offramp
    ///         receives max allowance on PMCT (not on the underlying).
    function test_SetCollateralOfframp_GrantsPmctAllowance() public {
        vm.startPrank(owner);
        vault.setPmct(address(pmct));
        vault.setCollateralOfframp(address(offramp1));
        vm.stopPrank();

        assertEq(
            pmct.allowance(address(vault), address(offramp1)),
            type(uint256).max,
            "offramp1 did not receive max PMCT allowance"
        );
    }

    /// @notice setCollateralOfframp — when PMCT is NOT yet configured, the
    ///         call succeeds but no allowance is granted (deferred grant).
    function test_SetCollateralOfframp_DeferredWhenPmctUnset() public {
        vm.prank(owner);
        vault.setCollateralOfframp(address(offramp1));
        assertEq(vault.collateralOfframp(), address(offramp1), "storage not updated");
        assertEq(
            pmct.allowance(address(vault), address(offramp1)),
            0,
            "deferred PMCT allowance unexpectedly granted"
        );
    }

    /// @notice setCollateralOfframp — reconfig revokes the OLD offramp's
    ///         PMCT allowance FIRST, then grants the NEW offramp.
    function test_SetCollateralOfframp_RevokesOldOnReconfig() public {
        vm.startPrank(owner);
        vault.setPmct(address(pmct));
        vault.setCollateralOfframp(address(offramp1));
        assertEq(pmct.allowance(address(vault), address(offramp1)), type(uint256).max);

        vault.setCollateralOfframp(address(offramp2));
        vm.stopPrank();

        assertEq(
            pmct.allowance(address(vault), address(offramp1)),
            0,
            "OLD offramp PMCT allowance was not revoked"
        );
        assertEq(
            pmct.allowance(address(vault), address(offramp2)),
            type(uint256).max,
            "NEW offramp PMCT allowance was not granted"
        );
    }

    /// @notice setCollateralOfframp — emits `CollateralOfframpSet(prev, new)`.
    function test_SetCollateralOfframp_EmitsEvent() public {
        vm.expectEmit(true, true, false, false, address(vault));
        emit CollateralOfframpSet(address(0), address(offramp1));
        vm.prank(owner);
        vault.setCollateralOfframp(address(offramp1));
    }

    // ---------- wrapCollateral ----------

    /// @notice wrapCollateral — owner-only. The trading key and arbitrary
    ///         callers both revert `OwnableUnauthorizedAccount` — wrapping is
    ///         a custody decision (preserves the structural withdrawal-key-
    ///         only-can-move-value guarantee).
    function test_WrapCollateral_OwnerOnly() public {
        // Configure the full happy-path wiring first.
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setCollateralOnramp(address(onramp1));
        vm.stopPrank();

        // Trading key can NOT wrap.
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vm.prank(tradingKey);
        vault.wrapCollateral(1_000e6);

        // Attacker can NOT wrap.
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vm.prank(attacker);
        vault.wrapCollateral(1_000e6);

        // Owner CAN wrap.
        vm.prank(owner);
        vault.wrapCollateral(1_000e6);
        assertEq(onramp1.wrapCount(), 1, "owner wrap call was not recorded");
    }

    /// @notice wrapCollateral — forwards the exact (asset, recipient, amount)
    ///         tuple the V2 onramp expects. Recipient is `address(this)` so
    ///         the wrapped PMCT lands back in the vault — no external-
    ///         recipient asset-movement path.
    function test_WrapCollateral_ForwardsExactParameters() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setCollateralOnramp(address(onramp1));
        vm.stopPrank();

        uint256 amount = 12_345e6;
        vm.prank(owner);
        vault.wrapCollateral(amount);

        assertEq(onramp1.wrapCount(), 1, "wrapCount not 1");
        assertEq(onramp1.wrapAssets(0), address(usdc), "asset not the configured underlying");
        assertEq(onramp1.wrapRecipients(0), address(vault), "recipient is not the vault");
        assertEq(onramp1.wrapAmounts(0), amount, "amount was not forwarded exactly");
        assertEq(onramp1.wrapSenders(0), address(vault), "msg.sender at the onramp is not the vault");
    }

    /// @notice wrapCollateral — emits `CollateralWrapped(amount)`.
    function test_WrapCollateral_EmitsEvent() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setCollateralOnramp(address(onramp1));
        vm.stopPrank();

        vm.expectEmit(false, false, false, true, address(vault));
        emit CollateralWrapped(7_777);
        vm.prank(owner);
        vault.wrapCollateral(7_777);
    }

    /// @notice wrapCollateral — reverts `CollateralOnrampNotSet` when the
    ///         onramp address is zero.
    function test_WrapCollateral_RevertsWithoutOnramp() public {
        vm.prank(owner);
        vault.setCollateral(address(usdc));

        vm.prank(owner);
        vm.expectRevert(PolymarketVault.CollateralOnrampNotSet.selector);
        vault.wrapCollateral(1);
    }

    /// @notice wrapCollateral — reverts `CollateralNotSet` when the
    ///         underlying is unset, even if the onramp is set.
    function test_WrapCollateral_RevertsWithoutCollateral() public {
        vm.prank(owner);
        vault.setCollateralOnramp(address(onramp1));

        vm.prank(owner);
        vm.expectRevert(PolymarketVault.CollateralNotSet.selector);
        vault.wrapCollateral(1);
    }

    // ---------- unwrapCollateral ----------

    /// @notice unwrapCollateral — owner-only. Symmetric to wrapCollateral.
    function test_UnwrapCollateral_OwnerOnly() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setPmct(address(pmct));
        vault.setCollateralOfframp(address(offramp1));
        vm.stopPrank();

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vm.prank(tradingKey);
        vault.unwrapCollateral(1_000e6);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vm.prank(attacker);
        vault.unwrapCollateral(1_000e6);

        vm.prank(owner);
        vault.unwrapCollateral(1_000e6);
        assertEq(offramp1.unwrapCount(), 1, "owner unwrap call was not recorded");
    }

    /// @notice unwrapCollateral — forwards (asset, recipient, amount) with
    ///         `recipient == address(this)`. The output asset is the
    ///         configured underlying — V2 callers pass the underlying to
    ///         `unwrap` and receive that underlying back.
    function test_UnwrapCollateral_ForwardsExactParameters() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setPmct(address(pmct));
        vault.setCollateralOfframp(address(offramp1));
        vm.stopPrank();

        uint256 amount = 99_999e6;
        vm.prank(owner);
        vault.unwrapCollateral(amount);

        assertEq(offramp1.unwrapCount(), 1, "unwrapCount not 1");
        assertEq(offramp1.unwrapAssets(0), address(usdc), "output asset not the configured underlying");
        assertEq(offramp1.unwrapRecipients(0), address(vault), "recipient is not the vault");
        assertEq(offramp1.unwrapAmounts(0), amount, "amount was not forwarded exactly");
        assertEq(offramp1.unwrapSenders(0), address(vault), "msg.sender at the offramp is not the vault");
    }

    /// @notice unwrapCollateral — emits `CollateralUnwrapped(amount)`.
    function test_UnwrapCollateral_EmitsEvent() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setPmct(address(pmct));
        vault.setCollateralOfframp(address(offramp1));
        vm.stopPrank();

        vm.expectEmit(false, false, false, true, address(vault));
        emit CollateralUnwrapped(4_242);
        vm.prank(owner);
        vault.unwrapCollateral(4_242);
    }

    /// @notice unwrapCollateral — reverts `CollateralOfframpNotSet` when the
    ///         offramp address is zero.
    function test_UnwrapCollateral_RevertsWithoutOfframp() public {
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setPmct(address(pmct));
        vm.stopPrank();

        vm.prank(owner);
        vm.expectRevert(PolymarketVault.CollateralOfframpNotSet.selector);
        vault.unwrapCollateral(1);
    }

    /// @notice unwrapCollateral — reverts `CollateralNotSet` when the
    ///         underlying is unset, even if PMCT and the offramp are set.
    function test_UnwrapCollateral_RevertsWithoutCollateral() public {
        vm.startPrank(owner);
        vault.setPmct(address(pmct));
        vault.setCollateralOfframp(address(offramp1));
        vm.stopPrank();

        vm.prank(owner);
        vm.expectRevert(PolymarketVault.CollateralNotSet.selector);
        vault.unwrapCollateral(1);
    }

    // ---------- setPmct revoke-then-grant hardening (review M1 / M2) ----------
    //
    // The setter has to rotate PMCT-side allowances on every wired downstream
    // (`exchange`, `ctfAdapter`, `collateralOfframp`) and refuse to clear PMCT
    // while ANY downstream is still wired — otherwise the vault can reach
    // `pmct == 0 && exchange != 0` (an asymmetric break of the invariant
    // `setExchange` already enforces in the other direction).

    /// @notice setPmct rotation — when ALL three PMCT downstreams are wired,
    ///         a rotation from PMCT A to PMCT B zeros A's allowance to every
    ///         downstream AND max-grants B to every downstream. Mirrors the
    ///         post-condition of a fresh wiring sequence.
    function test_SetPmct_RotatesAllowancesAcrossDownstream() public {
        // Use the existing offramp1 + a fresh "adapter" address for the
        // ctfAdapter slot. setCtfAdapter only reads the address — the
        // allowance assertions read storage on the ERC-20 directly.
        address adapter = makeAddr("ctfAdapter");

        vm.startPrank(owner);
        vault.setPmct(address(pmct));
        vault.setExchange(address(exchange));
        vault.setCtfAdapter(adapter);
        vault.setCollateralOfframp(address(offramp1));

        // PMCT A is wired to all three downstreams.
        assertEq(pmct.allowance(address(vault), address(exchange)), type(uint256).max);
        assertEq(pmct.allowance(address(vault), adapter), type(uint256).max);
        assertEq(pmct.allowance(address(vault), address(offramp1)), type(uint256).max);

        // Rotate to PMCT B.
        vault.setPmct(address(pmct2));
        vm.stopPrank();

        // OLD PMCT's allowance to every downstream is zeroed.
        assertEq(
            pmct.allowance(address(vault), address(exchange)),
            0,
            "OLD PMCT allowance to exchange not revoked on setPmct rotation"
        );
        assertEq(
            pmct.allowance(address(vault), adapter),
            0,
            "OLD PMCT allowance to ctfAdapter not revoked on setPmct rotation"
        );
        assertEq(
            pmct.allowance(address(vault), address(offramp1)),
            0,
            "OLD PMCT allowance to collateralOfframp not revoked on setPmct rotation"
        );

        // NEW PMCT's allowance to every downstream is max.
        assertEq(
            pmct2.allowance(address(vault), address(exchange)),
            type(uint256).max,
            "NEW PMCT allowance to exchange not granted on setPmct rotation"
        );
        assertEq(
            pmct2.allowance(address(vault), adapter),
            type(uint256).max,
            "NEW PMCT allowance to ctfAdapter not granted on setPmct rotation"
        );
        assertEq(
            pmct2.allowance(address(vault), address(offramp1)),
            type(uint256).max,
            "NEW PMCT allowance to collateralOfframp not granted on setPmct rotation"
        );
    }

    /// @notice setPmct clear — `setPmct(address(0))` reverts
    ///         `PmctInUseByDownstream` while ANY downstream still consumes PMCT.
    ///         Symmetric to `setExchange`'s `PmctNotSet` guard — closes the
    ///         asymmetric invariant gap.
    function test_SetPmct_ClearRevertsWhileDownstreamWired() public {
        vm.startPrank(owner);
        vault.setPmct(address(pmct));
        vault.setExchange(address(exchange));

        vm.expectRevert(PolymarketVault.PmctInUseByDownstream.selector);
        vault.setPmct(address(0));
        vm.stopPrank();

        // Storage unchanged.
        assertEq(vault.pmct(), address(pmct), "PMCT storage moved despite PmctInUseByDownstream revert");
    }

    /// @notice setPmct clear — once every downstream is unwired,
    ///         `setPmct(address(0))` succeeds (the canonical unwire order).
    function test_SetPmct_ClearSucceedsAfterDownstreamUnwired() public {
        address adapter = makeAddr("ctfAdapter");

        vm.startPrank(owner);
        vault.setPmct(address(pmct));
        vault.setExchange(address(exchange));
        vault.setCtfAdapter(adapter);
        vault.setCollateralOfframp(address(offramp1));

        // Unwire each downstream first.
        vault.setExchange(address(0));
        vault.setCtfAdapter(address(0));
        vault.setCollateralOfframp(address(0));

        // Now setPmct(0) succeeds.
        vault.setPmct(address(0));
        vm.stopPrank();

        assertEq(vault.pmct(), address(0), "PMCT not cleared after every downstream was unwired");
    }

    // ---------- setCollateral revoke-then-grant (review LOW) ----------

    /// @notice setCollateral rotation — the OLD collateral's max allowance
    ///         to the configured CTF is revoked FIRST (mirrors the
    ///         `setConditionalTokens` revoke-then-grant precedent already
    ///         applied on the other slot). Phase-1-era carry-over made
    ///         visible by the V2 retrofit's other setters.
    function test_SetCollateral_RevokesOldAllowance() public {
        // pmct2 plays the second-underlying role here — it is a MockERC20.
        // setCollateral does not care what token sits in the slot.
        vm.startPrank(owner);
        vault.setConditionalTokens(address(ctf));
        vault.setCollateral(address(usdc));
        assertEq(
            usdc.allowance(address(vault), address(ctf)),
            type(uint256).max,
            "first collateral did not receive max CTF allowance"
        );

        vault.setCollateral(address(pmct2));
        vm.stopPrank();

        assertEq(
            usdc.allowance(address(vault), address(ctf)),
            0,
            "OLD collateral allowance to CTF not revoked on setCollateral rotation"
        );
        assertEq(
            pmct2.allowance(address(vault), address(ctf)),
            type(uint256).max,
            "NEW collateral allowance to CTF not granted on setCollateral rotation"
        );
    }

    /// @notice setPmct rotation — with only ONE downstream wired the setter
    ///         only touches that downstream's allowance (no spurious zeroing
    ///         or granting on unwired slots, which would cost gas and obscure
    ///         the audit trail).
    function test_SetPmct_PartiallyWiredRevokeOnRotation() public {
        // Wire exchange only — adapter + offramp deliberately left at zero.
        vm.startPrank(owner);
        vault.setPmct(address(pmct));
        vault.setExchange(address(exchange));

        // Pre-condition: exchange has max PMCT A allowance; the other
        // (unwired) addresses have nothing.
        assertEq(pmct.allowance(address(vault), address(exchange)), type(uint256).max);
        assertEq(pmct.allowance(address(vault), address(offramp1)), 0);

        // Rotate PMCT.
        vault.setPmct(address(pmct2));
        vm.stopPrank();

        // Exchange's PMCT A allowance is now zero; its PMCT B allowance is max.
        assertEq(pmct.allowance(address(vault), address(exchange)), 0, "OLD PMCT not revoked on the wired exchange");
        assertEq(
            pmct2.allowance(address(vault), address(exchange)),
            type(uint256).max,
            "NEW PMCT not granted on the wired exchange"
        );

        // Offramp was never wired — both old and new PMCT allowances to it
        // are still zero (no spurious approve call was issued).
        assertEq(pmct.allowance(address(vault), address(offramp1)), 0);
        assertEq(pmct2.allowance(address(vault), address(offramp1)), 0);
    }
}
