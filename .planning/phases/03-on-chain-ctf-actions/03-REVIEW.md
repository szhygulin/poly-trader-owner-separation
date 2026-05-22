---
phase: 03-on-chain-ctf-actions
reviewed: 2026-05-23T00:00:00Z
depth: standard
files_reviewed: 7
files_reviewed_list:
  - src/PolymarketVault.sol
  - src/interfaces/IConditionalTokens.sol
  - test/unit/mocks/MockConditionalTokens.sol
  - test/unit/VaultCtfActions.t.sol
  - test/unit/VaultAccessControl.t.sol
  - test/invariant/CtfValueConservation.invariant.t.sol
  - test/invariant/handlers/CtfHandler.sol
findings:
  critical: 0
  warning: 3
  info: 4
  total: 7
status: issues_found
---

# Phase 3: Code Review Report

**Reviewed:** 2026-05-23T00:00:00Z
**Depth:** standard
**Files Reviewed:** 7
**Status:** issues_found

## Summary

Phase 3 adds the CTF integration to the custody vault `src/PolymarketVault.sol`: two owner-only integration-address setters (`setConditionalTokens` / `setCollateral`) and three trading-key entrypoints (`splitPosition` / `mergePositions` / `redeemPositions`). The core security properties hold up under adversarial review:

- **Scoped allowance is correctly managed.** `setConditionalTokens` zeroes the OLD CTF's allowance with `forceApprove(oldCtf, 0)` before approving the new one. No trading-key path touches any allowance. No stale max allowance survives a CTF rotation.
- **No external recipient.** All three CTF entrypoints omit a recipient parameter; the CTF mints/returns to `msg.sender` (the vault). A malicious trading key cannot route value out via split/merge/redeem. The invariant suite and `test_NoTradingKeyEntrypoint` both back this structurally.
- **Whitelist gate is correctly placed.** Every CTF entrypoint calls `isConditionWhitelisted` before any external call or state change.
- **`redeemPositions` dual-caller gate is correct.** Trading-key-OR-owner; the trading-key path (not the owner path) is paused-blocked.
- **Reentrancy.** `nonReentrant` is applied to all three CTF entrypoints; checks precede the external call in each.
- **`_binaryPartition()` `[1,2]`** is correct for a top-level binary market, and Solidity 0.8.24 gives default overflow protection.

No BLOCKER-severity defects were found in the production contract. The findings below are robustness gaps and a divergence between the mock's redeem semantics and the real Gnosis CTF that weakens the offline test guarantee — none ship incorrect on-chain behavior, but two (WR-01, WR-02) affect how much confidence the test suite actually earns.

## Warnings

### WR-01: Mock `redeemPositions` payout indexing diverges from the real Gnosis CTF — offline redeem tests do not exercise true CTF semantics

**File:** `test/unit/mocks/MockConditionalTokens.sol:63-80`

