// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { StdInvariant } from "forge-std/StdInvariant.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockERC20 } from "../unit/mocks/MockERC20.sol";
import { MockConditionalTokens } from "../unit/mocks/MockConditionalTokens.sol";
import { MockExchange } from "../unit/mocks/MockExchange.sol";
import { LossGuardrailHandler } from "./handlers/LossGuardrailHandler.sol";

/// @title LossGuardrailInvariant
/// @notice Loss-guardrail invariant suite for the Phase 5.1 surface. The
///         fuzzer drives only the bounded `LossGuardrailHandler` actor
///         surface (12 try* arms covering every owner-only Phase 5.1
///         setter, both `isValidSignature` paths under the staticcall
///         boundary, the non-owner gate, and the owner-withdrawal path).
///         The suite proves FIVE properties across every fuzzed sequence
///         per RESEARCH §11.3:
///
///         1. **Loss monotonicity** — `_lossState.realizedLoss` is
///            monotonically non-decreasing across handler steps UNLESS the
///            last step was `resetLossBreaker` (tracked via ghost).
///         2. **Per-epoch counter stays under cap** — when `epochCap != 0`,
///            `_epochState.netDeployed` never exceeds `epochCap` (mutating
///            rollover preserves the cap).
///         3. **Breaker state machine** — `lossBreakerTripped == true`
///            whenever `realizedLoss >= threshold`; after `resetLossBreaker`
///            with no subsequent fill that re-crosses, `tripped == false`.
///         4. **Vault PMCT/USDC balance immutability under setters** — no
///            guardrail setter (or `isValidSignature` view) changes either
///            balance. The handler increments
///            `ghost_setterBalanceDeltaCount` on every mismatch; the
///            invariant asserts it stays at zero.
///         5. **Owner withdrawal never fails** — `tryOwnerWithdrawERC20`
///            INSIDE the handler tracks success / failure counters; the
///            invariant asserts the failure counter STAYS AT ZERO across
///            every 256x64 sequence — even after sequences that trip the
///            breaker. Load-bearing WTHD-01 regression in the fuzz loop.
///
/// @dev    Registers ONLY the handler via `targetContract`, per the
///         `WhitelistInvariant` / `CtfValueConservationInvariant`
///         precedent. Default invariant profile is 256x64 with
///         `fail_on_revert = false` — the handler's `try/catch` arms
///         absorb expected reverts (e.g. `FillAlreadyRecorded` on replay)
///         so a real bug surfaces as an invariant assertion failure, not
///         a silently swallowed handler-level revert.
///
///         Breaker-state-machine invariant 3 asserts the simpler one-way
///         direction (threshold crossed -> tripped; post-reset clear ->
///         !tripped) — the full IFF is harder to express across atomic
///         snapshots and RESEARCH §11.3 invariant 3 explicitly permits this
///         simplification for v1. The fully bidirectional unit version is
///         covered by `test_ResetLossBreaker_CanReTrip` in
///         `VaultLossGuardrails.t.sol`.
contract LossGuardrailInvariant is StdInvariant, Test {
    PolymarketVault internal vault;
    MockConditionalTokens internal ctf;
    MockERC20 internal usdc;
    MockERC20 internal pmct;
    MockExchange internal exchange;
    LossGuardrailHandler internal handler;

    address internal owner = makeAddr("owner");

    /// @notice Trading-key private key + derived address. The handler's
    ///         `_signedBlob` signs as this key so signature recovery
    ///         matches the Phase 4 EIP-712 recipe.
    uint256 internal constant TK_PRIVKEY = uint256(0xA11CE);
    address internal tradingKey;

    /// @notice The seeded binary-market condition; matches the handler's
    ///         constant so the fuzzed `setMarketBand` / `isValidSignature`
    ///         arms land on the whitelisted market.
    bytes32 internal constant CONDITION = bytes32(uint256(0xC0FFEE));
    uint256 internal constant YES_ID = 7001;
    uint256 internal constant NO_ID = 7002;

    function setUp() public {
        usdc = new MockERC20();
        pmct = new MockERC20();
        ctf = new MockConditionalTokens();
        exchange = new MockExchange();

        tradingKey = vm.addr(TK_PRIVKEY);
        vault = new PolymarketVault(owner, tradingKey);

        vm.startPrank(owner);
        vault.addMarket(CONDITION, YES_ID, NO_ID);
        vault.setCollateral(address(usdc));
        vault.setConditionalTokens(address(ctf));
        // V2 retrofit: PMCT must be configured before setExchange.
        vault.setPmct(address(pmct));
        vault.setExchange(address(exchange));

        // Seed default guardrail state so the invariants have a meaningful
        // state space to traverse:
        //   - epochCap = 100e6 PMCT  -> invariant 2 has a non-zero cap;
        //   - epochLength = 3600s    -> rollover boundary is reachable;
        //   - lossThreshold = 1e9    -> breaker can be tripped by fuzzed
        //                                losses while remaining far above
        //                                a typical single-fill delta;
        //   - YES/NO price bands     -> step 8c has a configured gate.
        vault.setEpochCap(100_000_000);
        vault.setEpochLength(3600);
        vault.setLossThreshold(1_000_000_000);
        vault.setPriceBand(YES_ID, 1000, 9000);
        vault.setPriceBand(NO_ID, 1000, 9000);
        vm.stopPrank();

        handler = new LossGuardrailHandler(vault, usdc, pmct, exchange, owner, tradingKey);

        // Register ONLY the handler — the fuzzer drives the vault
        // exclusively through the bounded handler surface, never directly.
        targetContract(address(handler));
    }

    // --- INVARIANT 1 — Loss monotonicity ---

    /// @notice `_lossState.realizedLoss` is monotonically non-decreasing
    ///         across handler steps UNLESS the last state-mutating step
    ///         was `resetLossBreaker` (which deliberately zeros the
    ///         realized loss). A regression that silently dropped the
    ///         realized-loss counter would fail this — even with the
    ///         "reset is allowed to drop" escape hatch, no other code
    ///         path may decrease it.
    function invariant_1_LossMonotonicity() public view {
        (uint128 realizedLoss,) = vault.lossState();
        bool wasReset = handler.ghost_lastActionWasReset();
        uint128 lastObs = handler.ghost_lastObservedLoss();
        assertTrue(
            realizedLoss >= lastObs || wasReset, "realized loss decreased without a resetLossBreaker - invariant 1"
        );
    }

    // --- INVARIANT 2 — Per-epoch counter stays under cap ---

    /// @notice When `epochCap != 0`, the per-epoch `netDeployed`
    ///         accumulator never exceeds the cap across any fuzzed
    ///         sequence. The mutating rollover inside
    ///         `_applyFillSettlement` resets `netDeployed` to the fresh
    ///         delta when the boundary is crossed, so the live reading
    ///         is always [the fresh delta from the latest fill] when
    ///         post-rollover, or [accumulated deltas inside the active
    ///         epoch] otherwise — both bounded by `epochCap` because the
    ///         handler bounds each per-fill delta to `uint64.max` and
    ///         `setEpochCap` is bound to 1e30. A regression that skipped
    ///         the rollover (or accumulated across epoch boundaries)
    ///         would fail this.
    function invariant_2_EpochCapNotExceeded() public view {
        (,, uint128 netDeployed) = vault.epochState();
        uint128 cap = vault.epochCap();
        if (cap != 0) {
            assertLe(netDeployed, cap, "epoch accumulator exceeded cap - invariant 2");
        }
    }

    // --- INVARIANT 3 — Breaker state machine (one-way directions) ---

    /// @notice Two directions of the breaker state machine, per RESEARCH
    ///         §11.3 invariant 3 (one-way simplification):
    ///         - threshold crossed -> tripped: if `threshold != 0` and
    ///           `realizedLoss >= threshold`, `lossBreakerTripped` MUST
    ///           be true. A regression that delayed or skipped the trip
    ///           detection inside `_applyFillSettlement` would fail
    ///           this.
    ///         - post-reset clear (when no subsequent fill re-crossed):
    ///           if the last action was `resetLossBreaker` AND the live
    ///           `realizedLoss` is below `threshold`, `tripped` MUST be
    ///           false. A regression that left `lossBreakerTripped`
    ///           latched after a reset would fail this.
    function invariant_3_BreakerStateMachine() public view {
        (uint128 realizedLoss, uint128 threshold) = vault.lossState();
        bool tripped = vault.lossBreakerTripped();

        // Direction 1: threshold crossed -> tripped.
        if (threshold != 0 && realizedLoss >= threshold) {
            assertTrue(tripped, "breaker not tripped despite threshold crossed - invariant 3");
        }

        // Direction 2: post-reset clear (when no subsequent fill re-crossed
        // the threshold). `ghost_lastActionWasReset == true` AND
        // `realizedLoss < threshold` means the most recent state change was
        // a reset and the loss has not since climbed back above the gate —
        // `tripped` must be false.
        if (handler.ghost_lastActionWasReset() && realizedLoss < threshold) {
            assertFalse(tripped, "breaker still tripped after reset with realizedLoss < threshold - invariant 3");
        }
    }

    // --- INVARIANT 4 — Vault PMCT/USDC balance immutability under setters ---

    /// @notice No guardrail setter (`setEpochCap`, `setEpochLength`,
    ///         `setLossThreshold`, `setPriceBand`, `setMarketBand`,
    ///         `recordFillSettlement`, `recordFillSettlements`,
    ///         `resetLossBreaker`) and no `isValidSignature` view call
    ///         changes the vault's PMCT or USDC balance. The handler
    ///         snapshots both balances before every setter call and
    ///         increments `ghost_setterBalanceDeltaCount` on any
    ///         mismatch; the invariant asserts the counter STAYS AT
    ///         ZERO. A regression that gave any setter an external-call
    ///         path (or made the view mutate state) would fail this.
    function invariant_4_VaultBalanceUnchangedBySetters() public view {
        assertEq(
            handler.ghost_setterBalanceDeltaCount(),
            0,
            "a guardrail setter or isValidSignature call changed the vault balance - invariant 4"
        );
    }

    // --- INVARIANT 5 — Owner withdrawal never fails ---

    /// @notice Owner withdrawal succeeds regardless of fuzzer state —
    ///         the loss breaker (or any other Phase 5.1 state) must
    ///         NEVER gate `withdrawERC20`. The handler pre-funds the
    ///         vault then pranks as owner; success increments
    ///         `ghost_ownerWithdrawSuccessCount`, failure increments
    ///         `ghost_ownerWithdrawFailureCount`. The invariant asserts
    ///         the failure counter STAYS AT ZERO across every 256x64
    ///         sequence — a single failure is a WTHD-01 regression and
    ///         a structural violation of the owner / trading-key
    ///         separation.
    function invariant_5_OwnerWithdrawalNeverFails() public view {
        assertEq(
            handler.ghost_ownerWithdrawFailureCount(),
            0,
            "owner withdrawERC20 failed during a fuzzed sequence - WTHD-01 regression - invariant 5"
        );
    }
}
