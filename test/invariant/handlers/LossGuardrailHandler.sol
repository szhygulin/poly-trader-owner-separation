// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { PolymarketVault } from "../../../src/PolymarketVault.sol";
import { Order, Side, SignatureType } from "../../../src/libraries/OrderStructs.sol";
import { OrderHashLib } from "../../../src/libraries/OrderHashLib.sol";
import { MockERC20 } from "../../unit/mocks/MockERC20.sol";
import { MockConditionalTokens } from "../../unit/mocks/MockConditionalTokens.sol";
import { MockExchange } from "../../unit/mocks/MockExchange.sol";

/// @title LossGuardrailHandler
/// @notice Bounded actor surface for the Phase 5.1 loss-guardrail invariant
///         fuzzer (`LossGuardrailInvariant`). The handler is the SOLE
///         contract registered via `targetContract` — the fuzzer drives the
///         vault exclusively through these `try*` functions, never directly,
///         per the `WhitelistInvariant` / `CtfValueConservationInvariant`
///         precedent.
/// @dev    The handler exposes 12 fuzzer-callable actions covering the
///         Phase 5.1 setter surface plus the `isValidSignature` view and the
///         load-bearing WTHD-01 owner-withdrawal path. Each action:
///
///         - bounds its arguments to the reachable state space so a revert
///           inside the action signals a genuine vault bug rather than an
///           out-of-range fuzz input;
///         - wraps the vault call in `try/catch` so an expected revert (e.g.
///           a replay of `recordFillSettlement` with a recurring `hashSeed`)
///           does not abort the fuzz run (`fail_on_revert = false` is set in
///           `foundry.toml`; the explicit guard keeps the intent clear);
///         - pranks as `owner` for the eight owner-only setters (and the
///           one `withdrawERC20` action), or as a deterministic non-owner
///           caller for the non-owner attempt arms;
///         - snapshots the vault's USDC / PMCT balance before every setter
///           call and asserts no setter changes either balance — invariant 4
///           (`ghost_setterBalanceDeltaCount == 0`).
///
///         Six ghost variables (all `public` so the invariant test reads
///         them):
///         - `ghost_lastObservedLoss` (uint128) — the `_lossState.realizedLoss`
///           reading after the most recent `recordFillSettlement[s]` or
///           `resetLossBreaker`. Feeds invariant 1 (monotonicity).
///         - `ghost_lastActionWasReset` (bool) — true iff the most recent
///           state-mutating action was `resetLossBreaker`. Lets invariant 1
///           and invariant 3 distinguish a deliberate reset from a regression
///           that silently dropped `realizedLoss`.
///         - `ghost_ownerWithdrawSuccessCount` (uint256) — increments every
///           time `tryOwnerWithdrawERC20` succeeds. Sanity counter only.
///         - `ghost_ownerWithdrawFailureCount` (uint256) — MUST stay 0
///           throughout the fuzz run. Invariant 5 asserts this — a single
///           failed owner withdrawal under any fuzzed sequence is a WTHD-01
///           regression.
///         - `ghost_setterCallCount` (uint256) — total successful setter
///           invocations. Sanity counter so the invariant test can confirm
///           the fuzzer actually drove the handler.
///         - `ghost_setterBalanceDeltaCount` (uint256) — MUST stay 0
///           throughout. Invariant 4 asserts this — a single setter call
///           that changed the vault's USDC or PMCT balance is a regression
///           that broke the structural "guardrail setters never touch
///           custody balances" property.
contract LossGuardrailHandler is Test {
    PolymarketVault internal immutable vault;
    MockERC20 internal immutable usdc;
    MockERC20 internal immutable pmct;
    MockExchange internal immutable exchange;

    /// @notice The vault owner. Owner-only setters and `withdrawERC20` prank
    ///         this address; non-owner attempt arms force a different caller.
    address internal immutable owner;

    /// @notice The trading-key private key used to sign fuzzed orders for
    ///         the two `isValidSignature` view arms. Matches the constant
    ///         used by `VaultEip1271.t.sol` and `VaultLossGuardrails.t.sol`
    ///         so signature recovery follows the same recipe.
    uint256 internal constant TK_PRIVKEY = uint256(0xA11CE);

    /// @notice The trading key derived from `TK_PRIVKEY`. Set by the
    ///         constructor (passed in by the invariant test, which derives
    ///         it via `vm.addr(TK_PRIVKEY)`).
    address internal immutable tradingKey;

    /// @notice The seeded binary-market condition. Matches the invariant
    ///         test's `CONDITION` constant.
    bytes32 internal constant CONDITION = bytes32(uint256(0xC0FFEE));

    /// @notice The seeded binary-market YES outcome token id.
    uint256 internal constant YES_ID = 7001;

    /// @notice The seeded binary-market NO outcome token id.
    uint256 internal constant NO_ID = 7002;

    /// @notice An unconfigured token id the price-band arm occasionally
    ///         targets so the band map stays compact while still exercising
    ///         the "set band for a token never traded" code path.
    uint256 internal constant UNCONFIGURED_ID = 9999;

    // --- Ghost state (public — the invariant test reads these) ---

    /// @notice The `_lossState.realizedLoss` reading after the most recent
    ///         `recordFillSettlement[s]` or `resetLossBreaker`. Feeds
    ///         invariant 1 (loss monotonicity).
    uint128 public ghost_lastObservedLoss;

    /// @notice True iff the most recent state-mutating action was
    ///         `resetLossBreaker`. Lets invariant 1 distinguish a deliberate
    ///         reset from a regression that silently dropped
    ///         `realizedLoss`.
    bool public ghost_lastActionWasReset;

    /// @notice Number of successful `tryOwnerWithdrawERC20` calls. Sanity
    ///         counter for the invariant test to confirm the action arm was
    ///         actually exercised.
    uint256 public ghost_ownerWithdrawSuccessCount;

    /// @notice Number of FAILED `tryOwnerWithdrawERC20` calls. MUST stay 0 —
    ///         invariant 5 asserts this. A single failure is a WTHD-01
    ///         regression: the loss breaker (or any other Phase 5.1 state)
    ///         must NEVER gate owner withdrawal.
    uint256 public ghost_ownerWithdrawFailureCount;

    /// @notice Total successful setter invocations across the fuzz run.
    ///         Sanity counter only.
    uint256 public ghost_setterCallCount;

    /// @notice Number of setter calls that changed the vault's USDC or PMCT
    ///         balance. MUST stay 0 — invariant 4 asserts this. A non-zero
    ///         count is a regression that broke the structural "guardrail
    ///         setters never touch custody balances" property (the setters
    ///         are pure config writes — they own no external-call path that
    ///         could move tokens).
    uint256 public ghost_setterBalanceDeltaCount;

    constructor(
        PolymarketVault vault_,
        MockERC20 usdc_,
        MockERC20 pmct_,
        MockExchange exchange_,
        address owner_,
        address tradingKey_
    ) {
        vault = vault_;
        usdc = usdc_;
        pmct = pmct_;
        exchange = exchange_;
        owner = owner_;
        tradingKey = tradingKey_;
    }

    // --- Internal helpers ---

    /// @dev Maps a fuzzed seed to a deterministic non-owner, non-zero caller.
    ///      Mirrors `VaultHandler._nonOwnerCaller` so the bound-to-non-owner
    ///      idiom is consistent across the project's handler suite.
    function _nonOwnerCaller(address seed) internal view returns (address caller) {
        caller = address(uint160(uint256(keccak256(abi.encode(seed))) | 1));
        if (caller == owner) {
            caller = address(uint160(uint256(uint160(caller)) ^ 1));
        }
    }

    /// @dev Snapshots the vault's USDC + PMCT balances. Returned to
    ///      `_assertNoSetterBalanceDelta` post-call so a setter that moved
    ///      either balance is caught and counted.
    function _snapshotBalances() internal view returns (uint256 vaultPmct, uint256 vaultUsdc) {
        vaultPmct = pmct.balanceOf(address(vault));
        vaultUsdc = usdc.balanceOf(address(vault));
    }

    /// @dev Asserts the vault's USDC + PMCT balances are unchanged from the
    ///      snapshot `prePmct` / `preUsdc`. A mismatch increments
    ///      `ghost_setterBalanceDeltaCount` rather than `revert`ing — under
    ///      `fail_on_revert = false` a `revert` here would be silently
    ///      absorbed by the invariant runner's per-call try/catch. The
    ///      counter is the EXPLICIT signal the invariant function asserts
    ///      against (invariant 4).
    function _assertNoSetterBalanceDelta(uint256 prePmct, uint256 preUsdc) internal {
        (uint256 postPmct, uint256 postUsdc) = _snapshotBalances();
        if (postPmct != prePmct || postUsdc != preUsdc) {
            ghost_setterBalanceDeltaCount += 1;
        }
    }

    /// @dev Builds a fuzzed Order using the configured vault as maker / signer
    ///      and the supplied `side` / amounts / `tokenId`. The signature blob
    ///      is left empty — the `_signedBlob` helper attaches the trading-key
    ///      ECDSA sig.
    function _buildOrder(Side side, uint256 makerAmount, uint256 takerAmount, uint256 salt, uint256 tokenId)
        internal
        view
        returns (Order memory o)
    {
        o = Order({
            salt: salt,
            maker: address(vault),
            signer: address(vault),
            tokenId: tokenId,
            makerAmount: makerAmount,
            takerAmount: takerAmount,
            side: side,
            signatureType: SignatureType.POLY_1271,
            timestamp: 1_700_000_000_000,
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: ""
        });
    }

    /// @dev Signs `o` with the handler's `TK_PRIVKEY`, returns the EIP-712
    ///      hash and the `(Order, tradingKeySig)` blob the vault decodes
    ///      inside `isValidSignature`. Mirrors `VaultEip1271.t.sol`.
    function _signedBlob(Order memory o) internal view returns (bytes32 h, bytes memory blob) {
        h = OrderHashLib.hashOrder(o, address(exchange), block.chainid);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(TK_PRIVKEY, h);
        bytes memory tkSig = abi.encodePacked(r, s, v);
        blob = abi.encode(o, tkSig);
    }

    // --- 12 fuzzer-callable action functions ---

    /// @notice Arm 1 — owner-prank `setEpochCap`. Bound to [netDeployed,
    ///         1e30] so a fuzzer-lowered cap never falls below the live
    ///         accumulator (production does NOT reconcile `netDeployed`
    ///         against a lowered cap; that's a view-side gate, not a
    ///         storage invariant). Cap is also allowed to be zero, which
    ///         the bound() lo-side excludes — branch on netDeployed==0
    ///         to permit it.
    function trySetEpochCap(uint128 cap) external {
        (,, uint128 netDeployed) = vault.epochState();
        // Bound upper to max(netDeployed, 1e30) so bound() never sees lo > hi
        // even after a setEpochLength(0) path pushed netDeployed above 1e30.
        uint256 hi = netDeployed > 1e30 ? uint256(netDeployed) : uint256(1e30);
        cap = uint128(bound(cap, netDeployed, hi));
        (uint256 p, uint256 u) = _snapshotBalances();
        vm.prank(owner);
        try vault.setEpochCap(cap) { } catch { /* owner with valid cap should not revert */ }
        _assertNoSetterBalanceDelta(p, u);
        ghost_setterCallCount += 1;
    }

    /// @notice Arm 2 — owner-prank `setEpochLength`. Bound to [0, 30 days].
    ///         D-03 clean-state: setting a new length zeros the accumulator
    ///         AND resets startTime. The handler does not need to assert
    ///         this here (covered in unit tests); the invariant only needs
    ///         to know `lastActionWasReset` stays false (this is a config
    ///         setter, not a breaker reset).
    function trySetEpochLength(uint64 length) external {
        length = uint64(bound(length, 0, 30 days));
        (uint256 p, uint256 u) = _snapshotBalances();
        vm.prank(owner);
        try vault.setEpochLength(length) { } catch { }
        _assertNoSetterBalanceDelta(p, u);
        ghost_setterCallCount += 1;
    }

    /// @notice Arm 3 — owner-prank `setLossThreshold`. Bound so the new
    ///         threshold is always STRICTLY GREATER than the current
    ///         `realizedLoss`. This is a HANDLER-LEVEL bound (not a
    ///         production guarantee — the setter allows arbitrary values
    ///         per `test_SetLossThreshold_DoesNotAutoClearTrippedBreaker`),
    ///         and it keeps the fuzz trajectory inside the state space
    ///         where invariant 3's "threshold crossed -> tripped"
    ///         direction holds: production auto-trips ONLY inside
    ///         `_applyFillSettlement` when a fill pushes realizedLoss
    ///         ACROSS threshold. Lowering threshold via a setter does
    ///         NOT retroactively trip — even setting threshold == realizedLoss
    ///         leaves the breaker untripped because the auto-trip check
    ///         only fires inside the fill helper. Strict inequality
    ///         keeps both directions of invariant 3 testable. The
    ///         "threshold can be lowered below realizedLoss" production
    ///         behavior is unit-tested separately.
    function trySetLossThreshold(uint128 threshold) external {
        (uint128 realizedLoss,) = vault.lossState();
        if (realizedLoss == type(uint128).max) return; // no headroom above realizedLoss
        uint128 lo = realizedLoss + 1;
        threshold = uint128(bound(threshold, lo, type(uint128).max / 4));
        (uint256 p, uint256 u) = _snapshotBalances();
        vm.prank(owner);
        try vault.setLossThreshold(threshold) { } catch { }
        _assertNoSetterBalanceDelta(p, u);
        ghost_setterCallCount += 1;
    }

    /// @notice Arm 4 — owner-prank `setPriceBand`. Clamps so the call
    ///         always SUCCEEDS (revert paths are unit-tested in Plan 02).
    ///         Token id pool bounded to {YES_ID, NO_ID, UNCONFIGURED_ID}
    ///         so the band map stays compact across the 256x64 sequence.
    function trySetPriceBand(uint256 seedToken, uint64 lo, uint64 hi) external {
        hi = uint64(bound(hi, 0, 10000));
        lo = uint64(bound(lo, 0, hi));
        uint256 pickToken = bound(seedToken, 0, 2);
        uint256 tokenId = pickToken == 0 ? YES_ID : (pickToken == 1 ? NO_ID : UNCONFIGURED_ID);
        (uint256 p, uint256 u) = _snapshotBalances();
        vm.prank(owner);
        try vault.setPriceBand(tokenId, lo, hi) { } catch { }
        _assertNoSetterBalanceDelta(p, u);
        ghost_setterCallCount += 1;
    }

    /// @notice Arm 5 — owner-prank `setMarketBand`. Same clamp shape as
    ///         `trySetPriceBand` so the call always succeeds; targets the
    ///         seeded CONDITION so the YES/NO ids resolve via the whitelist.
    function trySetMarketBand(uint64 yesLo, uint64 yesHi, uint64 noLo, uint64 noHi) external {
        yesHi = uint64(bound(yesHi, 0, 10000));
        yesLo = uint64(bound(yesLo, 0, yesHi));
        noHi = uint64(bound(noHi, 0, 10000));
        noLo = uint64(bound(noLo, 0, noHi));
        (uint256 p, uint256 u) = _snapshotBalances();
        vm.prank(owner);
        try vault.setMarketBand(CONDITION, yesLo, yesHi, noLo, noHi) { } catch { }
        _assertNoSetterBalanceDelta(p, u);
        ghost_setterCallCount += 1;
    }

    /// @notice Arm 6 — owner-prank `recordFillSettlement`. Bound d to
    ///         the LIVE headroom (`epochCap - netDeployed`) so each fill
    ///         stays inside the current epoch's remaining budget — keeps
    ///         invariant 2 testing the STRUCTURAL "rollover preserves
    ///         cap" property rather than catching a fuzzer-level
    ///         over-budget input (production does NOT enforce `epochCap`
    ///         inside `recordFillSettlement` — the cap is a view-side
    ///         gate at step 8d, so an unbounded handler delta could
    ///         legitimately push the accumulator past `epochCap` without
    ///         violating any production guarantee). When `epochLength == 0`
    ///         the rollover branch never fires and the accumulator grows
    ///         monotonically; the headroom bound keeps that path inside
    ///         the cap too. Bound l to `uint64.max` to leave the
    ///         loss-side dynamics unconstrained. Tracks `lastObservedLoss`
    ///         from the live `_lossState` reading and clears
    ///         `lastActionWasReset` so invariant 1 / 3 can distinguish a
    ///         fill from a reset. A replay of the same `hashSeed`
    ///         triggers `FillAlreadyRecorded`, absorbed by the catch.
    function tryRecordFillSettlement(uint256 d, uint256 l, uint256 hashSeed) external {
        uint256 hi = _liveHeadroom();
        if (hi == 0) return; // no budget left this epoch; skip the fill
        d = bound(d, 0, hi);
        l = bound(l, 0, type(uint64).max);
        bytes32 h = keccak256(abi.encode("fill", hashSeed));
        (uint256 p, uint256 u) = _snapshotBalances();
        vm.prank(owner);
        try vault.recordFillSettlement(d, l, h) {
            (uint128 realizedLoss,) = vault.lossState();
            ghost_lastObservedLoss = realizedLoss;
            ghost_lastActionWasReset = false;
        } catch { /* FillAlreadyRecorded on replay — absorb */ }
        _assertNoSetterBalanceDelta(p, u);
        ghost_setterCallCount += 1;
    }

    /// @dev Live headroom = `epochCap - netDeployed`, accounting for the
    ///      lazy mutating rollover inside `_applyFillSettlement` (when
    ///      the epoch boundary has passed, netDeployed will be reset to
    ///      0 before the fill is applied, so the full cap is available).
    ///      Returns 0 if the cap is 0 (handler arm short-circuits) since
    ///      that's the "cap disabled" semantics — but in that disabled
    ///      mode invariant 2's `cap != 0` guard skips the check anyway.
    function _liveHeadroom() internal view returns (uint256) {
        uint128 cap = vault.epochCap();
        if (cap == 0) return type(uint128).max; // cap disabled; bound to uint128 max
        (uint64 startTime, uint64 length, uint128 netDeployed) = vault.epochState();
        bool rolledOver = length != 0 && block.timestamp >= uint256(startTime) + uint256(length);
        uint128 effectiveNet = rolledOver ? 0 : netDeployed;
        if (effectiveNet >= cap) return 0;
        return uint256(cap - effectiveNet);
    }

    /// @notice Arm 7 — owner-prank `recordFillSettlements` (batched
    ///         variant). Bound batch size to [1, 8]; per-fill `d` is
    ///         bounded so the WHOLE BATCH fits inside the live headroom
    ///         (`epochCap - netDeployed`, accounting for lazy rollover),
    ///         keeping invariant 2 testing the structural rollover
    ///         property. Per-fill hashes are seed-+-index-derived so
    ///         intra-batch duplicates do not arise (a duplicate would
    ///         trigger `FillAlreadyRecorded`, which the catch absorbs
    ///         anyway).
    function tryRecordFillSettlements(uint256 batchSize, uint256 seed) external {
        uint256 n = bound(batchSize, 1, 8);
        uint256 hi = _liveHeadroom();
        if (hi == 0) return; // no budget left this epoch; skip the batch
        // Shrink n so each per-fill bound is at LEAST 1 — without this,
        // 8 forced-1 fills would overrun a sub-8 headroom by ~7.
        if (n > hi) n = hi;
        uint256 perFillHi = hi / n;
        uint256[] memory deltas = new uint256[](n);
        uint256[] memory losses = new uint256[](n);
        bytes32[] memory hashes = new bytes32[](n);
        for (uint256 i = 0; i < n; i++) {
            deltas[i] = bound(uint256(keccak256(abi.encode("d", seed, i))), 0, perFillHi);
            losses[i] = bound(uint256(keccak256(abi.encode("l", seed, i))), 0, type(uint64).max);
            hashes[i] = keccak256(abi.encode("batch-fill", seed, i));
        }
        (uint256 p, uint256 u) = _snapshotBalances();
        vm.prank(owner);
        try vault.recordFillSettlements(deltas, losses, hashes) {
            (uint128 realizedLoss,) = vault.lossState();
            ghost_lastObservedLoss = realizedLoss;
            ghost_lastActionWasReset = false;
        } catch { /* replay across calls absorbed */ }
        _assertNoSetterBalanceDelta(p, u);
        ghost_setterCallCount += 1;
    }

    /// @notice Arm 8 — owner-prank `resetLossBreaker`. Zeros
    ///         `lastObservedLoss` ghost so the monotonicity check in
    ///         invariant 1 starts fresh from this step, and sets
    ///         `lastActionWasReset = true` so invariant 3 can permit
    ///         the post-reset !tripped reading.
    function tryResetLossBreaker() external {
        (uint256 p, uint256 u) = _snapshotBalances();
        vm.prank(owner);
        try vault.resetLossBreaker() {
            ghost_lastObservedLoss = 0;
            ghost_lastActionWasReset = true;
        } catch { }
        _assertNoSetterBalanceDelta(p, u);
        ghost_setterCallCount += 1;
    }

    /// @notice Arm 9 — NON-owner staticcall to `vault.isValidSignature`
    ///         with a synthesised BUY order. The handler does NOT assert
    ///         the return — the point is to exercise the step-8 view
    ///         under the staticcall boundary so invariant 4 catches any
    ///         state mutation that leaks through.
    function tryIsValidSignatureBuy(uint256 seed) external {
        Order memory o = _buildOrder(
            Side.BUY,
            bound(seed, 1, 1e18),
            bound(seed >> 32, 1, 1e18),
            uint256(keccak256(abi.encode("salt-buy", seed))),
            YES_ID
        );
        (bytes32 h, bytes memory blob) = _signedBlob(o);
        (uint256 p, uint256 u) = _snapshotBalances();
        try this.callIsValidSignature(h, blob) { } catch { }
        _assertNoSetterBalanceDelta(p, u);
    }

    /// @notice Arm 10 — same as arm 9 for SELL orders.
    function tryIsValidSignatureSell(uint256 seed) external {
        Order memory o = _buildOrder(
            Side.SELL,
            bound(seed, 1, 1e18),
            bound(seed >> 32, 1, 1e18),
            uint256(keccak256(abi.encode("salt-sell", seed))),
            NO_ID
        );
        (bytes32 h, bytes memory blob) = _signedBlob(o);
        (uint256 p, uint256 u) = _snapshotBalances();
        try this.callIsValidSignature(h, blob) { } catch { }
        _assertNoSetterBalanceDelta(p, u);
    }

    /// @notice External wrapper so `vault.isValidSignature` runs under
    ///         the EVM staticcall boundary semantics rather than a direct
    ///         in-handler call. Pitfall 5 enforcement: verifies the view
    ///         truly cannot SSTORE under staticcall — if it could, the
    ///         direct in-handler call would still be allowed to mutate.
    function callIsValidSignature(bytes32 h, bytes memory blob) external view {
        vault.isValidSignature(h, blob);
    }

    /// @notice Arm 11 — pranks as a deterministic NON-owner caller and
    ///         calls a fuzz-selected Phase 5.1 setter. Every call MUST
    ///         revert (the setter is `onlyOwner`); the catch absorbs the
    ///         revert. Invariants 1-4 catch any state change that leaks
    ///         through — a regression that dropped the `onlyOwner` gate
    ///         on any setter would surface as a balance delta (invariant 4)
    ///         or a non-monotonic loss reading (invariant 1).
    function tryNonOwnerCallSetter(address callerSeed, uint256 actionSeed) external {
        address caller = _nonOwnerCaller(callerSeed);
        uint256 pick = bound(actionSeed, 0, 7);
        vm.prank(caller);
        if (pick == 0) {
            try vault.setEpochCap(1) { } catch { }
        } else if (pick == 1) {
            try vault.setEpochLength(1) { } catch { }
        } else if (pick == 2) {
            try vault.setLossThreshold(1) { } catch { }
        } else if (pick == 3) {
            try vault.setPriceBand(YES_ID, 1, 2) { } catch { }
        } else if (pick == 4) {
            try vault.setMarketBand(CONDITION, 1, 2, 1, 2) { } catch { }
        } else if (pick == 5) {
            try vault.recordFillSettlement(1, 1, bytes32(actionSeed)) { } catch { }
        } else if (pick == 6) {
            uint256[] memory a = new uint256[](1);
            a[0] = 1;
            bytes32[] memory hs = new bytes32[](1);
            hs[0] = bytes32(actionSeed);
            try vault.recordFillSettlements(a, a, hs) { } catch { }
        } else {
            try vault.resetLossBreaker() { } catch { }
        }
    }

    /// @notice Arm 12 — owner-prank `withdrawERC20`. THIS IS THE LOAD-
    ///         BEARING WTHD-01 REGRESSION INSIDE THE FUZZ LOOP. Pre-funds
    ///         the vault so the withdrawal has something to take, then
    ///         pranks as owner and calls `withdrawERC20`. A failure
    ///         INCREMENTS `ghost_ownerWithdrawFailureCount`, which
    ///         invariant 5 asserts STAYS AT ZERO — even after sequences
    ///         that trip the breaker, the owner MUST still be able to
    ///         move funds out.
    function tryOwnerWithdrawERC20() external {
        // Pre-fund so the withdrawal has something to take. Direct-mint
        // does not invoke any vault hook — keeps this action focused on
        // the WTHD-01 property and out of the balance-delta accounting.
        usdc.mint(address(vault), 100);
        vm.prank(owner);
        try vault.withdrawERC20(usdc, owner, 1) {
            ghost_ownerWithdrawSuccessCount += 1;
        } catch {
            ghost_ownerWithdrawFailureCount += 1;
        }
    }
}
