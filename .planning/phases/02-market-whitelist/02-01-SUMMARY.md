---
phase: 02-market-whitelist
plan: 01
subsystem: smart-contract
tags: [solidity, foundry, whitelist, polymarket, ctf, ownable, tdd]

# Dependency graph
requires:
  - phase: 01-foundation
    provides: "PolymarketVault contract (Ownable2Step / ERC1155Holder / ReentrancyGuard), onlyOwner admin precedent, custom-error + indexed-event style, VaultAccessControl.t.sol test patterns"
provides:
  - "Market struct + markets mapping (whitelist storage keyed by CTF conditionId)"
  - "tokenToCondition reverse index (outcome tokenId -> conditionId, both YES and NO)"
  - "addMarket / removeMarket owner-only admin with five add-time + one remove-time rejection"
  - "isConditionWhitelisted / isTokenWhitelisted / marketOf public view query surface"
  - "MarketWhitelisted / MarketRemoved events; six whitelist custom errors"
affects: [03-ctf, 04-clob, 05-guardrails]

# Tech tracking
tech-stack:
  added: []
  patterns:
    - "Reverse-index whitelist: a conditionId-keyed record plus a tokenId->conditionId reverse index (mirrors Polymarket's audited Registry mixin)"
    - "delete-based presence: a non-zero record means whitelisted; delete clears it — no explicit active bool"
    - "Owner-only config admin: onlyOwner, NOT paused-gated, NO nonReentrant (mirrors setTradingKey/pause precedent)"

key-files:
  created:
    - test/unit/VaultWhitelist.t.sol
  modified:
    - src/PolymarketVault.sol

key-decisions:
  - "delete-based presence over an explicit active bool — a non-zero yesTokenId in the Market record encodes whitelisted; gas-cheaper and removal/re-add stays clean"
  - "marketOf returns just the conditionId (not the full Market record) — that is the reverse lookup Phase 3/4 trading paths need"
  - "WHTL-03 scope split: Phase 2 ships only the query surface; consuming trading-path enforcement is Phase 3 (CTF) and Phase 4 (CLOB)"

patterns-established:
  - "Reverse-index whitelist mirroring Polymarket's Registry mixin: mapping(bytes32 => Market) + mapping(uint256 => bytes32)"
  - "removeMarket copies the Market struct to a memory local before any delete — guards the orphaned-reverse-index pitfall"

requirements-completed: [WHTL-01, WHTL-02, WHTL-03]

# Metrics
duration: 8 min
completed: 2026-05-23
---

# Phase 2 Plan 1: Market Whitelist Summary

**Owner-governed market whitelist on PolymarketVault — a conditionId-keyed Market record plus a tokenId->conditionId reverse index, with onlyOwner addMarket/removeMarket, three public view query helpers, two events, six custom errors, built TDD (RED suite then GREEN contract).**

## Performance

- **Duration:** 8 min
- **Started:** 2026-05-23
- **Completed:** 2026-05-23
- **Tasks:** 2 (TDD: RED then GREEN)
- **Files modified:** 2 (1 created, 1 modified)

## Accomplishments

- Extended `PolymarketVault` with whitelist storage: a `Market` struct, a `markets` mapping keyed by CTF `conditionId`, and a `tokenToCondition` reverse index covering both outcome token ids — the structural defense against attacker-created "shady" markets (threat T2).
- `addMarket` enforces five ordered rejections (`ZeroConditionId`, `ZeroTokenId`, `DuplicateTokenId`, `MarketAlreadyWhitelisted`, `TokenAlreadyMapped`) — the rejection set is a strict superset of Polymarket's audited `Registry._registerToken`.
- `removeMarket` clears all three handles (the `markets` record and both reverse-index entries) by copying the `Market` struct to memory before any `delete` — guards the Pitfall-1 orphaned-reverse-index bug. Reverts `MarketNotWhitelisted` on a never-added conditionId.
- Three `public view` query helpers (`isConditionWhitelisted`, `isTokenWhitelisted`, `marketOf`) return a safe `false`/zero default for any input the owner never added — the query surface Phase 3/4 trading paths will call.
- 15 new `VaultWhitelistTest` unit tests all GREEN; the existing 30-test suite (15 unit + 15 access/custody/invariant) stays fully green.

## Task Commits

Each task was committed atomically (TDD RED -> GREEN):

1. **Task 1: Write the failing whitelist unit suite (RED)** - `56b27ce` (test)
2. **Task 2: Implement the whitelist surface on PolymarketVault (GREEN)** - `cafe0d0` (feat)

**Plan metadata:** docs commit follows this SUMMARY.

_TDD plan: RED commit (test) precedes GREEN commit (feat). No REFACTOR commit was needed — the GREEN implementation was already minimal and clean._

## Files Created/Modified

