---
phase: "04"
plan: V2-RETROFIT-WAVE-B
subsystem: ctf-actions-adapter
tags: [v2-retrofit, ctf-collateral-adapter, pmct, allowances, wthd-03]
dependency-graph:
  requires: [Phase 3 — CTF actions (split/merge/redeem), Wave A — PMCT collateral retrofit]
  provides: [Adapter-routed CTF actions; PMCT-denominated split/merge/redeem]
  affects: [Wave C — Phase 4 V2 retarget (Order struct, OrderHashLib, cancellation surface)]
tech-stack:
  added:
    - ICtfCollateralAdapter interface (narrow split/merge/redeem surface)
  patterns:
    - Adapter routing for legacy-CTF-compatible PMCT split/merge/redeem
    - Dual-allowance reconfiguration (PMCT ERC-20 + CTF ERC-1155) under revoke-then-grant
    - Typed missing-config errors (AdapterNotSet, PmctNotSet reuse)
key-files:
  created:
    - src/interfaces/ICtfCollateralAdapter.sol
    - test/unit/mocks/MockCtfCollateralAdapter.sol
    - .planning/phases/04-eip-1271-clob-order-validation/04-V2-RETROFIT-WAVE-B-SUMMARY.md
  modified:
    - src/PolymarketVault.sol (ctfAdapter storage + setCtfAdapter setter + three entrypoints retargeted; _binaryPartition helper removed as orphaned)
    - test/unit/VaultCtfActions.t.sol (USDC→PMCT, adapter-path assertions, +8 new tests)
    - test/unit/VaultAccessControl.t.sol (adapter wired in setUp; WTHD-03 enumeration extended; +1 trading-key revert assertion; round-trip assertions shifted to PMCT)
    - test/invariant/CtfValueConservation.invariant.t.sol (PMCT-denominated value-conservation; adapter outcome-token surface)
    - test/invariant/handlers/CtfHandler.sol (PMCT funding bound; adapter complete-set bound)
decisions:
  - "Adapter routing follows delta §9.3 Option A — vault holds PMCT, adapter pulls PMCT and ships outcome tokens back to the vault. Option B (direct CTF + USDC.e wrap-on-demand) was rejected because it shifts wrap cost onto every trading-key call and breaks the Wave A 'vault holds PMCT for trading' invariant."
  - "Legacy `conditionalTokens` storage RETAINED — the Gnosis CTF address is unchanged across V1/V2; the adapter is a SECOND integration target alongside the CTF, not a replacement. Phase 3 legacy-config tests (`setConditionalTokens` / `setCollateral` USDC allowance grants) survive unchanged because the storage slots survive."
  - "InsufficientCollateral pre-check on `splitPosition` retargeted from `collateral.balanceOf` to `pmct.balanceOf` — the typed failure mode is preserved (off-chain tooling continues to distinguish 'insufficient vault balance' from an opaque inner adapter `transferFrom` revert), but the asset semantics now match the V2 routing."
  - "`_binaryPartition()` helper removed — orphaned by the entrypoint retarget. The V2 adapter derives the partition internally via `CTFHelpers.partition()` (CtfCollateralAdapter.sol:173,186), so the vault no longer needs the helper. Per surgical-changes discipline: remove only what the change orphaned."
  - "`setCtfAdapter` reverts `PmctNotSet` mirroring `setExchange`'s gate — granting an adapter allowance over `address(0)` PMCT would revert in `forceApprove` anyway; the typed error makes the missing-config root cause explicit."
  - "MockCtfCollateralAdapter collapses the adapter+CTF indirection — it acts as both the adapter (call recorder, PMCT pull/push) and the ERC-1155 issuer (mint/burn outcome tokens). The vault doesn't observe the adapter vs CTF boundary on the receiver path; the real CTF approval to the adapter is exercised by the orchestrator's Polygon-fork integration suite (Wave C)."
  - "`redeemPositions` retargeting takes no `amount` upstream — the adapter reads the vault's outcome-token balance at call time (CtfCollateralAdapter.sol:117-138). This matches the Phase 3 semantic of 'redeem the vault's entire resolved balance' so the vault-level signature is unchanged."
