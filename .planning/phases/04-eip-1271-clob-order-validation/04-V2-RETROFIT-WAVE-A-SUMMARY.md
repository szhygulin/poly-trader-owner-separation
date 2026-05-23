---
phase: "04"
plan: V2-RETROFIT-WAVE-A
subsystem: collateral-model
tags: [v2-retrofit, pmct, collateral-onramp, collateral-offramp, allowances, wthd-03]
dependency-graph:
  requires: [Phase 1 — vault skeleton + custody, Phase 4 Plans 01/02/03 — V1 EIP-1271 surface]
  provides: [PMCT custody + wrap/unwrap surface; V2 Exchange-side PMCT allowance]
  affects: [Wave B — Phase 3 CTF adapter retrofit, Wave C — Phase 4 V2 retarget]
tech-stack:
  added:
    - ICollateralOnramp interface (narrow wrap surface)
    - ICollateralOfframp interface (narrow unwrap surface)
  patterns:
    - Revoke-then-grant allowance reconfiguration (mirrors setExchange precedent)
    - Owner-only custody-decision entrypoints (wrap/unwrap)
    - Typed missing-config errors (PmctNotSet, CollateralOnrampNotSet, CollateralOfframpNotSet, CollateralNotSet)
key-files:
  created:
    - src/interfaces/ICollateralOnramp.sol
    - src/interfaces/ICollateralOfframp.sol
    - test/unit/mocks/MockOnramp.sol
    - test/unit/mocks/MockOfframp.sol
    - test/unit/VaultCollateralModel.t.sol
    - .planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md (committed from untracked)
    - .planning/phases/04-eip-1271-clob-order-validation/04-V2-RETROFIT-WAVE-A-SUMMARY.md
  modified:
    - src/PolymarketVault.sol (PMCT/Onramp/Offramp storage + setters + wrap/unwrap + setExchange retarget)
    - test/unit/VaultExchangeConfig.t.sol (PMCT-aware setup; allowance assertions retargeted to PMCT; new PmctNotSet revert test)
    - test/unit/VaultEip1271.t.sol (setPmct in setUp)
    - test/unit/VaultCancellation.t.sol (setPmct in setUp)
    - test/unit/VaultAccessControl.t.sol (setPmct in setUp; WTHD-03 enumeration extended with 5 new mutators; 5 new trading-key revert assertions)
    - CLAUDE.md (V2 PMCT constraint line; reference-source block restructured to call out ctf-exchange-v2/)
decisions:
  - "Wave A scope is intentionally limited to the Phase 1 collateral retrofit — no Order struct, OrderHashLib, IExchange, or signature-flow changes. Those are Wave C."
  - "wrapCollateral / unwrapCollateral are owner-only, NOT trading-key-callable. Form conversion (USDC.e <-> PMCT) is a custody decision; trading-key gating would break the structural withdrawal-key-only-can-move-value guarantee."
  - "setExchange now reverts PmctNotSet if PMCT is not configured. Fail-fast over forceApprove(0) revert with an unhelpful message."
  - "The `collateral` storage slot is RETAINED with its meaning sharpened to 'the underlying USDC variant the vault wraps to / unwraps from' — not deleted. Preserves backward-compatibility with Phase 1 / Phase 3 tests that pre-date the V2 retrofit (e.g., the existing setConditionalTokens / setCollateral allowance grant to the Gnosis CTF still works for Phase 3's direct-CTF entrypoints until Wave B routes them through CtfCollateralAdapter)."
  - "MockOnramp / MockOfframp are pure call-recorders, not balance-moving mocks. The real wrap arithmetic is exercised by the orchestrator's Polygon-fork integration suite (Wave C)."
metrics:
  duration: "~30 min"
  completed_date: 2026-05-23
  commits: 7
  tasks: 7
  tests_added: 26 (25 new VaultCollateralModel + 1 new setExchange revert test in VaultExchangeConfig)
  total_test_count: 122 (up from 96)
---

# Phase 4 V2 Retrofit — Wave A: Phase 1 Collateral Model Retrofit — Summary

## One-Liner

Vault now custodies and approves V2 trading collateral (PMCT) — USDC.e is the wrap input — via owner-only `wrap`/`unwrap` entrypoints into Polymarket's V2 `CollateralOnramp` / `CollateralOfframp`.

## Background

