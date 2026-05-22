// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { StdInvariant } from "forge-std/StdInvariant.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockERC20 } from "../unit/mocks/MockERC20.sol";
import { MockERC1155 } from "../unit/mocks/MockERC1155.sol";
import { VaultHandler } from "./handlers/VaultHandler.sol";

/// @title VaultCustodyInvariant
/// @notice Custody invariant suite for `PolymarketVault`. The fuzzer drives only
///         the bounded `VaultHandler` actor surface, whose every action is a
///         non-owner action; the single property asserted is that the live
///         vault balance never drops below the handler-tracked deposited total
///         — i.e. no fuzzed non-owner action sequence reduces the vault balance.
/// @dev    SCOPE — what this Phase 1 seed proves, and what it does NOT.
///
///         PROVES: across `runs = 256` × `depth = 64` randomized non-owner
///         action sequences, the vault balance floor (the full deposited total)
///         is never breached. Deposits arrive both by direct mint and — for
///         ERC-1155 — by real `safeTransferFrom` / `safeBatchTransferFrom`, so
///         the inbound receiver hooks are on the fuzzed path (see `VaultHandler`).
///
///         DOES NOT PROVE (deferred to later phases):
///         - The invariant profile sets `fail_on_revert = false` and each
///           handler action is additionally `try/catch`-wrapped, so a reverting
///           non-owner action cannot fail the run — only a balance drop can.
///         - `trySetTradingKey` / `tryPause` run only as non-owners and are
///           therefore guaranteed no-ops; they contribute no reachable state.
///         - The owner-withdrawal path is never driven, so the floor is the
///           static deposited total. Once later phases tighten the floor with
///           owner-authorized withdrawal accounting, drop the redundant
///           per-handler `try/catch` for a single `fail_on_revert` policy, or
///           add ghost-variable assertions that a caught revert left state
///           unchanged.
///
///         This suite is the Phase 7 invariant seed — later phases extend
///         `VaultHandler` with trading-key actions and tighten the floor.
contract VaultCustodyInvariant is StdInvariant, Test {
    PolymarketVault internal vault;
    MockERC20 internal usdc;
    MockERC1155 internal ctf;
    VaultHandler internal handler;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");

    uint256 internal constant CTF_ID = 1;

    function setUp() public {
        usdc = new MockERC20();
        ctf = new MockERC1155();
        vault = new PolymarketVault(owner, tradingKey);
        handler = new VaultHandler(vault, usdc, ctf, owner);

        // Register ONLY the handler — the fuzzer drives the vault exclusively
        // through the bounded non-owner handler surface, never directly.
        targetContract(address(handler));
    }

    /// @notice The vault's ERC-20 and ERC-1155 balances never drop below the
    ///         total the handler deposited. In this suite the owner never
    ///         withdraws, so the floor is the full deposited total — any drop
    ///         would mean a fuzzed non-owner action moved assets out, breaking
    ///         the structural custody guarantee.
    function invariant_NonOwnerCannotDrainVault() public view {
        assertEq(
            usdc.balanceOf(address(vault)),
            handler.ghost_totalDepositedERC20(),
            "a non-owner action sequence moved ERC-20 out of the vault"
        );
        assertEq(
            ctf.balanceOf(address(vault), CTF_ID),
            handler.ghost_totalDepositedERC1155(),
            "a non-owner action sequence moved ERC-1155 out of the vault"
        );
    }
}
