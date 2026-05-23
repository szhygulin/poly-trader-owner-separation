// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { Order, Side, SignatureType } from "../../src/libraries/OrderStructs.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockExchange } from "./mocks/MockExchange.sol";

/// @title VaultCancellationTest
/// @notice Unit tests for `cancelOrders(Order[])` and `incrementNonce()` on
///         `PolymarketVault` (Phase 4 Plan 03 — CLOB-06). Proves offline:
///         - both functions are gated by an inline dual-caller gate: the OWNER
///           and the TRADING KEY are authorised; every other caller reverts
///           `NotTradingKeyOrOwner()`;
///         - both route to the configured Exchange with the vault itself as
///           `msg.sender` — the Exchange's structural invariant
///           `msg.sender == order.maker` (verified
///           `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Trading.sol`
///           line 55) is satisfied because the vault IS the maker;
///         - neither function is gated by `paused` — cancellation is the
///           defensive primitive the owner needs DURING an incident and the
///           trading key needs for normal book management;
///         - both revert `ExchangeNotSet()` when `exchange == address(0)`,
///           surfacing a typed error instead of an opaque inner revert.
/// @dev    Style mirrors `VaultExchangeConfig.t.sol`: `is Test`, `makeAddr`
///         helpers, owner-wires `setCollateral` / `setConditionalTokens` /
///         `setExchange` / `setMaxFeeRateBps` in `setUp()` so the cancellation
///         passthrough has a target Exchange to route into. A SECOND
///         unconfigured vault drives the `ExchangeNotSet` revert paths.
contract VaultCancellationTest is Test {
    PolymarketVault internal vault;
    PolymarketVault internal unconfiguredVault; // deliberately never calls setExchange
    MockConditionalTokens internal ctf;
    MockERC20 internal usdc;
    MockERC20 internal pmct;
    MockExchange internal mockExchange;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal attacker = makeAddr("attacker");

    function setUp() public {
        usdc = new MockERC20();
        pmct = new MockERC20();
        ctf = new MockConditionalTokens();
        mockExchange = new MockExchange();
        vault = new PolymarketVault(owner, tradingKey);
        unconfiguredVault = new PolymarketVault(owner, tradingKey);

        // Owner-wires the configured vault so cancelOrders / incrementNonce
        // have a target Exchange to route into. Mirrors the Plan 02
        // `VaultExchangeConfig.t.sol::setUp` pattern.
        // V2 retrofit: PMCT must be set before setExchange.
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setConditionalTokens(address(ctf));
        vault.setPmct(address(pmct));
        vault.setExchange(address(mockExchange));
        vault.setMaxFeeRateBps(500);
        vm.stopPrank();
    }

    // ---------- Helpers ----------

    /// @notice Builds an Order with `maker = address(vault)` — the Exchange's
    ///         invariant `msg.sender == order.maker` requires this. Other
    ///         fields are arbitrary non-zero so the call passes through
    ///         intact for the mock to record.
    function _buildOrder() internal view returns (Order memory) {
        return Order({
            salt: 12345,
            maker: address(vault),
            signer: address(vault),
            taker: address(0),
            tokenId: 0xabcdef,
            makerAmount: 1_000_000,
            takerAmount: 2_000_000,
            expiration: 0,
            nonce: 0,
            feeRateBps: 100,
            side: Side.BUY,
            signatureType: SignatureType.POLY_1271,
            signature: ""
        });
    }

    /// @notice Builds a length-`n` Order[] memory array, each element a fresh
    ///         `_buildOrder()` with a salt-bumped distinct identity so the
    ///         mock can record each as a distinct entry.
    function _buildOrderArray(uint256 n) internal view returns (Order[] memory orders) {
        orders = new Order[](n);
        for (uint256 i; i < n; ++i) {
            orders[i] = _buildOrder();
            orders[i].salt = 12345 + i;
        }
    }

    // ---------- cancelOrders ----------

    /// @notice cancelOrders — the owner can call. The mock records the call
    ///         AND `msg.sender == address(vault)` (NOT the owner — the vault
    ///         is the caller from the Exchange's perspective).
    function test_CancelOrders_OwnerCanCall() public {
        Order[] memory orders = _buildOrderArray(2);
        vm.prank(owner);
        vault.cancelOrders(orders);

        assertEq(mockExchange.cancelOrdersCount(), 1, "cancelOrders was not recorded once");
        assertEq(mockExchange.cancelOrderSenders(0), address(vault), "first batch element sender was not the vault");
        assertEq(mockExchange.cancelOrderSenders(1), address(vault), "second batch element sender was not the vault");
    }

    /// @notice cancelOrders — the trading key can call. Same passthrough as
    ///         the owner; the mock again records `address(vault)` as sender.
    function test_CancelOrders_TradingKeyCanCall() public {
        Order[] memory orders = _buildOrderArray(1);
        vm.prank(tradingKey);
        vault.cancelOrders(orders);

        assertEq(mockExchange.cancelOrdersCount(), 1, "cancelOrders was not recorded once");
        assertEq(mockExchange.cancelOrderSenders(0), address(vault), "batch element sender was not the vault");
    }

    /// @notice cancelOrders — any address that is neither the owner nor the
    ///         trading key reverts `NotTradingKeyOrOwner`.
    function test_CancelOrders_RevertOnRandom() public {
        Order[] memory orders = _buildOrderArray(1);
        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKeyOrOwner.selector);
        vault.cancelOrders(orders);
    }

    /// @notice cancelOrders — Pitfall 8 / T-04-16: the mock records
    ///         `address(vault)` as msg.sender, NOT `tradingKey` and NOT the
    ///         owner. The Exchange's structural invariant
    ///         `msg.sender == order.maker` is satisfied because the vault IS
    ///         the maker of every order it produces.
    function test_CancelOrders_VaultIsMsgSender() public {
        Order[] memory orders = _buildOrderArray(1);
        vm.prank(tradingKey);
        vault.cancelOrders(orders);

        address recorded = mockExchange.cancelOrderSenders(0);
        assertEq(recorded, address(vault), "Exchange would not see the vault as msg.sender");
        assertTrue(recorded != tradingKey, "tradingKey leaked as msg.sender to the Exchange");
        assertTrue(recorded != owner, "owner leaked as msg.sender to the Exchange");
    }

    /// @notice cancelOrders — when no Exchange has been configured on the
    ///         vault the call reverts `ExchangeNotSet()` (typed-error path
    ///         instead of opaque inner revert). The `unconfiguredVault` in
    ///         this fixture is deployed but never `setExchange`-d.
    function test_CancelOrders_ExchangeNotSet() public {
        Order[] memory orders = _buildOrderArray(1);
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ExchangeNotSet.selector);
        unconfiguredVault.cancelOrders(orders);
    }

    /// @notice cancelOrders — a length-2 batch is passed through intact: the
    ///         mock records `cancelOrdersBatchSizes(0) == 2`, proving the
    ///         calldata array crossed the boundary without truncation.
    function test_CancelOrders_BatchSizeRecorded() public {
        Order[] memory orders = _buildOrderArray(2);
        vm.prank(owner);
        vault.cancelOrders(orders);

        assertEq(mockExchange.cancelOrdersBatchSizes(0), 2, "batch size not recorded as 2");
    }

    // ---------- incrementNonce ----------

    /// @notice incrementNonce — owner can call; mock records once.
    function test_IncrementNonce_OwnerCanCall() public {
        vm.prank(owner);
        vault.incrementNonce();
        assertEq(mockExchange.incrementNonceCount(), 1, "incrementNonce not recorded for owner");
        assertEq(mockExchange.incrementNonceSenders(0), address(vault), "owner-call sender was not the vault");
    }

    /// @notice incrementNonce — trading key can call; mock records once.
    function test_IncrementNonce_TradingKeyCanCall() public {
        vm.prank(tradingKey);
        vault.incrementNonce();
        assertEq(mockExchange.incrementNonceCount(), 1, "incrementNonce not recorded for trading key");
        assertEq(mockExchange.incrementNonceSenders(0), address(vault), "tradingKey-call sender was not the vault");
    }

    /// @notice incrementNonce — non-owner / non-trading-key reverts
    ///         `NotTradingKeyOrOwner`.
    function test_IncrementNonce_RevertOnRandom() public {
        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKeyOrOwner.selector);
        vault.incrementNonce();
    }

    /// @notice incrementNonce — the vault is `msg.sender` from the
    ///         Exchange's perspective. Same Pitfall 8 / T-04-16 invariant as
    ///         cancelOrders: `incrementNonce` operates on
    ///         `nonces[msg.sender]` (verified
    ///         `/tmp/poly-research/ctf-exchange/src/exchange/mixins/NonceManager.sol`
    ///         line 9-11) so the vault MUST be the caller for the bulk
    ///         invalidation to apply to the vault's own open orders.
    function test_IncrementNonce_VaultIsMsgSender() public {
        vm.prank(tradingKey);
        vault.incrementNonce();
        assertEq(
            mockExchange.incrementNonceSenders(0),
            address(vault),
            "Exchange would not see the vault as msg.sender for incrementNonce"
        );
    }

    /// @notice incrementNonce — unconfigured vault reverts `ExchangeNotSet`.
    function test_IncrementNonce_ExchangeNotSet() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ExchangeNotSet.selector);
        unconfiguredVault.incrementNonce();
    }

    // ---------- Pause is NOT a gate on cancellation ----------

    /// @notice cancelOrders — emergency pause does NOT gate cancellation. The
    ///         owner must be able to cancel DURING an incident; pausing then
    ///         being locked out of cancelling would be the worst possible
    ///         incident response. The owner-callable path stays open.
    function test_CancelOrders_NotPauseGated() public {
        vm.prank(owner);
        vault.pause();
        assertTrue(vault.paused(), "vault is not paused after pause()");

        Order[] memory orders = _buildOrderArray(1);
        vm.prank(owner);
        vault.cancelOrders(orders);

        assertEq(mockExchange.cancelOrdersCount(), 1, "owner cancelOrders blocked by paused");
    }

    /// @notice cancelOrders — emergency pause does NOT gate the trading
    ///         key's cancellation path either. Deliberate divergence from
    ///         `onlyTradingKey`'s pause gate: cancellation invalidates only
    ///         the vault's own orders and has no asset-movement path, so
    ///         leaving it open while paused is safe and matches the owner's
    ///         incident-response need.
    function test_CancelOrders_NotPauseGated_TradingKey() public {
        vm.prank(owner);
        vault.pause();

        Order[] memory orders = _buildOrderArray(1);
        vm.prank(tradingKey);
        vault.cancelOrders(orders);

        assertEq(mockExchange.cancelOrdersCount(), 1, "tradingKey cancelOrders blocked by paused");
    }
}
