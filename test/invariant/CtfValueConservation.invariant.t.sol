// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { StdInvariant } from "forge-std/StdInvariant.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockConditionalTokens } from "../unit/mocks/MockConditionalTokens.sol";
import { MockCtfCollateralAdapter } from "../unit/mocks/MockCtfCollateralAdapter.sol";
import { MockERC20 } from "../unit/mocks/MockERC20.sol";
import { CtfHandler } from "./handlers/CtfHandler.sol";

/// @title CtfValueConservationInvariant
/// @notice Value-conservation invariant suite for the Phase 3 CTF entrypoints.
///         The fuzzer drives only the bounded `CtfHandler` actor surface — a
///         trading key issuing `splitPosition` / `mergePositions` against one
///         whitelisted binary market. The suite proves two properties across
///         every fuzzed sequence:
///         - the vault's total economic value (PMCT + complete outcome-token
///           sets) never changes — split/merge only TRANSFORM value, they
///           never reduce or create it;
///         - no value ever reaches an EOA — the trading key and an unrelated
///           attacker address both hold zero PMCT and zero outcome tokens.
///
///         V2 RETROFIT (WAVE B): the asset the vault custodies on the CTF
///         actions path is PMCT (V2 trading collateral), not raw USDC. The
///         CTF entrypoints route through `CtfCollateralAdapter`, so the
///         outcome tokens live on the adapter's ERC-1155 surface (the mock
///         collapses the adapter+CTF indirection — see
///         `MockCtfCollateralAdapter`). The economic-value measure shifts
///         from `USDC + completeSets` to `PMCT + completeSets`; the
///         conservation property is unchanged structurally because the
///         adapter mock pulls PMCT 1:1 against a minted complete set and
///         the inverse on merge.
///
/// @dev    This suite COMPLEMENTS `test_NoTradingKeyEntrypoint` in
///         `VaultAccessControl.t.sol`. The unit test proves a single
///         split+merge round trip is value-preserving and recipient-free;
///         this invariant proves no *sequence* of trading-key split/merge
///         calls — across `runs = 256` × `depth = 64` randomized sequences
///         — can change the vault's total value or leak value to an EOA.
///         Together: the trading key cannot extract value through the
///         CTF path by any means, single-call or sequential.
///
///         The invariant profile sets `fail_on_revert = false`; the handler
///         bounds every split/merge amount to the reachable state space, so
///         a revert inside a handler action would signal a genuine vault
///         bug rather than an out-of-range fuzz input.
contract CtfValueConservationInvariant is StdInvariant, Test {
    PolymarketVault internal vault;
    MockConditionalTokens internal ctf;
    MockCtfCollateralAdapter internal adapter;
    MockERC20 internal usdc;
    MockERC20 internal pmct;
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

    /// @notice The vault's starting PMCT balance — the full economic value
    ///         the invariant protects.
    uint256 internal constant VAULT_PMCT = 1_000_000e6;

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
        pmct = new MockERC20();
        ctf = new MockConditionalTokens();
        vault = new PolymarketVault(owner, tradingKey);
        adapter = new MockCtfCollateralAdapter(IERC20(address(pmct)));

        // Owner-whitelist one binary market and configure the integration
        // addresses. Legacy storage first (collateral + Gnosis CTF), then V2
        // (PMCT + adapter). `setCtfAdapter` requires PMCT to be set first.
        vm.prank(owner);
        vault.addMarket(CONDITION, YES_ID, NO_ID);
        vm.prank(owner);
        vault.setCollateral(address(usdc));
        vm.prank(owner);
        vault.setConditionalTokens(address(ctf));
        vm.prank(owner);
        vault.setPmct(address(pmct));
        vm.prank(owner);
        vault.setCtfAdapter(address(adapter));

        // Fund the vault with PMCT so the handler's splits have collateral
        // to convert via the adapter path.
        pmct.mint(address(vault), VAULT_PMCT);

        // The mock derives position ids as keccak256(abi.encode(conditionId,
        // indexSet)); indexSet 1 = YES, 2 = NO. MockCtfCollateralAdapter
        // uses the same derivation.
        yesPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(1))));
        noPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(2))));

        // Record the starting total economic value: PMCT plus complete sets.
        // No splits have run yet, so the vault holds no outcome tokens and
        // the starting value is simply the funded PMCT balance.
        startingValue = _vaultTotalValue();

        handler = new CtfHandler(vault, pmct, adapter, tradingKey, CONDITION);

        // Register ONLY the handler — the fuzzer drives the vault exclusively
        // through the bounded trading-key handler surface, never directly.
        targetContract(address(handler));
    }

    /// @notice The vault's total economic value: its PMCT balance plus the
    ///         number of complete binary outcome-token sets it holds.
    /// @dev    A complete set is one YES + one NO, redeemable for one PMCT
    ///         via the adapter's merge, so the set count is denominated in
    ///         the same unit as the PMCT balance. `splitPosition` mints both
    ///         legs in equal amounts and `mergePositions` burns both in equal
    ///         amounts, so the YES and NO balances stay equal — `min` is the
    ///         exact set count.
    function _vaultTotalValue() internal view returns (uint256) {
        uint256 vaultPmct = pmct.balanceOf(address(vault));
        uint256 yes = adapter.balanceOf(address(vault), yesPositionId);
        uint256 no = adapter.balanceOf(address(vault), noPositionId);
        uint256 completeSets = yes < no ? yes : no;
        return vaultPmct + completeSets;
    }

    /// @notice The vault's total economic value never changes across any
    ///         fuzzed trading-key split/merge sequence. Split converts PMCT
    ///         into an equal number of complete sets and merge does the
    ///         exact inverse, so `PMCT + completeSets` is conserved EXACTLY
    ///         — any drift would mean a sequence created or destroyed value.
    function invariant_VaultValueIsConserved() public view {
        assertEq(_vaultTotalValue(), startingValue, "a trading-key split/merge sequence changed total vault value");
    }

    /// @notice No value ever leaves the vault for an EOA. The trading key
    ///         and an unrelated attacker address both hold zero PMCT and
    ///         zero outcome tokens across every fuzzed sequence — value
    ///         only ever moves between the vault and the adapter mock,
    ///         never to an external account.
    function invariant_NoValueLeavesTheVault() public view {
        assertEq(pmct.balanceOf(tradingKey), 0, "a split/merge sequence leaked PMCT to the trading-key EOA");
        assertEq(pmct.balanceOf(attacker), 0, "a split/merge sequence leaked PMCT to an attacker EOA");
        assertEq(
            adapter.balanceOf(tradingKey, yesPositionId),
            0,
            "a split/merge sequence leaked the YES token to the trading key"
        );
        assertEq(
            adapter.balanceOf(tradingKey, noPositionId),
            0,
            "a split/merge sequence leaked the NO token to the trading key"
        );
        assertEq(
            adapter.balanceOf(attacker, yesPositionId),
            0,
            "a split/merge sequence leaked the YES token to an attacker"
        );
        assertEq(
            adapter.balanceOf(attacker, noPositionId), 0, "a split/merge sequence leaked the NO token to an attacker"
        );
    }
}
