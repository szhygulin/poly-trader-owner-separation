// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockERC1155 } from "./mocks/MockERC1155.sol";

/// @title VaultSkeletonSmokeTest
/// @notice End-to-end smoke test proving the walking skeleton: one full
///         deposit-then-owner-withdraw cycle for both an ERC-20 and an
///         ERC-1155. Deeper behavioral coverage (revert paths, role
///         transitions, invariants) lives in plans 02 and 03.
contract VaultSkeletonSmokeTest is Test {
    PolymarketVault internal vault;
    MockERC20 internal mUSDC;
    MockERC1155 internal ctf;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal recipient = makeAddr("recipient");
    address internal holder = makeAddr("holder");

    uint256 internal constant ERC20_AMOUNT = 1_000e6;
    uint256 internal constant CTF_ID = 42;
    uint256 internal constant CTF_AMOUNT = 7e18;

    function setUp() public {
        mUSDC = new MockERC20();
        ctf = new MockERC1155();
        vault = new PolymarketVault(owner, tradingKey);
    }

    /// @notice The walking-skeleton acceptance gate: deposit an ERC-20 and an
    ///         ERC-1155 into the vault, then withdraw both to an external
    ///         recipient as the owner. The vault ends with zero balances and
    ///         the recipient holds both assets.
    function test_SkeletonDepositWithdrawCycle() public {
        // (1) ERC-20 deposit = a plain transfer to the vault address (CUST-03).
        mUSDC.mint(address(vault), ERC20_AMOUNT);
        assertEq(mUSDC.balanceOf(address(vault)), ERC20_AMOUNT, "ERC-20 deposit did not land");

        // (2) ERC-1155 deposit = safeTransferFrom into the vault. The transfer
        //     succeeding proves the inherited receiver hook accepts it (CUST-02).
        ctf.mint(holder, CTF_ID, CTF_AMOUNT);
        vm.prank(holder);
        ctf.safeTransferFrom(holder, address(vault), CTF_ID, CTF_AMOUNT, "");
        assertEq(ctf.balanceOf(address(vault), CTF_ID), CTF_AMOUNT, "ERC-1155 deposit was not accepted");

        // (3) Owner withdraws both assets to an external recipient.
        vm.startPrank(owner);
        vault.withdrawERC20(mUSDC, recipient, ERC20_AMOUNT);
        vault.withdrawERC1155(ctf, CTF_ID, recipient, CTF_AMOUNT);
        vm.stopPrank();

        // The vault is drained and the recipient holds the assets.
        assertEq(mUSDC.balanceOf(address(vault)), 0, "vault still holds ERC-20");
        assertEq(ctf.balanceOf(address(vault), CTF_ID), 0, "vault still holds ERC-1155");
        assertEq(mUSDC.balanceOf(recipient), ERC20_AMOUNT, "recipient missing ERC-20");
        assertEq(ctf.balanceOf(recipient, CTF_ID), CTF_AMOUNT, "recipient missing ERC-1155");
    }
}