- `test/unit/VaultWhitelist.t.sol` (created) - `VaultWhitelistTest` unit suite, 15 `test_*` functions covering WHTL-01/02/03: add/remove/query/access-control. `test_RemoveMarket_ClearsAllHandles` is the Pitfall-1 guard (re-queries both token ids after removal); the non-owner revert tests prank `tradingKey` AND `attacker` (threat-T2 guard).
- `src/PolymarketVault.sol` (modified) - added the `Market` struct, `markets` + `tokenToCondition` mappings, six whitelist custom errors, two events, `addMarket`/`removeMarket` owner-only admin, and three `public view` query helpers. The new state appends after the existing `tradingKey`/`paused` declarations.

## Decisions Made

- **delete-based presence** over an explicit `active` bool — a non-zero `yesTokenId` in the `Market` record encodes "whitelisted". One fewer storage write per add; `removeMarket` -> re-add stays clean because `delete` fully zeroes the slot. This is CONTEXT.md's discretion area A2.
- **`marketOf` returns just the `conditionId`** (not the full `Market` record) — that is the exact reverse lookup the Phase 3/4 trading paths need; exposing the full struct would be unused surface.
- **WHTL-03 scope split (recorded per the plan's `<output>` instruction):** REQUIREMENTS.md maps WHTL-03 to Phase 2, but CONTEXT.md "Out of scope" defers the *consuming* trading paths to Phase 3 (CTF split/merge/redeem) and Phase 4 (CLOB / EIP-1271). Phase 2 satisfies WHTL-03 by delivering a query surface that is (a) impossible for the trading key to influence (`onlyOwner` mutation only) and (b) returns a safe default (`false`/zero) for every non-whitelisted input. **The traceability matrix must not be misread as "trading-path enforcement shipped in Phase 2" — it did not; that is Phase 3/4.**
- **Pitfall-6 documentation obligation (recorded per the plan's `<output>` instruction):** de-whitelisting a market via `removeMarket` does NOT cancel CLOB orders the trading key already placed on it — an open order can still be matched and settled by the Polymarket operator after removal. The owner must separately cancel any such orders. The cancellation surface (`cancelOrder` / `incrementNonce`) is added in Phase 4 and may be enforced in Phase 5. Phase 2 only records the obligation — in the `removeMarket` NatSpec `@dev` block and here. No cancellation code was added this phase.

## Deviations from Plan

None - plan executed exactly as written.

## Issues Encountered

None.

## User Setup Required

None - no external service configuration required.

## Next Phase Readiness

- The whitelist query surface (`isConditionWhitelisted` / `isTokenWhitelisted` / `marketOf`) is ready for Phase 3 (CTF split/merge/redeem) and Phase 4 (CLOB) trading paths to consume.
- **Carry-forward for Plan 02:** the plan's research (02-VALIDATION.md / 02-RESEARCH.md § Wave 0 Gaps) flags two follow-ups not in this plan's task list — (1) extending `test/unit/VaultAccessControl.t.sol`'s inline EXTERNAL-MUTATOR ENUMERATION checklist and `test_NoTradingKeyEntrypoint` with the `addMarket(bytes32,uint256,uint256)` and `removeMarket(bytes32)` selectors (the load-bearing WTHD-03 guard), and (2) an optional handler-based `WhitelistInvariant` proving no non-owner *call sequence* mutates the whitelist set. These belong to Plan 02 — this plan (02-01) intentionally scoped only `VaultWhitelist.t.sol` + the contract surface per its own task list.
- **Carry-forward for Phase 3:** the on-chain cross-check that owner-supplied token ids actually derive from the `conditionId` (CTF collection-id curve math) is deferred to Phase 3, per CONTEXT.md.

## Verification Evidence

- `forge build` — compiles clean, no errors, no warnings.
- `forge test --match-contract VaultWhitelistTest` — 15 passed, 0 failed.
- `forge test` (full offline suite) — 30 passed, 0 failed, 0 skipped across 5 suites (incl. the 256x16384-call custody invariant).
- `grep -c onlyTradingKey src/PolymarketVault.sol` returns `1` — the modifier is defined and applied to no function; no trading-key-callable whitelist mutator exists.
- `grep -n "Market memory" src/PolymarketVault.sol` returns line 237 inside `removeMarket` — the struct is copied to memory before any `delete` (Pitfall-1 guard).

## Self-Check: PASSED

- `test/unit/VaultWhitelist.t.sol` exists on disk — FOUND.
- `src/PolymarketVault.sol` modified and on disk — FOUND.
- Commit `56b27ce` (Task 1 RED) — FOUND in git log.
- Commit `cafe0d0` (Task 2 GREEN) — FOUND in git log.
- TDD gate sequence: `test(02-01)` commit (`56b27ce`) precedes `feat(02-01)` commit (`cafe0d0`) — RED gate then GREEN gate satisfied.

---
*Phase: 02-market-whitelist*
*Completed: 2026-05-23*
