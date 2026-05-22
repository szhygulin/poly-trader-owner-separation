// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockERC1155 } from "./mocks/MockERC1155.sol";

/// @title VaultCustodyTest
/// @notice Unit tests for `PolymarketVault` asset custody (CUST-01/02/03) and
///         owner-only withdrawal (WTHD-01/02). Proves offline that the vault
///         holds USDC and ERC-1155 outcome tokens, accepts inbound single- and
///         batch-transfers via the inherited receiver hooks, and that only the
///         owner can move assets out — non-owners and the trading key are
///         rejected with `OwnableUnauthorizedAccount` (the structural T1
///         guarantee).
contract VaultCustodyTest is Test {
    PolymarketVault internal vault;
    MockERC20 internal usdc;
    MockERC1155 internal ctf;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal depositor = makeAddr("depositor");
    address internal recipient = makeAddr("recipient");

    uint256 internal constant ERC20_AMOUNT = 1_000e6;
    uint256 internal constant CTF_ID = 42;
    uint256 internal constant CTF_ID_2 = 43;
    uint256 internal constant CTF_AMOUNT = 7e18;

    function setUp() public {
        usdc = new MockERC20();
        ctf = new MockERC1155();
        vault = new PolymarketVault(owner, tradingKey);
    }

    // --- CUST-01: the vault holds USDC and ERC-1155 balances ---

    /// @notice CUST-01 — minting USDC and an ERC-1155 outcome-token id directly
    ///         to the vault address leaves the balances keyed to the vault.
    function test_HoldsERC20AndERC1155() public {
        usdc.mint(address(vault), ERC20_AMOUNT);
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        assertEq(usdc.balanceOf(address(vault)), ERC20_AMOUNT, "vault does not hold the ERC-20 balance");
        assertEq(ctf.balanceOf(address(vault), CTF_ID), CTF_AMOUNT, "vault does not hold the ERC-1155 balance");
    }

    // --- CUST-02: inbound ERC-1155 transfers are accepted via the receiver hooks ---

    /// @notice CUST-02 — an inbound `safeTransferFrom` and `safeBatchTransferFrom`
    ///         into the vault both succeed, proving the inherited `ERC1155Holder`
    ///         hooks (`onERC1155Received` / `onERC1155BatchReceived`) accept
    ///         transfers without reverting.
    function test_AcceptsIncomingERC1155() public {
        // Single transfer: depositor sends one id into the vault.
        ctf.mint(depositor, CTF_ID, CTF_AMOUNT);
        vm.prank(depositor);
        ctf.safeTransferFrom(depositor, address(vault), CTF_ID, CTF_AMOUNT, "");
        assertEq(
            ctf.balanceOf(address(vault), CTF_ID),
            CTF_AMOUNT,
            "single safeTransferFrom did not increase the vault balance"
        );

        // Batch transfer: depositor sends a two-id array into the vault —
        // exercises onERC1155BatchReceived.
        uint256[] memory ids = new uint256[](2);
        ids[0] = CTF_ID;
        ids[1] = CTF_ID_2;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = CTF_AMOUNT;
        amounts[1] = CTF_AMOUNT;

        ctf.mint(depositor, CTF_ID, CTF_AMOUNT);
        ctf.mint(depositor, CTF_ID_2, CTF_AMOUNT);
        vm.prank(depositor);
        ctf.safeBatchTransferFrom(depositor, address(vault), ids, amounts, "");

        assertEq(
            ctf.balanceOf(address(vault), CTF_ID),
            CTF_AMOUNT * 2,
            "batch transfer did not increase the first-id vault balance"
        );
        assertEq(
            ctf.balanceOf(address(vault), CTF_ID_2),
            CTF_AMOUNT,
            "batch transfer did not increase the second-id vault balance"
        );
    }

    // --- CUST-03: a deposit is an ordinary transfer to the vault address ---

    /// @notice CUST-03 — a plain ERC-20 `transfer` to the vault address lands in
    ///         the vault balance. Confirms no bespoke deposit function is needed.
    function test_DepositLandsInBalance() public {
        usdc.mint(depositor, ERC20_AMOUNT);

        vm.prank(depositor);
        usdc.transfer(address(vault), ERC20_AMOUNT);

        assertEq(usdc.balanceOf(address(vault)), ERC20_AMOUNT, "plain transfer did not land in the vault balance");
        assertEq(usdc.balanceOf(depositor), 0, "depositor still holds the transferred ERC-20");
    }

    // --- WTHD-01: owner-only ERC-20 withdrawal ---

    /// @notice WTHD-01 — the owner can withdraw an ERC-20 to an external address
    ///         (event emitted, balances move); a non-owner and the trading key
    ///         are both rejected with `OwnableUnauthorizedAccount`. The
    ///         trading-key revert is the structural T1 guarantee: the trading
    ///         key is not the owner and has no withdrawal path.
    function test_WithdrawERC20() public {
        usdc.mint(address(vault), ERC20_AMOUNT);

        // Owner-success path — assert the event then the balance movement.
        vm.expectEmit(true, true, false, true, address(vault));
        emit PolymarketVault.ERC20Withdrawn(address(usdc), recipient, ERC20_AMOUNT);
        vm.prank(owner);
        vault.withdrawERC20(usdc, recipient, ERC20_AMOUNT);

        assertEq(usdc.balanceOf(recipient), ERC20_AMOUNT, "recipient did not receive the withdrawn ERC-20");
        assertEq(usdc.balanceOf(address(vault)), 0, "vault balance did not drop by the withdrawn amount");

        // Non-owner path — an arbitrary attacker is rejected.
        usdc.mint(address(vault), ERC20_AMOUNT);
        address attacker = makeAddr("attacker");
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.withdrawERC20(usdc, recipient, ERC20_AMOUNT);

        // Trading-key path — the trading key is not the owner; T1 guarantee.
        vm.prank(tradingKey);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vault.withdrawERC20(usdc, recipient, ERC20_AMOUNT);
    }

    // --- WTHD-02: owner-only ERC-1155 withdrawal ---

    /// @notice WTHD-02 — the owner can withdraw an ERC-1155 to an external
    ///         address (event emitted, balances move); a non-owner and the
    ///         trading key are both rejected with `OwnableUnauthorizedAccount`.
    function test_WithdrawERC1155() public {
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        // Owner-success path — assert the event then the balance movement.
        vm.expectEmit(true, true, false, true, address(vault));
        emit PolymarketVault.ERC1155Withdrawn(address(ctf), recipient, CTF_ID, CTF_AMOUNT);
        vm.prank(owner);
        vault.withdrawERC1155(ctf, CTF_ID, recipient, CTF_AMOUNT);

        assertEq(ctf.balanceOf(recipient, CTF_ID), CTF_AMOUNT, "recipient did not receive the withdrawn ERC-1155");
        assertEq(ctf.balanceOf(address(vault), CTF_ID), 0, "vault balance did not drop by the withdrawn amount");

        // Non-owner path — an arbitrary attacker is rejected.
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);
        address attacker = makeAddr("attacker");
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.withdrawERC1155(ctf, CTF_ID, recipient, CTF_AMOUNT);

        // Trading-key path — the trading key is not the owner; T1 guarantee.
        vm.prank(tradingKey);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vault.withdrawERC1155(ctf, CTF_ID, recipient, CTF_AMOUNT);
    }

    // --- WTHD-01/02: zero-recipient withdrawals are blocked at the vault ---

    /// @notice WTHD-01/02 — both withdrawal entrypoints reject `address(0)` as
    ///         the recipient with `ZeroRecipient`, rather than relying on the
    ///         token to reject a zero-address transfer. The recipient is the
    ///         highest-consequence withdrawal parameter; an owner typo must not
    ///         be able to burn funds with no recovery path. Assets stay put.
    function test_WithdrawToZeroRecipientReverts() public {
        usdc.mint(address(vault), ERC20_AMOUNT);
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        // ERC-20 withdrawal to address(0) is rejected by the vault guard.
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ZeroRecipient.selector);
        vault.withdrawERC20(usdc, address(0), ERC20_AMOUNT);

        // ERC-1155 withdrawal to address(0) is rejected by the vault guard.
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ZeroRecipient.selector);
        vault.withdrawERC1155(ctf, CTF_ID, address(0), CTF_AMOUNT);

        // Neither rejected call moved any asset out of the vault.
        assertEq(usdc.balanceOf(address(vault)), ERC20_AMOUNT, "a zero-recipient call moved ERC-20 out of the vault");
        assertEq(
            ctf.balanceOf(address(vault), CTF_ID), CTF_AMOUNT, "a zero-recipient call moved ERC-1155 out of the vault"
        );
    }
}
