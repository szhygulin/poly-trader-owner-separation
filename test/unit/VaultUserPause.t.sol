// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockExchange } from "./mocks/MockExchange.sol";

/// @title VaultUserPauseTest
/// @notice Unit tests for `pauseUserOnExchange()` and
///         `unpauseUserOnExchange()` on `PolymarketVault` (V2 retarget of
///         CLOB-06). Proves offline:
///         - `pauseUserOnExchange` is gated by an inline dual-caller gate
///           identical to the V1 `cancelOrders` model — the OWNER and the
///           TRADING KEY are both authorised; every other caller reverts
///           `NotTradingKeyOrOwner()`.
///         - `unpauseUserOnExchange` is OWNER-ONLY — asymmetric with pause
///           (a compromised trading key may self-pause to halt damage but
///           may NOT silently undo its own pause; only the withdrawal key
///           may resume trading).
///         - Both functions route to the configured V2 Exchange with the
///           vault itself as `msg.sender` — the Exchange's per-user pause
///           keys on `msg.sender` (verified
///           `/tmp/poly-research/ctf-exchange-v2/src/exchange/mixins/UserPausable.sol:27-38`)
///           so the vault MUST be the caller for the pause to apply to the
///           vault's own open orders.
///         - Neither function is gated by `paused` — pause-on-exchange is
///           the defensive primitive that the owner needs DURING an incident.
///         - Both revert `ExchangeNotSet()` when `exchange == address(0)`,
///           surfacing a typed error instead of an opaque inner revert.
/// @dev    Style mirrors `VaultExchangeConfig.t.sol`: `is Test`, `makeAddr`
///         helpers, owner-wires `setCollateral` / `setConditionalTokens` /
///         `setPmct` / `setExchange` in `setUp()`. A SECOND unconfigured
///         vault drives the `ExchangeNotSet` revert paths.
contract VaultUserPauseTest is Test {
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

        // Owner-wires the configured vault so pauseUserOnExchange /
        // unpauseUserOnExchange have a target Exchange to route into.
        // V2 retrofit: PMCT must be set before setExchange.
        vm.startPrank(owner);
        vault.setCollateral(address(usdc));
        vault.setConditionalTokens(address(ctf));
        vault.setPmct(address(pmct));
        vault.setExchange(address(mockExchange));
        vm.stopPrank();
    }

    // ---------- pauseUserOnExchange ----------

    /// @notice pauseUserOnExchange — the owner can call. The mock records
    ///         `msg.sender == address(vault)` (NOT the owner — the vault
    ///         is the caller from the Exchange's perspective).
    function test_PauseUserOnExchange_OwnerCanCall() public {
        vm.prank(owner);
        vault.pauseUserOnExchange();

        assertEq(mockExchange.pauseUserCount(), 1, "pauseUser was not recorded once");
        assertEq(mockExchange.pauseUserSenders(0), address(vault), "owner-call sender was not the vault");
    }

    /// @notice pauseUserOnExchange — the trading key can call. Same dual-
    ///         caller authority as the owner; the mock again records
    ///         `address(vault)` as sender.
    function test_PauseUserOnExchange_TradingKeyCanCall() public {
        vm.prank(tradingKey);
        vault.pauseUserOnExchange();

        assertEq(mockExchange.pauseUserCount(), 1, "pauseUser was not recorded once");
        assertEq(mockExchange.pauseUserSenders(0), address(vault), "tradingKey-call sender was not the vault");
    }

    /// @notice pauseUserOnExchange — any address that is neither the owner
    ///         nor the trading key reverts `NotTradingKeyOrOwner`.
    function test_PauseUserOnExchange_RevertOnRandom() public {
        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKeyOrOwner.selector);
        vault.pauseUserOnExchange();
    }

    /// @notice pauseUserOnExchange — the mock records `address(vault)` as
    ///         msg.sender, NOT `tradingKey` and NOT the owner. The V2
    ///         Exchange's `pauseUser` keys on `msg.sender`; the vault MUST
    ///         be the caller for the pause to apply to the vault's own
    ///         open orders (Pitfall 8 / T-04-16 invariant preserved
    ///         across V1 → V2).
    function test_PauseUserOnExchange_VaultIsMsgSender() public {
        vm.prank(tradingKey);
        vault.pauseUserOnExchange();

        address recorded = mockExchange.pauseUserSenders(0);
        assertEq(recorded, address(vault), "Exchange would not see the vault as msg.sender");
        assertTrue(recorded != tradingKey, "tradingKey leaked as msg.sender to the Exchange");
        assertTrue(recorded != owner, "owner leaked as msg.sender to the Exchange");
    }

    /// @notice pauseUserOnExchange — when no Exchange has been configured
    ///         on the vault the call reverts `ExchangeNotSet()` (typed-
    ///         error path instead of opaque inner revert).
    function test_PauseUserOnExchange_ExchangeNotSet() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ExchangeNotSet.selector);
        unconfiguredVault.pauseUserOnExchange();
    }

    // ---------- unpauseUserOnExchange — OWNER-ONLY (asymmetric) ----------

    /// @notice unpauseUserOnExchange — the owner can call.
    function test_UnpauseUserOnExchange_OwnerCanCall() public {
        vm.prank(owner);
        vault.unpauseUserOnExchange();

        assertEq(mockExchange.unpauseUserCount(), 1, "unpauseUser was not recorded once");
        assertEq(mockExchange.unpauseUserSenders(0), address(vault), "owner-call sender was not the vault");
    }

    /// @notice unpauseUserOnExchange — the trading key CANNOT call. The
    ///         asymmetric gating is the V2 retrofit's hardening: a
    ///         compromised trading key may pause but may NOT resume. The
    ///         revert path is `OwnableUnauthorizedAccount` (the
    ///         `onlyOwner` modifier).
    function test_UnpauseUserOnExchange_TradingKeyCannotCall() public {
        vm.prank(tradingKey);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vault.unpauseUserOnExchange();
    }

    /// @notice unpauseUserOnExchange — a random address cannot call either.
    function test_UnpauseUserOnExchange_RevertOnRandom() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.unpauseUserOnExchange();
    }

    /// @notice unpauseUserOnExchange — vault is `msg.sender` to the
    ///         Exchange.
    function test_UnpauseUserOnExchange_VaultIsMsgSender() public {
        vm.prank(owner);
        vault.unpauseUserOnExchange();

        assertEq(
            mockExchange.unpauseUserSenders(0),
            address(vault),
            "Exchange would not see the vault as msg.sender for unpauseUser"
        );
    }

    /// @notice unpauseUserOnExchange — unconfigured vault reverts
    ///         `ExchangeNotSet`.
    function test_UnpauseUserOnExchange_ExchangeNotSet() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ExchangeNotSet.selector);
        unconfiguredVault.unpauseUserOnExchange();
    }

    // ---------- Pause is NOT a gate on pause-on-exchange ----------

    /// @notice pauseUserOnExchange — the vault's emergency `paused` flag
    ///         does NOT gate this call. The owner must be able to
    ///         self-pause on the Exchange DURING an incident; the vault's
    ///         emergency pause and the Exchange's per-user pause are
    ///         orthogonal defensive primitives.
    function test_PauseUserOnExchange_NotPauseGated() public {
        vm.prank(owner);
        vault.pause();
        assertTrue(vault.paused(), "vault is not paused after pause()");

        vm.prank(owner);
        vault.pauseUserOnExchange();
        assertEq(mockExchange.pauseUserCount(), 1, "owner pauseUserOnExchange blocked by vault.paused");
    }

    /// @notice pauseUserOnExchange — the trading-key path is also NOT
    ///         pause-gated. A compromised trading key can self-pause on
    ///         the Exchange even after the owner has emergency-paused the
    ///         vault — these are two layered controls, not one.
    function test_PauseUserOnExchange_NotPauseGated_TradingKey() public {
        vm.prank(owner);
        vault.pause();

        vm.prank(tradingKey);
        vault.pauseUserOnExchange();
        assertEq(mockExchange.pauseUserCount(), 1, "tradingKey pauseUserOnExchange blocked by vault.paused");
    }

    /// @notice unpauseUserOnExchange — likewise NOT pause-gated. The owner
    ///         can clear the Exchange-side pause even with the vault's
    ///         emergency pause still active.
    function test_UnpauseUserOnExchange_NotPauseGated() public {
        vm.prank(owner);
        vault.pause();

        vm.prank(owner);
        vault.unpauseUserOnExchange();
        assertEq(mockExchange.unpauseUserCount(), 1, "owner unpauseUserOnExchange blocked by vault.paused");
    }
}