Phase 4 (Plans 01–03) shipped against the archived V1 Exchange at `0x4bFb…982E`, which does not expose `POLY_1271`. The user confirmed a full V2 retrofit across Phases 1+3+4 against V2 mainnet `0xE111…996B`. The retrofit is split into three sequential waves so the test suite stays green and reviewable at each step:

- **Wave A (this dispatch)** — Phase 1's USDC→PMCT custody switch. The vault now holds PMCT for trading; USDC.e becomes the underlying that wraps into PMCT.
- **Wave B (next)** — Phase 3's CTF actions retargeted through `CtfCollateralAdapter` at `0xADa1…9718`.
- **Wave C (last)** — Phase 4's full V2 retarget: Order struct (12→11 fields), `OrderHashLib` version "1"→"2", cancellation→pauseUser, fork parity test against V2.

The authoritative blueprint is `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md` (now committed). Wave A consumed §6 (Wrapped collateral layer) and §9.1 (Phase 1 impact).

## What Landed

### Production code

**`src/PolymarketVault.sol` changes:**

- Three new storage slots:
  - `address public pmct;` — the V2 trading collateral (PMCT proxy).
  - `address public collateralOnramp;` — the V2 onramp the vault wraps USDC.e through.
  - `address public collateralOfframp;` — the V2 offramp the vault unwraps PMCT through.
- The existing `collateral` storage slot survives unchanged structurally; its semantic meaning is sharpened to "the underlying USDC variant" (USDC.e canonical for Polymarket binary markets) so Phase 1 / Phase 3 tests that use it for the Gnosis CTF allowance grant continue to work.
- Five new owner-only mutators:
  - `setPmct(address)` — storage-only update.
  - `setCollateralOnramp(address)` — revoke-then-grant allowance pattern on the underlying.
  - `setCollateralOfframp(address)` — revoke-then-grant allowance pattern on PMCT.
  - `wrapCollateral(uint256 amount)` — calls `ICollateralOnramp(onramp).wrap(collateral, address(this), amount)`. Owner-only because asset-form conversion is a custody decision, not a trading decision. `nonReentrant` defence-in-depth.
  - `unwrapCollateral(uint256 amount)` — symmetric.
- `setExchange` retargeted: the max allowance now lives on PMCT, not the underlying. The function reverts `PmctNotSet` if PMCT is not configured. CTF ERC-1155 `setApprovalForAll` path unchanged.
- Four new typed errors: `PmctNotSet`, `CollateralOnrampNotSet`, `CollateralOfframpNotSet`, `CollateralNotSet`.
- Five new events: `PmctSet`, `CollateralOnrampSet`, `CollateralOfframpSet`, `CollateralWrapped`, `CollateralUnwrapped`.

**New interfaces (`src/interfaces/`):**

- `ICollateralOnramp` — `wrap(address inputToken, address recipient, uint256 amount)`.
- `ICollateralOfframp` — `unwrap(address outputToken, address recipient, uint256 amount)`.

Both are narrow surfaces verified byte-for-byte against `/tmp/poly-research/ctf-exchange-v2/src/collateral/CollateralOnramp.sol:50` and `CollateralOfframp.sol:50`.

### Tests

- **New suite** `test/unit/VaultCollateralModel.t.sol` — 25 unit tests covering setPmct, setExchange-vs-PMCT interaction, setCollateralOnramp/setCollateralOfframp (access control, event, allowance grant, deferred-grant, reconfig revoke-then-grant), and wrapCollateral/unwrapCollateral (owner-only gate, exact-parameter forwarding, event, typed missing-config reverts).
- **New mocks** `MockOnramp.sol`, `MockOfframp.sol` — call-recording fixtures (no ERC20 movement) mirroring `MockExchange`'s pattern.
- **Updated tests** for the existing four files (`VaultExchangeConfig.t.sol`, `VaultEip1271.t.sol`, `VaultCancellation.t.sol`, `VaultAccessControl.t.sol`) — setUp now mints a PMCT mock and calls `setPmct` before `setExchange`; allowance assertions retargeted from USDC to PMCT where relevant; one test (`VaultExchangeConfig::test_SetExchange_DeferredGrantWhenCollateralUnset`) repurposed into `test_SetExchange_DeferredGrantWhenCtfUnset` since the PMCT-deferral path no longer exists, and a new `test_SetExchange_RevertsWhenPmctUnset` exercises the new revert.
- **WTHD-03 enumeration** in `VaultAccessControl.t.sol`: 5 new rows for the new mutators in the inline table, a new V2-retrofit commentary paragraph, and 5 new revert assertions inside `test_NoTradingKeyEntrypoint`.