**Issue:** The mock computes redeem payout as `bal * _payoutNumerators[conditionId][i] / den` where `i` is the **array position** in the `indexSets` argument. The real Gnosis Conditional Tokens framework does not work this way: it iterates the bits of each index set and sums `payoutNumerator[outcomeSlot]` over the set bits, then multiplies. For a binary market called with `indexSets = [1, 2]` the array-position shortcut happens to coincide with the bit-position result, so the existing tests pass — but the mock will silently produce wrong payouts for any non-`[1,2]`-ordered or multi-outcome index set, and it does not validate that index sets are disjoint singletons. The phase contract only ever passes `[1,2]`, so this is not a vault bug; it is a fidelity gap that means `redeemPositions` is NOT actually tested against real CTF redemption math offline. The real-CTF redeem path is deferred to Phase 7 fork tests (per the mock's own docstring), so until then redeem correctness rests on an approximation.

**Fix:** Either (a) document explicitly in the mock docstring that redeem payout indexing is a binary-`[1,2]`-only approximation and real semantics are deferred to fork tests, or (b) make the mock derive the outcome slot from the index set bit (`indexSets[i]` is `1<<slot`) so it matches the real CTF for any partition:
```solidity
// outcome slot for a singleton index set 1<<slot
uint256 slot = _slotOf(indexSets[i]); // log2; revert if not a power of two
payout += bal * _payoutNumerators[conditionId][slot] / den;
```

### WR-02: Mock `splitPosition` / `mergePositions` use raw `transferFrom` / `transfer` and ignore the boolean return — a non-reverting-on-failure collateral token would silently break value conservation

**File:** `test/unit/mocks/MockConditionalTokens.sol:39,59,79`

**Issue:** The mock pulls and returns collateral with raw `collateralToken.transferFrom(...)` / `.transfer(...)` and discards the `bool` return value. The project's own STACK notes USDC on Polygon "does not revert on failure on some code paths" — that is precisely why the vault uses `SafeERC20`. The unit-test `MockERC20` is a standard OZ ERC20 that reverts on failure, so the discarded boolean is harmless here. But the real Gnosis CTF uses `SafeERC20` internally; the mock does not. The consequence: the offline suite cannot catch a regression where the vault's allowance is insufficient and the collateral token returns `false` instead of reverting — the mock would mint outcome tokens with no collateral pulled, breaking value conservation, and `fail_on_revert = false` would let the invariant run continue. The invariant `invariant_VaultValueIsConserved` would then catch the drift, so this is defense-in-depth rather than an exploitable hole, but the mock should not model a token weaker than the real CTF.

**Fix:** Have the mock check the return value (or use `SafeERC20`) so a `false`-returning token causes a revert, matching real CTF behavior:
```solidity
require(collateralToken.transferFrom(msg.sender, address(this), amount), "transferFrom failed");
```

### WR-03: `splitPosition` does not pre-check vault collateral balance — a too-large split surfaces an opaque inner CTF/allowance revert

**File:** `src/PolymarketVault.sol:350-355`

**Issue:** `splitPosition` validates `amount != 0` and the whitelist, then calls `conditionalTokens.splitPosition(...)`, which pulls `amount` collateral via `transferFrom`. If the vault's USDC balance is below `amount`, the failure surfaces as an inner revert from the CTF's `transferFrom` (a non-`PolymarketVault` error), not a purpose-built vault error. This is not a security defect — value cannot leak and the call reverts atomically — but it is an inconsistency with the rest of the contract, which favors dedicated typed errors (`ZeroAmount`, `MarketNotWhitelisted`, `ZeroRecipient`) precisely so callers and monitoring can distinguish failure modes. The trading key gets a confusing error and off-chain tooling cannot cleanly classify "insufficient vault balance" vs. "CTF rejected the call". The invariant handler `CtfHandler.split` works around this by bounding `amountSeed` to the live USDC balance, which means the over-balance path is never fuzzed at all.

**Fix:** Optionally add an explicit balance pre-check with a dedicated error, consistent with the contract's error-design precedent:
```solidity
if (amount > collateral.balanceOf(address(this))) revert InsufficientCollateral();
```
If left as-is, document the intentional reliance on the CTF's inner revert in the `splitPosition` NatSpec.

## Info

### IN-01: `redeemPositions` is whitelist-gated even for the owner — a de-whitelisted resolved market becomes non-redeemable until re-whitelisted

**File:** `src/PolymarketVault.sol:391-397`

**Issue:** `redeemPositions` is documented as an owner fund-recovery action ("redeem IS a recovery action", line 383). But the inline `isConditionWhitelisted` check (line 394) applies to the owner path too. If the owner calls `removeMarket` on a market the vault still holds resolved positions in, the owner can no longer redeem those positions for collateral — `redeemPositions` reverts `MarketNotWhitelisted`. The owner must re-`addMarket` first to recover. This is a recoverable inconvenience, not a fund-loss bug (the owner can re-whitelist, or withdraw the ERC-1155 outcome tokens directly via `withdrawERC1155`), but it contradicts the stated "owner fund recovery must always succeed" principle that motivates the owner being exempt from the pause gate two lines above.

**Fix:** Consider exempting the owner from the whitelist check in `redeemPositions` (the owner is trusted and redeem is value-preserving regardless of whitelist status), or document that the owner must re-whitelist before redeeming a removed market — and note `withdrawERC1155` as the alternative recovery path.

### IN-02: `IConditionalTokens.payoutNumerators` / `payoutDenominator` are declared but never called by the vault

**File:** `src/interfaces/IConditionalTokens.sol:49-53`, `src/PolymarketVault.sol`

**Issue:** The interface declares `payoutNumerators` and `payoutDenominator` as "let the redeem path optionally pre-check resolution state" (interface docstring, lines 9-10). The vault never calls either — `redeemPositions` relies on the CTF's own unresolved-condition revert (vault line 389, mock line 70). The two view declarations are dead surface in the interface as used by this phase. This is not a defect (a thin interface carrying a couple of unused views is cheap and the research doc flags resolution pre-check as an open question), but the interface docstring promises a pre-check the contract does not perform.

**Fix:** Either remove the two unused view declarations until a consumer exists, or update the interface docstring to say the pre-check views are provided for future use / external callers and are not consumed by the current vault.

### IN-03: `WTHD-03` enumeration comment in `VaultAccessControl.t.sol` mis-states the `grep` count for `onlyTradingKey`

**File:** `test/unit/VaultAccessControl.t.sol:255-258`

**Issue:** The comment claims `grep -c 'onlyTradingKey' src/PolymarketVault.sol` returns 5 ("the modifier definition, two NatSpec mentions, and its two applications"). The actual source contains more `onlyTradingKey` occurrences than that accounting: the modifier definition (line 149), the modifier NatSpec block references it, and the term appears in the `splitPosition` and `mergePositions` NatSpec (`@dev` blocks at lines 337 and the `onlyTradingKey` mention) in addition to the two `external onlyTradingKey` applications. The stated count and its itemized breakdown are an unreliable, brittle assertion baked into a comment — it will drift on any NatSpec edit and gives a false sense of an exhaustive guard. The comment is documentation, not an executed assertion, so nothing fails, but a load-bearing "WTHD-03 guard" comment that miscounts undermines its own credibility.

**Fix:** Remove the specific `grep -c` count claim from the comment, or replace it with an actual executed check. Brittle hand-counted greps embedded in comments go stale; if the enumeration must be guarded, assert it in test code.

### IN-04: Invariant suite never exercises `redeemPositions` — value-conservation across the resolve+redeem path is unproven by fuzzing

**File:** `test/invariant/handlers/CtfHandler.sol:80-98`, `test/invariant/CtfValueConservation.invariant.t.sol`

**Issue:** `CtfHandler` exposes only `split` and `merge` as fuzzer-driven actions. `redeemPositions` — the third CTF entrypoint and the one with a resolution dependency and a dual-caller gate — is never driven by the invariant fuzzer. The invariant docstring is accurate that it proves split/merge value conservation, but redeem value conservation (a resolved condition's payout plus burned positions equals the pre-redeem economic value) rests entirely on the two unit tests in `VaultCtfActions.t.sol`. Redeem also has the most arithmetic (`bal * numerator / den` with integer division and potential remainder loss) and would benefit most from fuzzed sequences. This is a test-coverage gap, not a contract defect.

**Fix:** Consider adding a `redeem` handler action (resolve the market once in `setUp`, then let the fuzzer interleave split/merge/redeem) so the invariant covers the resolve+redeem path, including integer-division remainder behavior, across randomized sequences.

---

_Reviewed: 2026-05-23T00:00:00Z_
_Reviewer: Claude (gsd-code-reviewer)_
_Depth: standard_
