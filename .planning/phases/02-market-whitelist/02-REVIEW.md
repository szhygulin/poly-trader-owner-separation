---
phase: 02-market-whitelist
reviewed: 2026-05-23T00:00:00Z
depth: standard
files_reviewed: 5
files_reviewed_list:
  - src/PolymarketVault.sol
  - test/unit/VaultWhitelist.t.sol
  - test/unit/VaultAccessControl.t.sol
  - test/invariant/WhitelistInvariant.t.sol
  - test/invariant/handlers/WhitelistHandler.sol
findings:
  critical: 0
  warning: 2
  info: 3
  total: 5
status: issues_found
---

# Phase 2: Code Review Report

**Reviewed:** 2026-05-23T00:00:00Z
**Depth:** standard
**Files Reviewed:** 5
**Status:** issues_found

## Summary

Phase 2 adds an owner-governed market whitelist to the funds-custody contract
`src/PolymarketVault.sol`: a `Market` struct, the `markets` forward mapping, the
`tokenToCondition` reverse index, `addMarket`, `removeMarket`, and three query
helpers (`isConditionWhitelisted`, `isTokenWhitelisted`, `marketOf`).

The core whitelist logic is correct. Specifically, the review confirmed:

- **`removeMarket` clears every handle and is ordering-safe.** The `Market`
  record is copied to a `memory` local (`PolymarketVault.sol:237`) *before* any
  `delete`, so both `tokenToCondition` reverse-index entries are cleared from the
  memory copy (`:240-241`) before the forward `markets` record is deleted
  (`:242`). There is no orphaned reverse-index entry — Pitfall 1 is correctly
  avoided.
- **`addMarket` rejection set is complete and correctly ordered**
  (`PolymarketVault.sol:204-210`): zero `conditionId`, zero token id (checked
  independently for both slots), identical YES/NO token ids, duplicate market,
  and cross-condition token-id collision. State writes (`:212-214`) occur only
  after every rejection.
- **Access control is strict.** Both `addMarket` and `removeMarket` are
  `onlyOwner`; there is no trading-key path and no generic-call surface. The
  trading key is structurally a non-owner.
- **Whitelist functions are NOT `paused`-gated** — correct, they are owner
  configuration, not trading-key actions (consistent with the `setTradingKey` /
  `pause` admin precedent and 02-RESEARCH.md §Resolved Question 5).
- **No storage-collision or mapping-key defect.** `bytes32`-keyed forward map and
  `uint256`-keyed reverse map are independent; the zero key can never be
  populated because `addMarket` rejects a zero `conditionId`.
- **Events are correct.** `MarketWhitelisted` / `MarketRemoved` carry an indexed
  `conditionId` and the expected payload; `removeMarket` reverts before emitting
  when the market is absent, so no misleading event fires (Pitfall 4 avoided).