### Allowance inventory after Wave A

| Spender | Token | Source |
|---------|-------|--------|
| V2 Exchange | PMCT | `setExchange` |
| V2 Exchange | Gnosis CTF (ERC-1155) | `setExchange` (unchanged) |
| Gnosis CTF | USDC underlying | `setConditionalTokens` / `setCollateral` (unchanged) |
| CollateralOnramp | USDC underlying | `setCollateralOnramp` |
| CollateralOfframp | PMCT | `setCollateralOfframp` |

(Wave B will add: PMCT → CtfCollateralAdapter, CTF → CtfCollateralAdapter.)

## What Did NOT Change (scope discipline)

- The V1 `Order` struct (12 fields) in `src/libraries/OrderStructs.sol` — Wave C.
- The V1 `OrderHashLib` version "1" and 12-field struct hash — Wave C.
- `IExchange` interface (cancelOrders / incrementNonce surface) — Wave C.
- `isValidSignature` 9-step flow — Wave C will remove the Step 7 fee-cap check and update Step 2's hash recomputation.
- `cancelOrders` / `incrementNonce` passthroughs — Wave C will replace with `pauseUser` / `unpauseUser`.
- The fork integration test `test/integration/OrderHashParity.t.sol` — Wave C will flip the address constant and the order fixture.
- The Polymarket V1 source citations throughout the codebase — Wave C cleanup.
- `04-VALIDATION.md` — Wave C will record the V2 retarget validation evidence.

These items remain in their V1 shape on purpose. The intermediate state is consistent: Phase 1 tests pass, Phase 3 tests pass, Phase 4 tests pass — all against the V1 Exchange surface for now, with the vault's V2 collateral substrate (PMCT) in place underneath. Wave C will flip the Order/hash/cancellation surface in a single wave.

## Deviations from Plan

### Auto-fixed Issues

None — the dispatch's commit cadence was illustrative, so I collapsed suggested commits 2 (storage) and 4 (wrap/unwrap entrypoints) into a single commit (`14a9e48`) and added two unforeseen-but-required follow-on commits:

- **[Rule 3 — Blocking issue] Test fixups bundled into commit 3**
  - **Found during:** running `forge test` after retargeting `setExchange` to require PMCT.
  - **Issue:** Four existing test files (`VaultExchangeConfig.t.sol`, `VaultEip1271.t.sol`, `VaultCancellation.t.sol`, `VaultAccessControl.t.sol`) call `setExchange` after only configuring `collateral` — they now revert `PmctNotSet`.
  - **Fix:** Updated their setUp blocks to mint a PMCT mock and call `setPmct(address(pmct))` before `setExchange(...)`. Allowance assertions in `VaultExchangeConfig.t.sol` retargeted from `usdc.allowance(...)` to `pmct.allowance(...)`. Replaced `test_SetExchange_DeferredGrantWhenCollateralUnset` (no longer applicable) with `test_SetExchange_DeferredGrantWhenCtfUnset`. Added a new `test_SetExchange_RevertsWhenPmctUnset` covering the new revert.
  - **Files modified:** the four test files listed above.
  - **Commit:** `bd54737` (bundled with the `setExchange` retarget itself per surgical-changes discipline — the test fix is the direct consequence of the production change in the same commit).