metrics:
  duration: "~25 min"
  completed_date: 2026-05-23
  commits: 6
  tasks: 6
  tests_added: 8 (4 new V2-config tests + 3 new AdapterNotSet revert tests in VaultCtfActions + 1 new setCtfAdapter trading-key revert in VaultAccessControl)
  total_test_count: 130 (up from 122 after Wave A)
---

# Phase 4 V2 Retrofit — Wave B: Phase 3 CTF Adapter Retrofit — Summary

## One-Liner

Vault's three Phase 3 CTF entrypoints (split / merge / redeem) now route through Polymarket V2's `CtfCollateralAdapter` (0xADa1…9718), so a PMCT-custodying vault still splits/merges/redeems standard Gnosis CTF outcome tokens.

## Background

This is the second of three sequential waves retrofitting Phase 4 (and its Phase 1 / Phase 3 dependencies) to Polymarket V2:

- **Wave A** (landed 2026-05-23) — Phase 1 collateral retrofit: PMCT custody + wrap/unwrap entrypoints + Exchange-side PMCT allowance.
- **Wave B (this dispatch)** — Phase 3 CTF actions retrofit: split / merge / redeem routed through `CtfCollateralAdapter` per delta §9.3 Option A.
- **Wave C (next)** — Phase 4 V2 retarget: Order struct (12→11 fields), `OrderHashLib` version "1"→"2", cancellation→pauseUser, fork parity test against V2.

The authoritative blueprint is `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md`. Wave B consumed §6.3 (CTF Adapter allowance shape) and §9.3 (Phase 3 retarget choice).

## What Landed

### Production code

**`src/interfaces/ICtfCollateralAdapter.sol` (new):**

A narrow typed interface with exactly three external functions — `splitPosition`, `mergePositions`, `redeemPositions` — signatures verbatim from V2 source (`/tmp/poly-research/ctf-exchange-v2/src/adapters/CtfCollateralAdapter.sol:61-139`). Each function carries a one-line `Source: CtfCollateralAdapter.sol:<line>` citation per the dispatch's requirement. The `(address, bytes32)` head args and the `uint256[] calldata` partition are interface-compatibility shims that the adapter ignores internally (the adapter uses its own immutable `USDCE` and `bytes32(0)` parent-collection + a fixed binary `[1,2]` partition); callers pass `address(0)` / `bytes32(0)` / empty array. The pause flag, `ADMIN_ROLE` mutators, and inherited `ERC1155TokenReceiver` surfaces are intentionally omitted — the vault never administers the adapter.

**`src/PolymarketVault.sol` changes:**

