// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockERC1155 } from "./mocks/MockERC1155.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockCtfCollateralAdapter } from "./mocks/MockCtfCollateralAdapter.sol";
import { MockExchange } from "./mocks/MockExchange.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title VaultAccessControlTest
/// @notice Unit tests for the `PolymarketVault` two-role access-control model
///         (ACCS-01..06, WTHD-03). Proves offline:
///         - the owner (withdrawal key) and the trading key are distinct roles;
///         - the owner can rotate, revoke, and emergency-pause the trading key;
///         - emergency pause gates trading actions ONLY — owner withdrawal still
///           succeeds while paused (ROADMAP Phase 1 success criterion 4);
///         - two-step ownership transfer — control moves only after the pending
///           owner calls `acceptOwnership()`;
///         - the vault exposes no generic/arbitrary external call (ACCS-06) and
///           the trading key has zero callable path to move assets or change
///           admin state (WTHD-03).
///
/// @dev    WTHD-03 ENUMERATION GUARD — EXTENSIBLE CHECKLIST FOR LATER PHASES.
///         `test_NoGenericCallSurface` carries an inline enumeration of EVERY
///         external/public state-mutating selector the vault exposes and the
///         gate on each. Phase 1 ships ZERO `onlyTradingKey` entrypoints. Every
///         later phase that adds a trading entrypoint MUST extend that comment
///         block AND extend `test_NoTradingKeyEntrypoint` to assert the new
///         entrypoint cannot reach an external recipient. This checklist is the
///         load-bearing WTHD-03 guard — do not let it go stale.
contract VaultAccessControlTest is Test {
    PolymarketVault internal vault;
    MockERC20 internal usdc;
    MockERC20 internal pmct;
    MockERC1155 internal ctf;
    MockConditionalTokens internal conditionalTokens;
    MockCtfCollateralAdapter internal ctfAdapter;
    MockExchange internal mockExchange;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal newOwner = makeAddr("newOwner");
    address internal newKey = makeAddr("newKey");
    address internal attacker = makeAddr("attacker");
    address internal recipient = makeAddr("recipient");

    uint256 internal constant ERC20_AMOUNT = 1_000e6;
    uint256 internal constant CTF_ID = 42;
    uint256 internal constant CTF_AMOUNT = 7e18;

    // A whitelisted binary market for the trading-key CTF round-trip in
    // `test_NoTradingKeyEntrypoint` — all ids non-zero and pairwise distinct.
    bytes32 internal constant CONDITION = bytes32(uint256(0xC0FFEE));
    uint256 internal constant YES_ID = 9001;
    uint256 internal constant NO_ID = 9002;

    function setUp() public {
        usdc = new MockERC20();
        pmct = new MockERC20();
        ctf = new MockERC1155();
        conditionalTokens = new MockConditionalTokens();
        mockExchange = new MockExchange();
        vault = new PolymarketVault(owner, tradingKey);
        ctfAdapter = new MockCtfCollateralAdapter(IERC20(address(pmct)));

        // Configure the CTF integration so `test_NoTradingKeyEntrypoint` can
        // exercise a real `splitPosition` / `mergePositions` round trip: the
        // owner whitelists one binary market and sets the integration addresses
        // (collateral first, then the CTF — `setConditionalTokens` grants the
        // scoped allowance once both are set).
        vm.prank(owner);
        vault.addMarket(CONDITION, YES_ID, NO_ID);
        vm.prank(owner);
        vault.setCollateral(address(usdc));
        vm.prank(owner);
        vault.setConditionalTokens(address(conditionalTokens));

        // Phase 4: configure the Exchange integration so the V2-retargeted
        // mutators (`setExchange`, `pauseUserOnExchange`,
        // `unpauseUserOnExchange`) have a target Exchange to route into.
        // Without this wiring the trading-key pause-on-exchange exercises
        // in `test_NoTradingKeyEntrypoint` / `test_NoTradingKeyAssetExfil_Phase4`
        // would revert `ExchangeNotSet` instead of testing the WTHD-03
        // property. V2 retrofit (Wave A): PMCT must be configured before
        // setExchange. V2 retrofit (Wave C): setMaxFeeRateBps is gone.
        vm.prank(owner);
        vault.setPmct(address(pmct));
        vm.prank(owner);
        vault.setExchange(address(mockExchange));

        // V2 retrofit (Wave B): the Phase 3 CTF entrypoints now route through
        // the `CtfCollateralAdapter`. Wire the adapter so the trading-key
        // split/merge round trip inside `test_NoTradingKeyEntrypoint` actually
        // executes (rather than reverting `AdapterNotSet`).
        vm.prank(owner);
        vault.setCtfAdapter(address(ctfAdapter));
    }

    // --- ACCS-01: the owner and trading-key roles are distinct ---

    /// @notice ACCS-01 — the withdrawal key (owner) and the trading key are
    ///         separate addresses set independently at construction.
    function test_RolesSeparate() public view {
        assertEq(vault.owner(), owner, "owner role not set to the owner address");
        assertEq(vault.tradingKey(), tradingKey, "trading-key role not set to the trading-key address");
        assertTrue(owner != tradingKey, "owner and trading-key roles collapsed to one address");
    }

    // --- ACCS-02: the owner can rotate the trading key; non-owners cannot ---

    /// @notice ACCS-02 — `setTradingKey` rotates the role, emits
    ///         `TradingKeyRotated(previous, new)`, and is owner-gated.
    function test_RotateTradingKey() public {
        // Owner-success path — assert the rotation event then the storage write.
        vm.expectEmit(true, true, false, true, address(vault));
        emit PolymarketVault.TradingKeyRotated(tradingKey, newKey);
        vm.prank(owner);
        vault.setTradingKey(newKey);
        assertEq(vault.tradingKey(), newKey, "trading key was not rotated to the new address");

        // Non-owner path — an attacker cannot rotate the trading key.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setTradingKey(attacker);
    }

    // --- ACCS-03: the owner can revoke the trading key; non-owners cannot ---

    /// @notice ACCS-03 — `revokeTradingKey()` and `setTradingKey(address(0))`
    ///         both zero the trading-key role; the revoke path is owner-gated.
    function test_RevokeTradingKey() public {
        // Explicit revoke alias zeroes the role.
        vm.prank(owner);
        vault.revokeTradingKey();
        assertEq(vault.tradingKey(), address(0), "revokeTradingKey did not zero the trading key");

        // Rotating to address(0) achieves the same revocation.
        vm.prank(owner);
        vault.setTradingKey(newKey);
        assertEq(vault.tradingKey(), newKey, "trading key was not re-set before the second revoke");
        vm.prank(owner);
        vault.setTradingKey(address(0));
        assertEq(vault.tradingKey(), address(0), "setTradingKey(address(0)) did not revoke the trading key");

        // Non-owner path — an attacker cannot revoke the trading key.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.revokeTradingKey();
    }

    // --- ACCS-04: emergency pause gates trading actions ONLY ---

    /// @notice ACCS-04 — `pause()`/`unpause()` toggle the `paused` flag and emit
    ///         `Paused`/`Unpaused`. The load-bearing assertion: while
    ///         `paused() == true` the owner can STILL withdraw both an ERC-20
    ///         and an ERC-1155 — emergency pause must never lock the owner out
    ///         of fund recovery (Pitfall 1 / ROADMAP Phase 1 success criterion
    ///         4). Both `pause` and `unpause` are owner-gated.
    function test_PauseGatesTradingOnly() public {
        // Pause — assert the event then the flag.
        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.Paused(owner);
        vm.prank(owner);
        vault.pause();
        assertTrue(vault.paused(), "pause() did not set the paused flag");

        // Fund the vault while paused.
        usdc.mint(address(vault), ERC20_AMOUNT);
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        // Owner ERC-20 withdrawal MUST succeed while paused.
        vm.prank(owner);
        vault.withdrawERC20(usdc, recipient, ERC20_AMOUNT);
        assertEq(usdc.balanceOf(recipient), ERC20_AMOUNT, "owner ERC-20 withdrawal was blocked while paused");
        assertEq(usdc.balanceOf(address(vault)), 0, "vault ERC-20 balance did not drop while paused");

        // Owner ERC-1155 withdrawal MUST succeed while paused.
        vm.prank(owner);
        vault.withdrawERC1155(ctf, CTF_ID, recipient, CTF_AMOUNT);
        assertEq(ctf.balanceOf(recipient, CTF_ID), CTF_AMOUNT, "owner ERC-1155 withdrawal was blocked while paused");
        assertEq(ctf.balanceOf(address(vault), CTF_ID), 0, "vault ERC-1155 balance did not drop while paused");

        // Unpause — assert the event then the flag.
        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.Unpaused(owner);
        vm.prank(owner);
        vault.unpause();
        assertFalse(vault.paused(), "unpause() did not clear the paused flag");

        // Non-owner pause/unpause paths — an attacker cannot toggle the flag.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.pause();

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.unpause();
    }

    // --- ACCS-05: two-step ownership transfer ---

    /// @notice ACCS-05 — `transferOwnership` only sets the pending owner;
    ///         control moves to `newOwner` ONLY after `newOwner` itself calls
    ///         `acceptOwnership()`. A non-pending-owner accept reverts —
    ///         an attacker cannot seize ownership of a pending transfer.
    function test_TwoStepOwnership() public {
        // Step 1 — owner proposes the transfer. Ownership does NOT move yet.
        vm.prank(owner);
        vault.transferOwnership(newOwner);
        assertEq(vault.owner(), owner, "ownership moved before the pending owner accepted");
        assertEq(vault.pendingOwner(), newOwner, "pending owner was not set by transferOwnership");

        // An attacker cannot accept a transfer it is not the pending owner of.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.acceptOwnership();

        // Step 2 — the pending owner accepts; ownership moves and the pending
        // slot is cleared.
        vm.prank(newOwner);
        vault.acceptOwnership();
        assertEq(vault.owner(), newOwner, "ownership did not move to the pending owner on accept");
        assertEq(vault.pendingOwner(), address(0), "pending owner was not cleared after accept");
    }

    // --- ACCS-06 / WTHD-03: no generic call surface, no trading-key path ---

    /// @notice ACCS-06 / WTHD-03 — the vault exposes NO generic/arbitrary
    ///         external call. Foundry has no ABI-introspection cheatcode, so
    ///         this test pairs a runtime assertion (no call-forwarding
    ///         fallback) with the inline enumeration checklist below.
    ///
    /// @dev    EXTERNAL-MUTATOR ENUMERATION — THE EXTENSIBLE WTHD-03 GUARD.
    ///         Every external/public state-mutating selector the vault exposes,
    ///         and the gate on each. EVERY later phase that adds an entrypoint
    ///         MUST update this list and `test_NoTradingKeyEntrypoint`.
    ///
    ///         | Selector                          | Gate              | Generic? |
    ///         |-----------------------------------|-------------------|----------|
    ///         | setTradingKey(address)            | onlyOwner         | no       |
    ///         | revokeTradingKey()                | onlyOwner         | no       |
    ///         | pause()                           | onlyOwner         | no       |
    ///         | unpause()                         | onlyOwner         | no       |
    ///         | withdrawERC20(...)                | onlyOwner         | no       |
    ///         | withdrawERC1155(...)              | onlyOwner         | no       |
    ///         | transferOwnership(address)        | onlyOwner         | no       |
    ///         | acceptOwnership()                 | pendingOwner-gated| no       |
    ///         | addMarket(bytes32,uint256,uint256)| onlyOwner         | no       |
    ///         | removeMarket(bytes32)             | onlyOwner         | no       |
    ///         | setConditionalTokens(address)     | onlyOwner         | no       |
    ///         | setCollateral(address)            | onlyOwner         | no       |
    ///         | splitPosition(bytes32,uint256)    | onlyTradingKey    | no       |
    ///         | mergePositions(bytes32,uint256)   | onlyTradingKey    | no       |
    ///         | redeemPositions(bytes32)          | tradingKey-or-owner| no      |
    ///         | setExchange(address)              | onlyOwner         | no       |
    ///         | pauseUserOnExchange()             | tradingKey-or-owner| no      |
    ///         | unpauseUserOnExchange()           | onlyOwner         | no       |
    ///         | setPmct(address)                  | onlyOwner         | no       |
    ///         | setCollateralOnramp(address)      | onlyOwner         | no       |
    ///         | setCollateralOfframp(address)     | onlyOwner         | no       |
    ///         | wrapCollateral(uint256)           | onlyOwner         | no       |
    ///         | unwrapCollateral(uint256)         | onlyOwner         | no       |
    ///         | setCtfAdapter(address)            | onlyOwner         | no       |
    ///         | setEpochCap(uint128)              | onlyOwner         | no       |
    ///         | setEpochLength(uint64)            | onlyOwner         | no       |
    ///         | setLossThreshold(uint128)         | onlyOwner         | no       |
    ///         | setPriceBand(uint256,uint64,uint64) | onlyOwner       | no       |
    ///         | setMarketBand(bytes32,uint64,uint64,uint64,uint64) | onlyOwner | no |
    ///         | recordFillSettlement(uint256,uint256,bytes32) | onlyOwner | no |
    ///         | recordFillSettlements(uint256[],uint256[],bytes32[]) | onlyOwner | no |
    ///         | resetLossBreaker()                | onlyOwner         | no       |
    ///         | isValidSignature(bytes32,bytes)   | external view     | no       |
    ///         | onERC1155Received(...)            | receiver-hook     | no       |
    ///         | onERC1155BatchReceived(...)       | receiver-hook     | no       |
    ///
    ///         Phase 2 added the whitelist-admin pair `addMarket` / `removeMarket`;
    ///         both are owner-gated (config admin, never trading-key-callable) —
    ///         the trading key has no path to influence the market whitelist (T2).
    ///
    ///         Phase 3 added the three CTF entrypoints — `splitPosition`,
    ///         `mergePositions`, `redeemPositions` (the first `onlyTradingKey`
    ///         consumers) — and the two owner-only integration-address setters
    ///         `setConditionalTokens` / `setCollateral`. None is generic and
    ///         none takes a recipient parameter: the CTF always mints / returns
    ///         to `msg.sender` (the vault), so even the trading-key-callable
    ///         entrypoints have no external-recipient path — value only ever
    ///         transforms between USDC and outcome tokens INSIDE the vault.
    ///
    ///         Phase 4 added the Polymarket CLOB-side surface: one owner-only
    ///         config setter (`setExchange`), one tradingKey-or-owner
    ///         defensive entrypoint (`pauseUserOnExchange`), one OWNER-ONLY
    ///         resume entrypoint (`unpauseUserOnExchange`), and one EIP-1271
    ///         view (`isValidSignature` — compiler-enforced `view`, no
    ///         state-mutating path). None is generic and none takes a
    ///         recipient parameter. `setExchange` is owner-only config
    ///         admin: the trading key has ZERO callable path to it, so it
    ///         cannot point the vault at a hostile Exchange (T-04-09 /
    ///         T-04-07: a swapped-out Exchange's allowances are revoked
    ///         first via the `setExchange` revoke-then-grant precedent —
    ///         closing the allowance-hijack vector even if the owner is
    ///         later compromised).
    ///
    ///         V2 retrofit (Wave C) replaced V1's `cancelOrders` /
    ///         `incrementNonce` cancellation surface with V2's per-user
    ///         pause primitive. The asymmetric gating is intentional:
    ///         `pauseUserOnExchange` is tradingKey-or-owner (a compromised
    ///         trading key can self-pause to halt damage) while
    ///         `unpauseUserOnExchange` is owner-only (only the withdrawal
    ///         key may resume trading). Both are metadata-only on the V2
    ///         Exchange side (`UserPausable.sol:27-38`) — no token
    ///         transfers, no recipient parameter — so even the
    ///         tradingKey-callable pause has no exfiltration vector. This
    ///         is strictly STRONGER than V1's symmetric cancel-and-uncancel
    ///         pattern. `setMaxFeeRateBps` was DELETED in the V2 retarget
    ///         because the V2 Order struct has no `feeRateBps` field; the
    ///         on-order fee-cap check is gone with the field (defence
    ///         shifts to off-chain monitoring per 04-V2-DELTA.md §9.4).
    ///         `isValidSignature` is `external view`: the EVM staticcall
    ///         context forbids state writes (Pitfall 3 of 04-RESEARCH),
    ///         so it cannot move assets by construction.
    ///
    ///         V2 retrofit (Wave A) added FIVE owner-only collateral-model
    ///         mutators: `setPmct`, `setCollateralOnramp`,
    ///         `setCollateralOfframp`, `wrapCollateral`, `unwrapCollateral`.
    ///         All are owner-gated; the trading key has ZERO callable path
    ///         to any of them. wrap/unwrap are owner-only because
    ///         converting between asset forms (USDC.e <-> PMCT) is a custody
    ///         decision, not a trading decision — the structural withdrawal-
    ///         key-only-can-move-value guarantee is preserved. None takes an
    ///         external recipient: wrap/unwrap call the configured onramp /
    ///         offramp with `address(this)` as the recipient, so the wrapped /
    ///         unwrapped asset lands back in the vault. The three setters are
    ///         config admin (storage / allowance updates) and have no
    ///         asset-movement path at all.
    ///
    ///         V2 retrofit (Wave B) added ONE owner-only adapter mutator:
    ///         `setCtfAdapter`. The trading key has ZERO callable path here
    ///         — redirecting the CTF actions path to a hostile adapter
    ///         would be a chosen-adapter allowance-hijack and is closed
    ///         structurally by `OwnableUnauthorizedAccount`. The setter
    ///         takes no recipient parameter and has no asset-movement
    ///         path; the allowances it grants (PMCT max-allowance + CTF
    ///         setApprovalForAll) follow the revoke-then-grant precedent
    ///         from `setExchange`, so a hostile-adapter substitution from a
    ///         later compromised owner can only operate on a fresh
    ///         allowance — the old adapter's authority is revoked first.
    ///
    ///         The three Phase 3 CTF entrypoints (`splitPosition`,
    ///         `mergePositions`, `redeemPositions`) are RETARGETED to route
    ///         through the adapter under Wave B but retain their existing
    ///         gating — none gains a recipient parameter; the adapter ships
    ///         outcome tokens / PMCT back to `msg.sender` (the vault). The
    ///         trading-key-callable surface is unchanged at the role level
    ///         and the WTHD-03 round-trip below proves no value leaves the
    ///         vault on the new path.
    ///
    ///         Phase 5.1 (Loss Guardrails) added EIGHT owner-only setters:
    ///         `setEpochCap`, `setEpochLength`, `setLossThreshold`, `setPriceBand`,
    ///         `setMarketBand`, `recordFillSettlement`, `recordFillSettlements`,
    ///         `resetLossBreaker`. The trading key has ZERO callable path to any of
    ///         them. NONE takes a recipient parameter; the only state any of them
    ///         mutates is internal guardrail bookkeeping (`_epochState`, `_lossState`,
    ///         `_priceBands`, `recordedFills`, `lossBreakerTripped`). The setters
    ///         have NO asset-movement path — invariant 4 of `LossGuardrailInvariant`
    ///         confirms the vault's PMCT and USDC balances never change across any
    ///         setter call.
    ///
    ///         Phase 5.1 added ZERO new `onlyTradingKey` functions — load-bearing
    ///         preservation of WTHD-03. `test_NoNewTradingKeyEntrypoint_Phase5_1`
    ///         below asserts this directly.
    ///
    ///         NONE is generic (no `execute(address,bytes)`, no multicall, no
    ///         delegatecall, no `approve`, no `setApprovalForAll`). The three
    ///         CTF entrypoints are the only trading-key-callable functions and
    ///         each is whitelist-gated and recipient-free; every other selector
    ///         is owner-gated. The absence of a generic-call selector is
    ///         structural, not merely untested (Task-1 coverage confirms every
    ///         admin selector is owner-gated; `test_NoTradingKeyEntrypoint`
    ///         confirms the trading-key entrypoints move no value externally).
    ///
    ///         `grep -c 'onlyTradingKey' src/PolymarketVault.sol` returns 5 —
    ///         the modifier definition, two NatSpec mentions, and its two
    ///         applications (`splitPosition`, `mergePositions`). `redeemPositions`
    ///         uses an inline trading-key-OR-owner gate, not the modifier.
    function test_NoGenericCallSurface() public {
        // Fund the vault so a successful generic call would have assets to move.
        usdc.mint(address(vault), ERC20_AMOUNT);

        // A raw low-level call carrying an unknown selector. With no
        // call-forwarding `fallback()`/`receive()`, the EVM has no function to
        // dispatch to and the call fails — `success == false`. A vault with a
        // generic-call escape hatch would instead forward and could succeed.
        bytes memory unknownPayload = abi.encodeWithSelector(
            bytes4(keccak256("execute(address,bytes)")),
            address(usdc),
            abi.encodeWithSignature("transfer(address,uint256)", attacker, ERC20_AMOUNT)
        );
        (bool success,) = address(vault).call(unknownPayload);
        assertFalse(success, "vault dispatched an unknown selector - a call-forwarding fallback exists");

        // A bare unknown selector with a random payload — same expectation.
        (bool bareSuccess,) = address(vault).call(abi.encodePacked(bytes4(0xdeadbeef), bytes32(uint256(1))));
        assertFalse(bareSuccess, "vault accepted an arbitrary unknown selector");

        // The funds never moved — no generic path drained the vault.
        assertEq(usdc.balanceOf(address(vault)), ERC20_AMOUNT, "an unknown-selector call moved assets out of the vault");
        assertEq(usdc.balanceOf(attacker), 0, "an unknown-selector call leaked assets to the attacker");
    }

    /// @notice WTHD-03 — the trading key has ZERO callable path to move assets
    ///         or change admin state. Pranking as the trading key against every
    ///         external mutator that exists, each reverts: the admin functions
    ///         revert `OwnableUnauthorizedAccount` (the trading key is not the
    ///         owner). Phase 1 ships no `onlyTradingKey` entrypoint at all.
    /// @dev    Phase 3+ adds `onlyTradingKey` trading entrypoints. Each new
    ///         entrypoint MUST be added here with an assertion that it cannot
    ///         reach an external recipient — the trading key may shuffle value
    ///         between USDC and whitelisted outcome tokens INSIDE the vault and
    ///         nothing else.
    function test_NoTradingKeyEntrypoint() public {
        usdc.mint(address(vault), ERC20_AMOUNT);
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        bytes memory notOwner = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey);

        // Asset-moving functions — the trading key cannot withdraw either type.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.withdrawERC20(usdc, attacker, ERC20_AMOUNT);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.withdrawERC1155(ctf, CTF_ID, attacker, CTF_AMOUNT);

        // Admin functions — the trading key cannot change any admin state.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setTradingKey(attacker);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.revokeTradingKey();

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.pause();

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.unpause();

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.transferOwnership(attacker);

        // Whitelist-admin functions (Phase 2) — the trading key cannot mutate
        // the market whitelist. Non-zero placeholder ids are fine: each call
        // reverts at the `onlyOwner` gate before any argument is inspected, so
        // the trading key has zero path to whitelist a shady market (threat T2).
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.addMarket(bytes32(uint256(1)), 1, 2);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.removeMarket(bytes32(uint256(1)));

        // Integration-address setters (Phase 3) — the trading key cannot change
        // the CTF or collateral address. Both are `onlyOwner`: changing them is
        // the threat-T-03-T7 allowance-hijack vector, so the trading key has no
        // callable path here — each reverts `OwnableUnauthorizedAccount`.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setConditionalTokens(attacker);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setCollateral(attacker);

        // The vault still holds every asset — no trading-key admin call moved
        // value. (The CTF-entrypoint asset-movement property is asserted below.)
        assertEq(usdc.balanceOf(address(vault)), ERC20_AMOUNT, "a trading-key call moved ERC-20 out of the vault");
        assertEq(
            ctf.balanceOf(address(vault), CTF_ID), CTF_AMOUNT, "a trading-key call moved ERC-1155 out of the vault"
        );

        // CTF entrypoints (Phase 3, V2-retrofit Wave B routing) — the trading
        // key IS authorized to call `splitPosition` / `mergePositions` /
        // `redeemPositions`, so a revert is NOT the property to prove here.
        // The property is ASSET MOVEMENT: none of the three takes a recipient
        // parameter, so even a successful trading-key call cannot name an
        // external address — the adapter ships outcome tokens / PMCT back to
        // `msg.sender` (the vault). Under V2 the asset converted is PMCT
        // (the V2 trading collateral) — not raw USDC. Drive a real
        // `splitPosition` + `mergePositions` round trip through the
        // configured adapter mock and assert no value left the vault.
        pmct.mint(address(vault), ERC20_AMOUNT);
        uint256 vaultUsdcBefore = usdc.balanceOf(address(vault));
        uint256 vaultPmctBefore = pmct.balanceOf(address(vault));
        uint256 attackerUsdcBefore = usdc.balanceOf(attacker);
        uint256 attackerPmctBefore = pmct.balanceOf(attacker);

        // The mock derives position ids as keccak256(abi.encode(conditionId,
        // indexSet)); indexSet 1 = YES, 2 = NO. The adapter mock matches.
        uint256 yesPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(1))));
        uint256 noPositionId = uint256(keccak256(abi.encode(CONDITION, uint256(2))));

        // Trading key splits PMCT into a complete binary outcome-token set.
        uint256 splitAmount = ERC20_AMOUNT / 2;
        vm.prank(tradingKey);
        vault.splitPosition(CONDITION, splitAmount);

        // PMCT moved from the vault into the adapter; both outcome tokens
        // minted on the adapter mock to the vault. Value only TRANSFORMED —
        // it did not leave the vault, and none of it reached `attacker`.
        // USDC balance is unchanged across the whole flow (the V2 adapter
        // routes through PMCT — USDC.e wrap/unwrap is the adapter's internal
        // concern, not the vault's).
        assertEq(
            pmct.balanceOf(address(vault)),
            vaultPmctBefore - splitAmount,
            "splitPosition moved the wrong amount of PMCT out of the vault"
        );
        assertEq(
            usdc.balanceOf(address(vault)),
            vaultUsdcBefore,
            "splitPosition unexpectedly moved USDC out of the vault under V2 routing"
        );
        assertEq(
            ctfAdapter.balanceOf(address(vault), yesPositionId),
            splitAmount,
            "splitPosition did not mint the YES outcome token to the vault"
        );
        assertEq(
            ctfAdapter.balanceOf(address(vault), noPositionId),
            splitAmount,
            "splitPosition did not mint the NO outcome token to the vault"
        );
        assertEq(pmct.balanceOf(attacker), attackerPmctBefore, "splitPosition leaked PMCT to an external address");
        assertEq(
            ctfAdapter.balanceOf(attacker, yesPositionId),
            0,
            "splitPosition leaked the YES outcome token to an external address"
        );
        assertEq(
            ctfAdapter.balanceOf(attacker, noPositionId),
            0,
            "splitPosition leaked the NO outcome token to an external address"
        );

        // Trading key merges the complete set back — the exact inverse of split.
        vm.prank(tradingKey);
        vault.mergePositions(CONDITION, splitAmount);

        // After the round trip the vault's PMCT balance is exactly what it
        // was before the split, the outcome tokens are burned, and `attacker`
        // received nothing — value was only ever transformed, never extracted.
        assertEq(
            pmct.balanceOf(address(vault)),
            vaultPmctBefore,
            "a trading-key split/merge round trip changed the vault's PMCT balance"
        );
        assertEq(
            usdc.balanceOf(address(vault)),
            vaultUsdcBefore,
            "a trading-key split/merge round trip unexpectedly changed the vault's USDC balance"
        );
        assertEq(
            ctfAdapter.balanceOf(address(vault), yesPositionId),
            0,
            "mergePositions did not burn the vault's YES outcome token"
        );
        assertEq(
            ctfAdapter.balanceOf(address(vault), noPositionId),
            0,
            "mergePositions did not burn the vault's NO outcome token"
        );
        assertEq(
            pmct.balanceOf(attacker), attackerPmctBefore, "a trading-key split/merge round trip leaked PMCT to attacker"
        );
        assertEq(
            usdc.balanceOf(attacker),
            attackerUsdcBefore,
            "a trading-key split/merge round trip leaked USDC to attacker"
        );

        // `redeemPositions` likewise takes no recipient parameter — the CTF
        // credits the resolved payout to `msg.sender` (the vault). The three
        // CTF entrypoints share this structural property: none can name an
        // external recipient, so no trading-key call has an external-asset-
        // movement path even when it succeeds.

        // Phase 4 owner-only config setter — the trading key cannot rewire
        // the Exchange address. `setExchange(attacker)` would be the
        // highest-impact attack if it were trading-key-callable (a chosen-
        // Exchange allowance hijack); `OwnableUnauthorizedAccount` closes
        // it structurally.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setExchange(attacker);

        // V2 retarget: setMaxFeeRateBps is DELETED — the assertion that
        // the trading key could not call it is gone with the function.

        // V2 retrofit (Wave A) — the trading key cannot touch the new
        // collateral-model mutators. setPmct / setCollateralOnramp /
        // setCollateralOfframp are owner-only config admin (an attacker who
        // controlled them could redirect allowances to a hostile contract).
        // wrapCollateral / unwrapCollateral are owner-only custody decisions
        // (form-conversion between USDC.e and PMCT is custody, not trading).
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setPmct(attacker);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setCollateralOnramp(attacker);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setCollateralOfframp(attacker);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.wrapCollateral(1);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.unwrapCollateral(1);

        // V2 retrofit (Wave B) — the trading key cannot touch the new CTF
        // adapter mutator. setCtfAdapter is owner-only config admin: an
        // attacker who controlled it could redirect PMCT + CTF allowances
        // to a hostile adapter (chosen-adapter allowance hijack).
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setCtfAdapter(attacker);

        // Phase 5.1 (Loss Guardrails) — the trading key cannot touch any
        // of the EIGHT new owner-only setters. All are `onlyOwner`; the
        // trading key has ZERO callable path. None takes a recipient
        // parameter; none has an asset-movement path (invariant 4 of
        // LossGuardrailInvariant proves the vault's balances never change
        // across any setter call). Repeated here for the omnibus
        // enumeration; the sentinel `test_NoNewTradingKeyEntrypoint_Phase5_1`
        // below carries the same property as a stand-alone test.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setEpochCap(1);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setEpochLength(1);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setLossThreshold(1);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setPriceBand(1, 0, 100);

        // setMarketBand needs a whitelisted condition — CONDITION is on
        // the whitelist from setUp.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setMarketBand(CONDITION, 0, 100, 0, 100);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.recordFillSettlement(1, 1, bytes32(uint256(1)));

        // Single-element arrays for the batched variant.
        uint256[] memory deltas51 = new uint256[](1);
        deltas51[0] = 1;
        uint256[] memory losses51 = new uint256[](1);
        losses51[0] = 1;
        bytes32[] memory hashes51 = new bytes32[](1);
        hashes51[0] = bytes32(uint256(2));
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.recordFillSettlements(deltas51, losses51, hashes51);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.resetLossBreaker();

        // Phase 4 / V2 pauseUserOnExchange — the trading key IS authorized
        // to pause but NOT to unpause (asymmetric gating). The pause path
        // succeeds AND moves no value; the unpause path reverts. Both
        // pause and unpause are metadata-only on the V2 Exchange side
        // (UserPausable.sol:27-38), no token transfers.

        uint256 pauseCountBefore = mockExchange.pauseUserCount();
        uint256 unpauseCountBefore = mockExchange.unpauseUserCount();

        vm.prank(tradingKey);
        vault.pauseUserOnExchange();
        assertEq(
            mockExchange.pauseUserCount(), pauseCountBefore + 1, "tradingKey pauseUserOnExchange not recorded"
        );
        assertEq(
            mockExchange.pauseUserSenders(mockExchange.pauseUserCount() - 1),
            address(vault),
            "Exchange did not see the vault as msg.sender for tradingKey-pauseUserOnExchange"
        );

        // unpauseUserOnExchange is OWNER-ONLY — trading key reverts
        // `OwnableUnauthorizedAccount`. The mock unpause counter must NOT
        // increment.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.unpauseUserOnExchange();
        assertEq(
            mockExchange.unpauseUserCount(),
            unpauseCountBefore,
            "tradingKey unpauseUserOnExchange leaked through asymmetric gate"
        );

        // After all Phase 4 trading-key calls, the vault's balances are
        // unchanged and the attacker has received NOTHING — pauseUser is
        // structurally non-asset-moving.
        assertEq(
            usdc.balanceOf(address(vault)), ERC20_AMOUNT, "Phase 4 tradingKey call moved ERC-20 out of the vault"
        );
        assertEq(
            ctf.balanceOf(address(vault), CTF_ID),
            CTF_AMOUNT,
            "Phase 4 tradingKey call moved ERC-1155 out of the vault"
        );
        assertEq(usdc.balanceOf(attacker), 0, "Phase 4 tradingKey call leaked ERC-20 to attacker");
        assertEq(ctf.balanceOf(attacker, CTF_ID), 0, "Phase 4 tradingKey call leaked ERC-1155 to attacker");
    }

    /// @notice WTHD-03 (LOAD-BEARING) — Phase 5.1 added ZERO new
    ///         `onlyTradingKey` functions. The structural separation
    ///         "trading key can never withdraw or leak value" is preserved
    ///         because no Phase 5.1 surface created a new trading-key entry
    ///         point — all eight new mutators are `onlyOwner`. Any future
    ///         phase that adds an `onlyTradingKey` function MUST update this
    ///         hardcoded SET and document why the new entrypoint preserves
    ///         WTHD-03 (no recipient parameter, no asset-movement path).
    /// @dev    The hardcoded list below is the FROZEN trading-key-callable
    ///         surface as of Phase 5.1 close. Phase 6 (Factory) is expected
    ///         to add no trading-key entrypoints; Phase 7 (Security review)
    ///         is read-only. If a v1.x or v2 phase adds one, this test must
    ///         be updated AND the addition must be justified in the phase's
    ///         CONTEXT.md.
    function test_NoNewTradingKeyEntrypoint_Phase5_1() public {
        // The trading-key-callable surface as of Phase 5.1 (4 selectors):
        //   1. splitPosition(bytes32,uint256)   — Phase 3, onlyTradingKey
        //   2. mergePositions(bytes32,uint256)  — Phase 3, onlyTradingKey
        //   3. redeemPositions(bytes32)         — Phase 3, tradingKey-or-owner
        //   4. pauseUserOnExchange()            — Phase 4 (V2 Wave C), tradingKey-or-owner
        //
        // Phase 5.1 added EIGHT new owner-only setters — NONE is in this set.
        // We assert by negation: every Phase 5.1 setter, when called by the
        // trading key, MUST revert OwnableUnauthorizedAccount (because the
        // trading key is not the owner, and the setter has no
        // tradingKey-or-owner gate). This is a SUBSET of the assertions in
        // test_NoTradingKeyEntrypoint above — repeated here as a stand-alone
        // sentinel that survives renaming or restructuring of that omnibus
        // test.
        bytes memory notOwner = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setEpochCap(1);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setEpochLength(1);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setLossThreshold(1);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setPriceBand(1, 0, 100);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setMarketBand(CONDITION, 0, 100, 0, 100);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.recordFillSettlement(1, 1, bytes32(uint256(1)));

        uint256[] memory d = new uint256[](1);
        d[0] = 1;
        uint256[] memory l = new uint256[](1);
        l[0] = 1;
        bytes32[] memory h = new bytes32[](1);
        h[0] = bytes32(uint256(2));
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.recordFillSettlements(d, l, h);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.resetLossBreaker();
    }

    /// @notice WTHD-03 / Phase 4 (V2 retarget) — none of the THREE Phase 4
    ///         mutators (`setExchange`, `pauseUserOnExchange`,
    ///         `unpauseUserOnExchange`) has an asset-exfiltration path
    ///         under any caller — neither the trading key (the design-
    ///         authorised caller for pause) nor an arbitrary attacker can
    ///         move value externally. The load-bearing assertion: the
    ///         vault's USDC and outcome-token balances are EXACTLY equal
    ///         before and after each successful trading-key call, AND the
    ///         attacker's balances stay at zero across every revert path.
    /// @dev    Per-mutator coverage:
    ///         - `setExchange` (owner-only): trading key and attacker both
    ///           revert `OwnableUnauthorizedAccount`. The trading key has
    ///           ZERO callable path (T-04-09).
    ///         - `pauseUserOnExchange` (tradingKey-or-owner): trading key
    ///           succeeds, balances unchanged. Attacker reverts
    ///           `NotTradingKeyOrOwner`.
    ///         - `unpauseUserOnExchange` (owner-only, asymmetric): trading
    ///           key AND attacker both revert `OwnableUnauthorizedAccount`.
    ///           Only the owner may resume trading.
    function test_NoTradingKeyAssetExfil_Phase4() public {
        usdc.mint(address(vault), ERC20_AMOUNT);
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        uint256 vaultUsdcBefore = usdc.balanceOf(address(vault));
        uint256 vaultCtfBefore = ctf.balanceOf(address(vault), CTF_ID);
        uint256 attackerUsdcBefore = usdc.balanceOf(attacker);
        uint256 attackerCtfBefore = ctf.balanceOf(attacker, CTF_ID);

        bytes memory tkNotOwner = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey);
        bytes memory attackerNotOwner =
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker);

        // --- setExchange — owner-only ---

        vm.prank(tradingKey);
        vm.expectRevert(tkNotOwner);
        vault.setExchange(attacker);

        vm.prank(attacker);
        vm.expectRevert(attackerNotOwner);
        vault.setExchange(attacker);

        // --- pauseUserOnExchange — tradingKey-or-owner (V2 retarget) ---

        // Attacker reverts — typed inline-gate error path.
        vm.prank(attacker);
        vm.expectRevert(PolymarketVault.NotTradingKeyOrOwner.selector);
        vault.pauseUserOnExchange();

        // Trading key succeeds — and moves no value.
        vm.prank(tradingKey);
        vault.pauseUserOnExchange();

        // --- unpauseUserOnExchange — OWNER-ONLY (asymmetric gating) ---

        // Trading key cannot unpause — V2 asymmetric hardening.
        vm.prank(tradingKey);
        vm.expectRevert(tkNotOwner);
        vault.unpauseUserOnExchange();

        // Attacker cannot unpause either.
        vm.prank(attacker);
        vm.expectRevert(attackerNotOwner);
        vault.unpauseUserOnExchange();

        // --- Asset-conservation invariant: NO value left the vault, NO
        //     value reached the attacker, across all three Phase 4
        //     mutators under all callers. The structural WTHD-03
        //     guarantee. ---
        assertEq(usdc.balanceOf(address(vault)), vaultUsdcBefore, "Phase 4 mutator drained ERC-20 from the vault");
        assertEq(
            ctf.balanceOf(address(vault), CTF_ID),
            vaultCtfBefore,
            "Phase 4 mutator drained ERC-1155 from the vault"
        );
        assertEq(usdc.balanceOf(attacker), attackerUsdcBefore, "Phase 4 mutator leaked ERC-20 to attacker");
        assertEq(
            ctf.balanceOf(attacker, CTF_ID), attackerCtfBefore, "Phase 4 mutator leaked ERC-1155 to attacker"
        );
        assertEq(vaultUsdcBefore, ERC20_AMOUNT, "test fixture USDC seed mismatch");
        assertEq(vaultCtfBefore, CTF_AMOUNT, "test fixture CTF seed mismatch");
    }
}
