// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { StdInvariant } from "forge-std/StdInvariant.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockERC20 } from "../unit/mocks/MockERC20.sol";
import { MockERC1155 } from "../unit/mocks/MockERC1155.sol";
import { VaultHandler } from "./handlers/VaultHandler.sol";

/// @title VaultCustodyInvariant
/// @notice Custody invariant suite for `PolymarketVault` — the structural
///         guarantee that NO non-owner state-transition sequence can move
///         assets out of the vault. The fuzzer drives only the bounded
///         `VaultHandler` actor surface, whose every action is a non-owner
///         action; the invariant asserts the live vault balance never drops
///         below the handler-tracked deposited total.
/// @dev    The invariant profile in `foundry.toml` sets `runs = 256`,
///         `depth = 64`, `fail_on_revert = false`. This suite is the Phase 7
///         invariant seed — later phases extend `VaultHandler` with
///         trading-key actions and tighten the floor with owner-authorized
///         withdrawal accounting.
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
