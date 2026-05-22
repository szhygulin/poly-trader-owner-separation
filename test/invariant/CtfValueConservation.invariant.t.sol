// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { StdInvariant } from "forge-std/StdInvariant.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockConditionalTokens } from "../unit/mocks/MockConditionalTokens.sol";
import { MockERC20 } from "../unit/mocks/MockERC20.sol";
import { CtfHandler } from "./handlers/CtfHandler.sol";

/// @title CtfValueConservationInvariant
/// @notice Value-conservation invariant suite for the Phase 3 CTF entrypoints.
///         The fuzzer drives only the bounded `CtfHandler` actor surface — a
///         trading key issuing `splitPosition` / `mergePositions` against one
///         whitelisted binary market. The suite proves two properties across
///         every fuzzed sequence:
///         - the vault's total economic value (USDC + complete outcome-token
///           sets) never changes — split/merge only TRANSFORM value, they never
///           reduce or create it;
///         - no value ever reaches an EOA — the trading key and an unrelated
///           attacker address both hold zero USDC and zero outcome tokens.
/// @dev    This suite COMPLEMENTS `test_NoTradingKeyEntrypoint` in
///         `VaultAccessControl.t.sol`. The unit test proves a single
///         split+merge round trip is value-preserving and recipient-free; this
///         invariant proves no *sequence* of trading-key split/merge calls —
///         across `runs = 256` × `depth = 64` randomized sequences — can change
///         the vault's total value or leak value to an EOA. Together: the
///         trading key cannot extract value through the CTF path by any means,
///         single-call or sequential.
///
///         The economic-value measure: `splitPosition` consumes `amount` USDC
///         and mints `amount` of BOTH outcome tokens — i.e. `amount` complete
///         sets, each redeemable for one USDC. `mergePositions` is the exact
///         inverse. So `USDC + completeSets` is conserved EXACTLY — the
///         invariant asserts equality, not a one-sided bound. A complete set is
///         `min(YES, NO)`; since split mints and merge burns both legs in equal
///         amounts the two balances stay equal, so `min` is exact.
///
///         The invariant profile sets `fail_on_revert = false`; the handler
///         bounds every split/merge amount to the reachable state space, so a
///         revert inside a handler action would signal a genuine vault bug
///         rather than an out-of-range fuzz input.
contract CtfValueConservationInvariant is StdInvariant, Test {
    PolymarketVault internal vault;
    MockConditionalTokens internal ctf;
    MockERC20 internal usdc;
    CtfHandler internal handler;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");

    /// @notice An EOA that is never authorized for anything — the invariant
    ///         asserts no fuzzed sequence ever credits it value.
    address internal attacker = makeAddr("attacker");

    // One whitelisted binary market — all ids non-zero and pairwise distinct.
    bytes32 internal constant CONDITION = bytes32(uint256(0xC0FFEE));
    uint256 internal constant YES_ID = 7001;
    uint256 internal constant NO_ID = 7002;

    /// @notice The vault's starting USDC balance — the full economic value the
    ///         invariant protects.
    uint256 internal constant VAULT_USDC = 1_000_000e6;

    /// @notice The mock's deterministic position ids for the binary market's
    ///         two index sets (1 = YES, 2 = NO).
    uint256 internal yesPositionId;
    uint256 internal noPositionId;

    /// @notice The vault's total economic value recorded before any fuzzing —
    ///         the value-conservation invariant asserts the live total always
    ///         equals this.
    uint256 internal startingValue;

    function setUp() public {
        usdc = new MockERC20();
        ctf = new MockConditionalTokens();
        vault = new PolymarketVault(owner, tradingKey);

        // Owner-whitelist one binary market and configure the integration
        // addresses. Collateral first, then the CTF — `setConditionalTokens`
        // grants the scoped allowance once both are set.
        vm.prank(owner);
        vault.addMarket(CONDITION, YES_ID, NO_ID);
        vm.prank(owner);
        vault.setCollateral(address(usdc));
        vm.prank(owner);
        vault.setConditionalTokens(address(ctf));

        // Fund the vault with USDC so the handler's splits have collateral to
        // convert.
        usdc.mint(address(vault), VAULT_USDC);

        // The mock derives position ids as keccak256(abi.encode(conditionId,
        // indexSet)); indexSet 1 = YES, 2 = NO.
        yesPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(1))));
        noPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(2))));

        // Record the starting total economic value: USDC plus complete sets.
        // No splits have run yet, so the vault holds no outcome tokens and the
        // starting value is simply the funded USDC balance.
        startingValue = _vaultTotalValue();

        handler = new CtfHandler(vault, usdc, ctf, tradingKey, CONDITION);

        // Register ONLY the handler — the fuzzer drives the vault exclusively
        // through the bounded trading-key handler surface, never directly.
        targetContract(address(handler));
    }

    /// @notice The vault's total economic value: its USDC balance plus the
    ///         number of complete binary outcome-token sets it holds.
    /// @dev    A complete set is one YES + one NO, redeemable for one USDC, so
    ///         the set count is denominated in the same unit as the USDC
    ///         balance. `splitPosition` mints both legs in equal amounts and
    ///         `mergePositions` burns both in equal amounts, so the YES and NO
    ///         balances stay equal — `min` is the exact set count.
    function _vaultTotalValue() internal view returns (uint256) {
        uint256 vaultUsdc = usdc.balanceOf(address(vault));
        uint256 yes = ctf.balanceOf(address(vault), yesPositionId);
        uint256 no = ctf.balanceOf(address(vault), noPositionId);
        uint256 completeSets = yes < no ? yes : no;
        return vaultUsdc + completeSets;
    }

    /// @notice The vault's total economic value never changes across any fuzzed
    ///         trading-key split/merge sequence. Split converts USDC into an
    ///         equal number of complete sets and merge does the exact inverse,
    ///         so `USDC + completeSets` is conserved EXACTLY — any drift would
    ///         mean a sequence created or destroyed value.
    function invariant_VaultValueIsConserved() public view {
        assertEq(_vaultTotalValue(), startingValue, "a trading-key split/merge sequence changed total vault value");
    }

    /// @notice No value ever leaves the vault for an EOA. The trading key and an
    ///         unrelated attacker address both hold zero USDC and zero outcome
    ///         tokens across every fuzzed sequence — value only ever moves
    ///         between the vault and the CTF mock, never to an external account.
    function invariant_NoValueLeavesTheVault() public view {
        assertEq(usdc.balanceOf(tradingKey), 0, "a split/merge sequence leaked USDC to the trading-key EOA");
        assertEq(usdc.balanceOf(attacker), 0, "a split/merge sequence leaked USDC to an attacker EOA");
        assertEq(
            ctf.balanceOf(tradingKey, yesPositionId),
            0,
            "a split/merge sequence leaked the YES token to the trading key"
        );
        assertEq(
            ctf.balanceOf(tradingKey, noPositionId), 0, "a split/merge sequence leaked the NO token to the trading key"
        );
        assertEq(
            ctf.balanceOf(attacker, yesPositionId), 0, "a split/merge sequence leaked the YES token to an attacker"
        );
        assertEq(ctf.balanceOf(attacker, noPositionId), 0, "a split/merge sequence leaked the NO token to an attacker");
    }
}
