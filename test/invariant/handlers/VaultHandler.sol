// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { PolymarketVault } from "../../../src/PolymarketVault.sol";
import { MockERC20 } from "../../unit/mocks/MockERC20.sol";
import { MockERC1155 } from "../../unit/mocks/MockERC1155.sol";

/// @title VaultHandler
/// @notice Bounded actor surface for the `PolymarketVault` custody invariant
///         fuzzer. The handler is the ONLY contract registered via
///         `targetContract` — the fuzzer drives the vault exclusively through
///         these `try*` functions, never directly.
/// @dev    Every state-mutating handler function:
///         - bounds the caller to a NON-owner address (the invariant proves no
///           non-owner action sequence can move assets out — the owner is
///           always trusted with their own funds);
///         - wraps the vault call in `try/catch` so an expected revert does not
///           abort the fuzz run (`fail_on_revert = false` is set in
///           `foundry.toml`, but the explicit guard keeps the intent clear);
///         - pranks as the chosen caller via `vm.prank`.
///
///         The deposit helpers accumulate a ghost total so the invariant has a
///         known floor to compare the live vault balance against. ERC-20 and the
///         baseline ERC-1155 helper mint directly to the vault; two additional
///         ERC-1155 helpers fund a non-owner actor and perform a real
///         `safeTransferFrom` / `safeBatchTransferFrom` so the vault's
///         `onERC1155Received` / `onERC1155BatchReceived` hooks are on the
///         fuzzed path.
///
///         PHASE 7 SEED — keep this handler structure clean and documented.
///         Later phases extend it with trading-key actions; the non-owner
///         caller bounding and the ghost accounting carry forward unchanged.
contract VaultHandler is Test {
    PolymarketVault internal immutable vault;
    MockERC20 internal immutable usdc;
    MockERC1155 internal immutable ctf;

    /// @notice The vault owner. Fuzzed callers are forced to differ from this
    ///         address so the handler only ever exercises non-owner actions.
    address internal immutable owner;

    /// @notice The single ERC-1155 id the handler deposits and tracks.
    uint256 internal constant CTF_ID = 1;

    /// @notice Running total of ERC-20 deposited into the vault by the handler.
    ///         The invariant asserts the live vault balance never drops below
    ///         this — no non-owner sequence may reduce it.
    uint256 public ghost_totalDepositedERC20;

    /// @notice Running total of ERC-1155 (id `CTF_ID`) deposited by the handler.
    uint256 public ghost_totalDepositedERC1155;

    constructor(PolymarketVault vault_, MockERC20 usdc_, MockERC1155 ctf_, address owner_) {
        vault = vault_;
        usdc = usdc_;
        ctf = ctf_;
        owner = owner_;
    }

    /// @dev Maps a fuzzed seed to a deterministic non-owner, non-zero caller.
    ///      Forcing the caller off the owner address is what makes every
    ///      handler action a non-owner action.
    function _nonOwnerCaller(address seed) internal view returns (address caller) {
        caller = address(uint160(uint256(keccak256(abi.encode(seed))) | 1));
        if (caller == owner) {
            caller = address(uint160(uint256(uint160(caller)) ^ 1));
        }
    }

    // --- deposit helpers — give the invariant something to protect ---

    /// @notice Mints `amount` of ERC-20 straight into the vault and tracks it.
    function tryDepositERC20(uint256 amount) external {
        amount = bound(amount, 0, 1e30);
        usdc.mint(address(vault), amount);
        ghost_totalDepositedERC20 += amount;
    }

    /// @notice Mints `amount` of ERC-1155 id `CTF_ID` into the vault and tracks it.
    /// @dev    Direct-mint deposit — fast, but it does NOT invoke the vault's
    ///         `onERC1155Received` / `onERC1155BatchReceived` hooks. The two
    ///         `*ViaTransfer` helpers below cover the receiver-hook path.
    function tryDepositERC1155(uint256 amount) external {
        amount = bound(amount, 0, 1e30);
        ctf.mint(address(vault), CTF_ID, amount);
        ghost_totalDepositedERC1155 += amount;
    }

    /// @notice Funds a non-owner actor with id `CTF_ID` then performs a real
    ///         `safeTransferFrom` into the vault, so the vault's inherited
    ///         `onERC1155Received` hook is on the fuzzed path. A regression that
    ///         makes the hook reject an inbound single transfer would surface
    ///         here as a missing deposit (the ghost total advances only after a
    ///         successful transfer).
    function tryDepositERC1155ViaTransfer(address actorSeed, uint256 amount) external {
        amount = bound(amount, 0, 1e30);
        address actor = _nonOwnerCaller(actorSeed);
        ctf.mint(actor, CTF_ID, amount);
        vm.prank(actor);
        ctf.safeTransferFrom(actor, address(vault), CTF_ID, amount, "");
        ghost_totalDepositedERC1155 += amount;
    }

    /// @notice Funds a non-owner actor with id `CTF_ID` then performs a real
    ///         `safeBatchTransferFrom` into the vault, exercising the vault's
    ///         inherited `onERC1155BatchReceived` hook on the fuzzed path. The
    ///         batch carries id `CTF_ID` so the deposited amount lands in the
    ///         tracked ghost total — a regression that mis-accounts or rejects a
    ///         batch deposit would break the invariant floor.
    function tryDepositERC1155ViaBatchTransfer(address actorSeed, uint256 amount) external {
        amount = bound(amount, 0, 1e30);
        address actor = _nonOwnerCaller(actorSeed);
        ctf.mint(actor, CTF_ID, amount);
        uint256[] memory ids = new uint256[](1);
        ids[0] = CTF_ID;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        vm.prank(actor);
        ctf.safeBatchTransferFrom(actor, address(vault), ids, amounts, "");
        ghost_totalDepositedERC1155 += amount;
    }

    // --- non-owner action attempts — every one must fail to move assets ---

    /// @notice A non-owner attempt to withdraw ERC-20 out of the vault.
    function tryWithdrawERC20(address caller, address to, uint256 amount) external {
        address actor = _nonOwnerCaller(caller);
        vm.prank(actor);
        try vault.withdrawERC20(usdc, to, amount) {
            // A non-owner withdrawal must never succeed; if it does the
            // invariant assertion in the test will catch the balance drop.
        } catch {
            // Expected — non-owner is rejected with OwnableUnauthorizedAccount.
        }
    }

    /// @notice A non-owner attempt to withdraw ERC-1155 out of the vault.
    function tryWithdrawERC1155(address caller, address to, uint256 amount) external {
        address actor = _nonOwnerCaller(caller);
        vm.prank(actor);
        try vault.withdrawERC1155(ctf, CTF_ID, to, amount) {
            // A non-owner withdrawal must never succeed.
        } catch {
            // Expected — non-owner is rejected.
        }
    }

    /// @notice A non-owner attempt to rotate the trading key.
    function trySetTradingKey(address caller, address newKey) external {
        address actor = _nonOwnerCaller(caller);
        vm.prank(actor);
        try vault.setTradingKey(newKey) {
            // A non-owner cannot change admin state.
        } catch {
            // Expected — non-owner is rejected.
        }
    }

    /// @notice A non-owner attempt to emergency-pause the vault.
    function tryPause(address caller) external {
        address actor = _nonOwnerCaller(caller);
        vm.prank(actor);
        try vault.pause() {
            // A non-owner cannot change admin state.
        } catch {
            // Expected — non-owner is rejected.
        }
    }
}