- New storage slot `address public ctfAdapter;`.
- New owner-only mutator `setCtfAdapter(address newAdapter)`:
  - Reverts `PmctNotSet` when called before PMCT is configured (mirrors `setExchange`'s gate).
  - Revoke-then-grant on TWO allowances: PMCT ERC-20 `forceApprove(adapter, 0)` then `forceApprove(adapter, max)`, AND CTF ERC-1155 `setApprovalForAll(adapter, false)` then `setApprovalForAll(adapter, true)`.
  - Both grants are deferred (legacy `conditionalTokens` not configured ⇒ CTF approval skipped) — same precedent as `setExchange`'s deferral against unset `conditionalTokens`.
- New error `AdapterNotSet`, new event `CtfAdapterSet(prev, curr)`.
- Three entrypoint retargets (`splitPosition`, `mergePositions`, `redeemPositions`):
  - All three now call `ICtfCollateralAdapter(ctfAdapter).<fn>(address(0), bytes32(0), conditionId, new uint256[](0), amount)` (`redeemPositions` drops the amount arg per the adapter's upstream signature).
  - Each reverts `AdapterNotSet` when `ctfAdapter == address(0)`.
  - `splitPosition`'s `InsufficientCollateral` pre-check retargeted from `collateral.balanceOf` to `pmct.balanceOf`.
  - Whitelist enforcement (`isConditionWhitelisted`) and trading-key vs owner gating PRESERVED unchanged on all three.
- `_binaryPartition()` helper removed — orphaned by the entrypoint retarget; the adapter handles the partition internally. Per surgical-changes discipline.

### Allowance inventory after Wave B

| Spender | Token | Source | Wave |
|---------|-------|--------|------|
| V2 Exchange | PMCT | `setExchange` | A |
| V2 Exchange | Gnosis CTF (ERC-1155) | `setExchange` | A (pre-existing) |
| Gnosis CTF | USDC underlying | `setConditionalTokens` / `setCollateral` | pre-A (retained) |
| CollateralOnramp | USDC underlying | `setCollateralOnramp` | A |
| CollateralOfframp | PMCT | `setCollateralOfframp` | A |
| **CtfCollateralAdapter** | **PMCT** | **`setCtfAdapter`** | **B (NEW)** |
| **CtfCollateralAdapter** | **Gnosis CTF (ERC-1155)** | **`setCtfAdapter`** | **B (NEW)** |

Wave B adds two allowances; the vault now grants seven spenders (six contracts; the Exchange spans two tokens, the adapter spans two tokens). All seven are owner-set; none is trading-key-callable. Revoke-then-grant on PMCT + CTF on reconfigure.

### Tests

- **New mock** `test/unit/mocks/MockCtfCollateralAdapter.sol`:
  - Call recorder + minimal token-movement fixture. Records `(sender, conditionId, amount)` per call and pulls PMCT on split, mints both outcome tokens to the caller via its own ERC-1155 surface, burns on merge / redeem with `resolve(conditionId, numerators, denominator)` test helper.
  - Mirrors `MockConditionalTokens._positionId` byte-for-byte (`keccak256(abi.encode(conditionId, indexSet))`) so test fixtures that derive position ids inline keep working unchanged.
  - The adapter mock collapses the adapter+CTF indirection. The real V2 adapter unwraps PMCT → USDC.e and calls the legacy CTF; the mock just acts as both at once. The CTF→adapter ERC-1155 approval is therefore not exercised on the mocked path — that's exercised by the orchestrator's Polygon-fork integration suite (Wave C).

- **Updated** `test/unit/VaultCtfActions.t.sol`:
  - All balance assertions retargeted from USDC to PMCT for the adapter-path tests.
  - Outcome-token balance assertions move from `ctf.balanceOf(...)` to `adapter.balanceOf(...)`.
  - setUp now configures the legacy USDC/CTF AND the new V2 (PMCT + adapter).
  - **+4 new tests** for `setCtfAdapter` (allowance grant happy path; revoke-then-grant on reconfigure; `PmctNotSet` revert; event emit; non-owner reverts).
  - **+3 new tests** for `AdapterNotSet` reverts (one per CTF entrypoint).
  - Legacy `setConditionalTokens` / `setCollateral` allowance tests RETAINED unchanged — they exercise storage and allowance state, not the actual CTF actions path.
  - Suite goes from 19 → 27 tests (+8 net).

- **Updated** `test/unit/VaultAccessControl.t.sol`:
  - `MockCtfCollateralAdapter` instance + `setCtfAdapter` wiring in setUp.
  - `test_NoTradingKeyEntrypoint`'s split/merge round-trip switched from USDC balance assertions to PMCT balance assertions; USDC balance is also asserted unchanged across the round trip (V2 adapter's USDC.e wrap/unwrap is its internal concern).
  - Outcome-token balance assertions move from `conditionalTokens` mock to the adapter mock.
  - WTHD-03 enumeration table extended with the `setCtfAdapter` row (`onlyOwner`).
  - **+1 new trading-key revert assertion**: `setCtfAdapter(attacker)` reverts `OwnableUnauthorizedAccount` for the trading key.
  - New Wave B commentary paragraph in the WTHD-03 enumeration explaining the chosen-adapter-allowance-hijack threat and the revoke-then-grant mitigation.

- **Updated** `test/invariant/CtfValueConservation.invariant.t.sol` + `test/invariant/handlers/CtfHandler.sol`:
  - Value-conservation measure shifts from `USDC + completeSets` to `PMCT + completeSets`. The conservation property is unchanged structurally because the adapter mock pulls PMCT 1:1 against minted complete sets and the inverse on merge.
  - Outcome-token balance reads move to the adapter mock; handler binds split amount against PMCT balance, merge amount against the adapter's complete-set count.
  - 256 × 64 fuzz sequences now exercise the adapter path with ZERO reverts (vs. ~half-reverted on the pre-Wave-B intermediate state when calls hit `AdapterNotSet`).

## What Did NOT Change (scope discipline)

- The V1 `Order` struct (12 fields) in `src/libraries/OrderStructs.sol` — Wave C.
- The V1 `OrderHashLib` version "1" and 12-field struct hash — Wave C.
- `IExchange` interface (cancelOrders / incrementNonce surface) — Wave C.
- `isValidSignature` 9-step flow including the Step 7 fee-cap check — Wave C will remove the fee-cap step and update Step 2's hash recomputation.
- `cancelOrders` / `incrementNonce` passthroughs — Wave C will replace with `pauseUser` / `unpauseUser`.
- The fork integration test `test/integration/OrderHashParity.t.sol` — Wave C.
- The legacy `conditionalTokens` storage slot and `setConditionalTokens` / `setCollateral` setters — retained because the Gnosis CTF address is unchanged across V1/V2 and the storage backward-compatibility supports the existing test fixtures.
- `MockConditionalTokens` — retained, still referenced by `VaultCtfActions.t.sol`'s legacy-config tests and by `VaultAccessControl.t.sol`'s setUp.
- The trading-key vs owner gating model on the three CTF entrypoints — bytes-for-bytes the same; only the integration target moved.

These items remain in their pre-Wave-B shape on purpose. The intermediate state is consistent and the full test suite is green.

## Deviations from Plan

### Auto-fixed Issues

- **[Rule 3 — Blocking issue] Orphaned `_binaryPartition()` helper removed inline.**
  - **Found during:** post-retarget compile (Commit 3).
  - **Issue:** The vault's `_binaryPartition()` helper became orphaned after the three CTF entrypoints stopped passing a partition to the adapter (the adapter derives the partition internally via `CTFHelpers.partition()`). Per the project's surgical-changes discipline rule "remove only the imports/symbols your own change orphaned" — the retarget orphaned it, so it was removed in the same commit.
  - **Fix:** Deleted `_binaryPartition()` from `PolymarketVault.sol`. Updated the comment in `ICtfCollateralAdapter.sol` that referenced the now-removed helper.
  - **Files modified:** `src/PolymarketVault.sol`, `src/interfaces/ICtfCollateralAdapter.sol`.
  - **Commit:** `46a4c5e` (bundled with the entrypoint retarget per surgical-changes discipline — the deletion is the direct consequence of the production change in the same commit).

- **[Rule 1 — Bug] `splitPosition`'s `InsufficientCollateral` pre-check was reading the wrong token.**
  - **Found during:** the retarget itself.
  - **Issue:** The Phase 3 pre-check guarded `amount > collateral.balanceOf(address(this))`. Under V2 routing the adapter pulls PMCT — not the legacy `collateral` underlying — so the wrong token's balance was being checked. A vault with PMCT but no USDC.e would have surfaced an opaque inner adapter revert instead of the typed `InsufficientCollateral` error that off-chain tooling depends on.
  - **Fix:** Retargeted the pre-check to `amount > IERC20(pmct).balanceOf(address(this))`.
  - **Files modified:** `src/PolymarketVault.sol`.
  - **Commit:** `46a4c5e` (bundled with the entrypoint retarget).

### Architectural decisions

None requiring user input — Wave B's scope was fully specified in the dispatch and the V2 adapter source confirmed Option A's signature shape verbatim. No discrepancy between the delta's claimed adapter signature and the on-disk V2 source.

## Authentication Gates

None.

## Known Stubs

None. Every `setCtfAdapter`/entrypoint code path is wired through to a real (mock-backed) effect and asserted in tests. The mock collapses the adapter+CTF indirection — that's a deliberate simplification for offline tests, not a stub.

## What's Next

**Wave C (next dispatch)** — Phase 4 V2 retarget per §1–5, §7, §9.4, §12, §13 of `04-V2-DELTA.md`:
- Order struct (12→11 fields): drop `taker` / `expiration` / `nonce` / `feeRateBps`; add `timestamp` / `metadata` / `builder`.
- `OrderHashLib.VERSION_HASH` "1"→"2"; `_structHash` field set re-laid.
- `IExchange` cancel/nonce → pause/unpause.
- `PolymarketVault::cancelOrders` / `incrementNonce` → `pauseUserOnExchange` / `unpauseUserOnExchange`.
- `isValidSignature` Step 7 (fee cap) removed; `maxFeeRateBps` / `setMaxFeeRateBps` / `FeeCapExceedsExchangeMax` deleted.
- `OrderHashParity.t.sol` flipped to `0xE111…996B` and the V2 order fixture.
- All V1 source citations updated to V2 paths.
- ROADMAP.md / REQUIREMENTS.md updated (Wave C's responsibility).

## Threat Flags

| Flag | File | Description |
|------|------|-------------|
| threat_flag: new-trust-boundary | src/PolymarketVault.sol | The vault now has outbound max allowances to ONE new ERC-20 spender (`CtfCollateralAdapter`) and ONE new ERC-1155 approval-for-all (the legacy Gnosis CTF authorizing the adapter to pull outcome tokens). Both are owner-set via `setCtfAdapter`; the trading key has zero callable path to the setter. The risk surface is the same shape as the `setExchange` allowance — a compromised owner could redirect the adapter to a malicious contract that drains PMCT or burns outcome tokens. Mitigations: (a) revoke-then-grant on reconfigure (old adapter's allowances cleared first); (b) the adapter address is owner-set (withdrawal-key authority); (c) the three CTF entrypoints themselves stay whitelist-gated, so a hostile adapter can only operate on a market the owner has whitelisted. |
| threat_flag: deferred-fork-validation | test/unit/mocks/MockCtfCollateralAdapter.sol | The mock collapses the adapter+CTF indirection — it acts as both the adapter and the ERC-1155 outcome-token issuer at once. This means the offline test suite does NOT exercise the vault's CTF ERC-1155 `setApprovalForAll(adapter, true)` allowance (the mock burns the vault's outcome tokens directly rather than pulling them via `safeBatchTransferFrom`). The real `safeBatchTransferFrom` pull from the adapter against the legacy CTF is exercised only by the orchestrator's Polygon-fork integration suite. Flag for Wave C / Phase 7 fork validation: assert that on a real fork the adapter's `safeBatchTransferFrom` succeeds against the vault's CTF approval (the setApprovalForAll path is the structurally load-bearing allowance for merge / redeem). |

## Verification

- `forge build` clean (zero warnings).
- `forge test` (default profile): **130/130 tests pass** (up from 122; net +8 = 4 setCtfAdapter config + 3 AdapterNotSet revert + 1 setCtfAdapter trading-key revert).
- Invariant suite: 256 runs × 64 calls each, ZERO reverts — adapter path exercised in real fuzz, value conservation holds across every sequence.
- Fork tests intentionally NOT run — orchestrator-only per CLAUDE.md.

## Self-Check: PASSED

**Files (all paths exist):**
- `src/interfaces/ICtfCollateralAdapter.sol` — FOUND
- `test/unit/mocks/MockCtfCollateralAdapter.sol` — FOUND
- `.planning/phases/04-eip-1271-clob-order-validation/04-V2-RETROFIT-WAVE-B-SUMMARY.md` — FOUND (this file)
- `src/PolymarketVault.sol` — modified
- `test/unit/VaultCtfActions.t.sol` — modified
- `test/unit/VaultAccessControl.t.sol` — modified
- `test/invariant/CtfValueConservation.invariant.t.sol` — modified
- `test/invariant/handlers/CtfHandler.sol` — modified

**Commits (all hashes present in `git log`):**
- `7fa6dbb` — feat(v2-retrofit-B): add ICtfCollateralAdapter interface — FOUND
- `ff651c9` — feat(v2-retrofit-B): add ctfAdapter storage + setCtfAdapter to PolymarketVault — FOUND
- `46a4c5e` — feat(v2-retrofit-B): route splitPosition/mergePositions/redeemPositions through adapter — FOUND
- `a2eee8e` — test(v2-retrofit-B): MockCtfCollateralAdapter + update Phase 3 CTF tests for adapter path — FOUND
- `1773efb` — test(v2-retrofit-B): extend WTHD-03 with setCtfAdapter mutator — FOUND