No Critical findings. Two Warnings concern test-suite rigor (the invariant
suite's robustness and a missing direct removal-event-suppression assertion),
not contract correctness. Three Info items are minor quality observations.

## Warnings

### WR-01: WhitelistHandler non-owner derivation is fragile and can silently degrade the T2 invariant

**File:** `test/invariant/handlers/WhitelistHandler.sol:40-45`

**Issue:** `_nonOwnerCaller` derives a fuzzed caller as
`address(uint160(uint256(keccak256(abi.encode(seed))) | 1))` — the `| 1`
guarantees a non-zero, odd address. The follow-up guard
`if (caller == owner) caller = address(uint160(uint256(uint160(caller)) ^ 1))`
is intended to force the caller off the owner address. This works only by
accident of bit parity:

- `caller` is always odd (low bit set by `| 1`).
- If `owner` (a `makeAddr` output) happens to be even, `caller == owner` is
  *never* true, so the corrective branch is dead code — harmless here, but the
  reader cannot tell that without re-deriving the parity argument.
- If `owner` is odd, the single collision case is repaired by `^ 1`
  (producing `owner - 1`).

The deeper problem: the invariant's entire value depends on every handler call
being a genuine non-owner call. If a future refactor drops the `| 1` (e.g. to
widen the fuzzed address space), the collision-repair `^ 1` no longer reliably
moves off `owner` for an even-`owner` seed that hashes to `owner` exactly, and a
fuzzed *owner* call to `addMarket`/`removeMarket` would succeed — silently
turning the "no non-owner sequence mutates the whitelist" invariant into a
tautology that can never fail. The handler also swallows every revert in a bare
`catch {}` (`:55-57`, `:68-70`), so a handler call that unexpectedly *succeeds*
produces no signal except via the two invariant assertions — and those only
cover `SEED_*` and `ABSENT_*`, not an arbitrary fuzzed market.

**Fix:** Make the non-owner guarantee explicit and unconditional rather than
parity-dependent, and assert it:

```solidity
function _nonOwnerCaller(address seed) internal view returns (address caller) {
    caller = address(uint160(uint256(keccak256(abi.encode(seed)))));
    if (caller == owner || caller == address(0)) {
        // Deterministically move off both forbidden addresses.
        caller = address(uint160(uint256(uint160(caller)) + 1));
        if (caller == owner) caller = address(uint160(uint256(uint160(caller)) + 1));
    }
    assert(caller != owner && caller != address(0));
}
```

Additionally, in `tryAddMarket` / `tryRemoveMarket`, replace the bare `try {}` body
with an explicit failure on success — e.g. `revert("non-owner addMarket
succeeded")` inside the `try` block — so an unexpectedly successful non-owner
call fails the run loudly instead of relying solely on the two narrow invariant
assertions.

### WR-02: removeMarket event-suppression on absent market is not directly asserted

**File:** `test/unit/VaultWhitelist.t.sol:175-179`

**Issue:** `test_RemoveMarket_NotWhitelistedReverts` asserts that
`removeMarket` on a never-added `conditionId` reverts `MarketNotWhitelisted`.
The function's own NatSpec and 02-RESEARCH.md Pitfall 4 specifically call out
that the rejection exists so that **no misleading `MarketRemoved` event** is
emitted for a market that was never whitelisted. The test only proves the
revert; it does not directly prove the event was suppressed. A revert does
implicitly roll back any emitted event, so the contract behavior is correct —
but the test as written would still pass against a hypothetical implementation
that emitted `MarketRemoved` *before* the revert check, which is the exact
regression Pitfall 4 warns about. The guard against that ordering bug is left to
code review rather than the test suite.

**Fix:** Add an explicit no-event assertion to the not-whitelisted path, e.g.
record logs and assert none match `MarketRemoved`, or use
`vm.recordLogs()` / `vm.getRecordedLogs()` and assert the array is empty:

```solidity
function test_RemoveMarket_NotWhitelistedEmitsNoEvent() public {
    vm.recordLogs();
    vm.prank(owner);
    vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
    vault.removeMarket(CONDITION_A);
    assertEq(vm.getRecordedLogs().length, 0, "MarketRemoved emitted for a never-whitelisted market");
}
```

## Info

### IN-01: TokenAlreadyMapped error cannot distinguish which token collided

**File:** `src/PolymarketVault.sol:208-210`

**Issue:** The collision check ORs both token-id lookups into a single
`revert TokenAlreadyMapped()`:
`if (tokenToCondition[yesTokenId] != bytes32(0) || tokenToCondition[noTokenId] != bytes32(0))`.
When the owner hits this revert during operations they cannot tell whether the
YES id or the NO id was the colliding one without manually re-querying
`marketOf` on each. For an owner-facing config function this is a minor
operability cost.

**Fix:** Optional — split into two checks for a more precise diagnostic, or pass
the offending token id as an error argument:

```solidity
error TokenAlreadyMapped(uint256 tokenId);
...
if (tokenToCondition[yesTokenId] != bytes32(0)) revert TokenAlreadyMapped(yesTokenId);
if (tokenToCondition[noTokenId] != bytes32(0)) revert TokenAlreadyMapped(noTokenId);
```

Note: the test `test_AddMarket_TokenCollisionReverts`
(`VaultWhitelist.t.sol:118-126`) only exercises the YES-slot collision. If the
two-check split is adopted, add a NO-slot collision case as well.

### IN-02: Public `markets` mapping exposes a tuple getter that duplicates the typed query helpers

**File:** `src/PolymarketVault.sol:53`

**Issue:** `mapping(bytes32 => Market) public markets` auto-generates a getter
returning `(uint256 yesTokenId, uint256 noTokenId)`. This is a second, untyped
way to read whitelist state alongside the purpose-built `isConditionWhitelisted`
/ `marketOf` helpers. It is harmless (read-only, no mutation surface) and the
reverse-index map `tokenToCondition` is likewise `public`. Worth noting only
because downstream phases now have two read paths for the same state; if Phase 3
trading paths inconsistently use the raw getter vs. the helper, a future
refactor of the "present" encoding (currently `yesTokenId != 0`) would have to
update both. Consider documenting in the contract that `isConditionWhitelisted`
is the canonical presence check.

**Fix:** No code change required. Optionally add one line to the `markets`
NatSpec stating that `isConditionWhitelisted` is the canonical presence query so
later phases do not hand-roll the `yesTokenId != 0` check.

### IN-03: WhitelistHandler swallows all reverts in bare catch blocks

**File:** `test/invariant/handlers/WhitelistHandler.sol:55-57`, `:68-70`

**Issue:** Both `try` blocks use a bare `catch {}` that discards the revert
reason. With `fail_on_revert = false` in `foundry.toml` this is functionally
fine for the run, but it means the suite cannot distinguish "reverted at the
`onlyOwner` gate" (expected) from "reverted for an unrelated reason such as a
zero conditionId" (a fuzzed input that never reached the access-control check at
all). The invariant still holds either way, but a large fraction of fuzzed
sequences may be reverting *before* the `onlyOwner` gate, weakening the effective
coverage of the T2 property the suite claims to prove.

**Fix:** Optional — catch the typed error and assert it is
`OwnableUnauthorizedAccount`, so the handler records that the access-control
gate (not an input-validation reject) is what stopped the call:

```solidity
catch (bytes memory reason) {
    bytes4 sel = bytes4(reason);
    // Expected: OwnableUnauthorizedAccount. Any other selector means the call
    // never reached the onlyOwner gate — log/track it to gauge real coverage.
}
```

---

_Reviewed: 2026-05-23T00:00:00Z_
_Reviewer: Claude (gsd-code-reviewer)_
_Depth: standard_