- **[Rule 3 — Missing artifact] Untracked `04-V2-DELTA.md` committed**
  - **Found during:** post-commit deletion check before the SUMMARY.
  - **Issue:** The orchestrator-produced `04-V2-DELTA.md` (the wave's authoritative blueprint) was sitting untracked in `.planning/phases/04-eip-1271-clob-order-validation/`. Without it in git history, future agents cannot audit which V2 facts informed the Wave A decisions.
  - **Fix:** Committed it as `26ac980`.

### Architectural decisions

None requiring user input — Wave A's scope was fully specified in the dispatch.

## Authentication Gates

None.

## Known Stubs

None.

## What's Next

**Wave B (next dispatch)** — Phase 3 CTF adapter retrofit. The current `splitPosition` / `mergePositions` / `redeemPositions` call the Gnosis CTF directly with `collateral = USDC` — under V2 that path is wrong (the vault holds PMCT now, not raw USDC, and the V2-native pattern routes through `CtfCollateralAdapter` at `0xADa1…9718`). Wave B will:
- Add `IctfCollateralAdapter` interface.
- Add `ctfAdapter` storage slot + `setCtfAdapter` setter.
- Retarget the three CTF entrypoints from direct Gnosis CTF to the adapter.
- Update Phase 3 unit tests (`VaultCtfActions.t.sol`) — the mock CTF will need to mirror the adapter's signature.
- Allowance additions: PMCT → adapter; CTF → adapter.

**Wave C (last dispatch)** — Phase 4 V2 retarget per §1–5, §7, §9.4, §12, §13 of `04-V2-DELTA.md`:
- Order struct (12→11 fields): drop `taker`/`expiration`/`nonce`/`feeRateBps`; add `timestamp`/`metadata`/`builder`.
- `OrderHashLib.VERSION_HASH` "1"→"2"; `_structHash` field set re-laid.
- `IExchange` cancel/nonce → pause/unpause.
- `PolymarketVault::cancelOrders`/`incrementNonce` → `pauseUserOnExchange`/`unpauseUserOnExchange`.
- `isValidSignature` Step 7 (fee cap) removed; `maxFeeRateBps` / `setMaxFeeRateBps` / `FeeCapExceedsExchangeMax` deleted.
- `OrderHashParity.t.sol` flipped to `0xE111…996B` and the V2 order fixture.
- All V1 source citations updated to V2 paths.

## Threat Flags

| Flag | File | Description |
|------|------|-------------|
| threat_flag: new-trust-boundary | src/PolymarketVault.sol | The vault now has outbound max allowances to **two new spenders** (`CollateralOnramp` and `CollateralOfframp`). Both are owner-set via `setCollateralOnramp` / `setCollateralOfframp`; the trading key has zero callable path to either setter. The risk surface is the same shape as the existing `setExchange` allowance — a compromised owner could redirect the wrap path to a malicious onramp that drains the underlying. Mitigation: the address is owner-set (withdrawal-key authority), and the wrap/unwrap entrypoints themselves are also owner-only, so even a partially-compromised state (e.g., trading key but not owner) cannot exploit a hostile onramp. |
| threat_flag: new-trust-boundary | src/PolymarketVault.sol | The vault holds **PMCT** — a V2 collateral token whose proxy admin is Polymarket. PMCT is not yet on the deferred-risk list in PROJECT.md; flag for the security verifier to confirm the PMCT proxy's admin model meets the project's "immutable custody" posture. |

## Verification

- `forge build` clean (zero warnings).
- `forge test` (default profile): **122/122 tests pass** (up from 96; net +26 = 25 new VaultCollateralModel + 1 new setExchange-PmctNotSet test).
- Fork tests intentionally NOT run — orchestrator-only per CLAUDE.md.

## Self-Check: PASSED

**Files (all paths exist):**
- `src/interfaces/ICollateralOnramp.sol` — FOUND
- `src/interfaces/ICollateralOfframp.sol` — FOUND
- `test/unit/mocks/MockOnramp.sol` — FOUND
- `test/unit/mocks/MockOfframp.sol` — FOUND
- `test/unit/VaultCollateralModel.t.sol` — FOUND
- `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md` — FOUND
- `src/PolymarketVault.sol` — modified
- `test/unit/VaultExchangeConfig.t.sol` — modified
- `test/unit/VaultEip1271.t.sol` — modified
- `test/unit/VaultCancellation.t.sol` — modified
- `test/unit/VaultAccessControl.t.sol` — modified
- `CLAUDE.md` — modified

**Commits (all hashes present in `git log`):**
- `6b5d233` — feat(v2-retrofit-A): interfaces — FOUND
- `14a9e48` — feat(v2-retrofit-A): storage + setters + wrap/unwrap — FOUND
- `bd54737` — feat(v2-retrofit-A): setExchange retarget — FOUND
- `fe74a47` — test(v2-retrofit-A): mocks + VaultCollateralModel — FOUND
- `ff43551` — test(v2-retrofit-A): WTHD-03 extension — FOUND
- `927b4b7` — docs(v2-retrofit-A): CLAUDE.md — FOUND
- `26ac980` — docs(v2-retrofit-A): commit 04-V2-DELTA.md — FOUND
