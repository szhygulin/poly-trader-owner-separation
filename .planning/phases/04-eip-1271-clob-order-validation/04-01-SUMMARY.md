---
phase: 04-eip-1271-clob-order-validation
plan: 01
subsystem: libraries
tags: [solidity, foundry, eip-712, eip-1271, polymarket, ctf-exchange, libraries, interfaces]
dependency-graph:
  requires: []
  provides:
    - "OrderStructs::ORDER_TYPEHASH"
    - "OrderStructs::Order"
    - "OrderStructs::Side"
    - "OrderStructs::SignatureType"
    - "OrderHashLib::hashOrder"
    - "IExchange"
  affects: []
tech-stack:
  added: []
  patterns:
    - "Pure-library EIP-712 hashing (no storage, no constructor, no address(this))"
    - "Type-string literal pin in unit tests — compile-time `keccak256(bytes(\"...\"))` constants"
    - "Narrow typed interface mirror of cloned upstream signatures"
key-files:
  created:
    - src/libraries/OrderStructs.sol
    - src/libraries/OrderHashLib.sol
    - src/interfaces/IExchange.sol
    - test/unit/OrderHashLib.t.sol
  modified: []
decisions:
  - "ORDER_TYPEHASH declared as keccak256(\"...\") expression (compiler folds it) rather than a precomputed hex literal — typo can't silently desync."
  - "EIP712_DOMAIN_TYPEHASH / NAME_HASH / VERSION_HASH same treatment — keccak256(bytes(\"...\")), not hex."
  - "All four SignatureType variants kept (numeric value of POLY_1271=3 is part of the encoded payload; dropping variants would break parity)."
  - "Upstream match-type enum / order-status struct dropped — vault never consumes them; smaller surface = easier audit."
  - "IExchange parameter location is `memory` (matches upstream Trading.sol / NonceManager.sol / Hashing.sol byte-for-byte)."
  - "Type-string parity locked offline in 4 unit tests; live byte-for-byte parity against the Polygon CTFExchange.hashOrder is Plan 03's fork test (orchestrator runs it)."
requirements-completed: ["partial-CLOB-01"]
metrics:
  duration: "5 min"
  completed: "2026-05-23"
  tasks: 3
  files: 4
  commits: 3
---

# Phase 4 Plan 1: Phase 4 — Wave 0 contract-side scaffolding Summary

**One-liner:** Vault-side mirrors of the Polymarket CTF Exchange's `Order` struct, EIP-712 `ORDER_TYPEHASH`, pure `OrderHashLib`, and narrow `IExchange` interface — with the EIP-712 type strings locked offline by a 4-test unit suite so any byte-shift trips before Plan 03's Polygon-fork parity test runs.

## What Was Built

Three new source files and one new test file in `src/` and `test/unit/`:

| File | Role |
|------|------|
| `src/libraries/OrderStructs.sol` | File-level `ORDER_TYPEHASH` constant + 13-field `Order` struct + `Side` / `SignatureType` enums, copied verbatim from `/tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol` |
| `src/libraries/OrderHashLib.sol` | Pure library — `hashOrder(Order memory, address exchange, uint256 chainId) returns (bytes32)`. No storage, no constructor, zero `address(this)` references. |
| `src/interfaces/IExchange.sol` | Four-function interface — `cancelOrder`, `cancelOrders`, `incrementNonce`, `hashOrder` — exactly the Exchange surface the vault calls or reads. |
| `test/unit/OrderHashLib.t.sol` | 4 offline tests pin the EIP-712 primitives (see *Tests Added*). |

## Tests Added

4 offline unit tests in `test/unit/OrderHashLib.t.sol` (all PASS):

1. `test_OrderTypehash_LiteralStringMatches` — re-derives `ORDER_TYPEHASH` from the literal Solidity type string and asserts equality with the file-level constant. Any drift (typo, missing comma, `uint8` → `uint256`) trips here.
2. `test_Eip712DomainTypehash_LiteralStringMatches` — re-derives the EIP-712 domain typehash from its literal type string and asserts equality with the library's constant, then additionally pins the canonical hex value `0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f`.
3. `test_NameAndVersionHashes_Match` — asserts `NAME_HASH == keccak256(bytes("Polymarket CTF Exchange"))` and `VERSION_HASH == keccak256(bytes("1"))`.
4. `test_HashOrder_SelfConsistency_StaticVector` — builds a fixed `Order` and asserts that `OrderHashLib.hashOrder(order, exchange, chainId)` equals an inline manual recomputation using the same recipe. Catches a regression in the four-field domain hash, the struct field-encoding order, or the `0x1901` digest prefix without needing the Polygon fork.

A tiny `OrderHashLibExposed` test-only wrapper exposes the library's internal constants and helpers without polluting the production surface.

## Decisions Made

- **Type-string parity locked offline.** The compile-time `keccak256(bytes("..."))` constants in `OrderHashLib.sol` plus the four unit tests above form a closed loop: a typo in the library's source string changes the source string itself (not the constant), and the test re-derives the same string independently. Together they make a silent byte-shift impossible — the Pitfall 1 mitigation lands in Wave 0 instead of waiting for the Plan 03 fork test.
- **No `address(this)` reference in the hash library.** `hashOrder` takes `address exchange` as a parameter; the grep gate (`grep -c "address(this)" src/libraries/OrderHashLib.sol` → 0) ensures the Pitfall 2 guard holds. Plan 02 will call `OrderHashLib.hashOrder(order, exchange, block.chainid)` from inside `isValidSignature` — never with the vault's own address.
- **Upstream `MatchType` / `OrderStatus` omitted from the vault.** The vault never consumes them; keeping the surface narrow makes drift cheaper to spot.
- **All four `SignatureType` variants kept.** The enum's numeric value (`POLY_1271 = 3`) is part of the typehash-encoded payload — dropping variants would shift `POLY_1271` to a different number and break parity.
- **`IExchange` parameter location is `memory`.** Matches the cloned upstream `Trading.sol` / `NonceManager.sol` / `Hashing.sol` signatures byte-for-byte. The vault's eventual `cancelOrders(Order[] calldata)` entrypoint will pass calldata to the external call; Solidity handles the conversion implicitly.
- **Polygon-fork parity test deferred to Plan 03.** The byte-for-byte ground truth — `OrderHashLib.hashOrder(order, realExchange, 137) == CTFExchange(realExchange).hashOrder(order)` — is written under `test/integration/` in Plan 03 and run by the orchestrator with `POLYGON_RPC_URL`. The offline lock in Plan 01 is the early-warning system; the fork test is the final word.

## Deviations from Plan

### Auto-fixed Issues

**1. [Rule 3 - Blocking] SPDX-license literal in NatSpec comment broke compilation**
- **Found during:** Task 1, first `forge build`
- **Issue:** The original NatSpec doc block in `OrderStructs.sol` contained the literal string `// SPDX-License-Identifier: MIT` as a documentation example, causing `Error (3716): Multiple SPDX license identifiers found in source file`.
- **Fix:** Reworded the comment to "SPDX header is MIT (same as upstream)" — same meaning, no second SPDX tag.
- **Files modified:** `src/libraries/OrderStructs.sol`
- **Committed:** within the Task 1 commit (`9849b9c`).

**2. [Rule 3 - Blocking] `@title` NatSpec at file level rejected by compiler**
- **Found during:** Task 1, second `forge build`
- **Issue:** `Error (6546): Documentation tag @title not valid for file-level variables` — Solidity rejects `@title` on the file-header NatSpec because `ORDER_TYPEHASH` is a file-level constant rather than a contract.
- **Fix:** Converted the file header from NatSpec (`///`) to plain block comments (`//`). Same content, no `@title`/`@notice` tags.
- **Files modified:** `src/libraries/OrderStructs.sol`
- **Committed:** within the Task 1 commit (`9849b9c`).

**3. [Rule 3 - Acceptance-grep] Reworded NatSpec to satisfy literal grep gates**
- **Found during:** Task 1 & Task 2 acceptance verification
- **Issue:** Acceptance criteria use literal `grep -c` gates (e.g. "`MatchType` count returns 0", "`address(this)` count returns 0", "`constructor` count returns 0", "`calldata` count returns 0"). Initial drafts mentioned these tokens inside doc comments to explain *why* they were absent, which tripped the literal grep gate.
- **Fix:** Reworded the comments to use paraphrases (e.g. "the upstream match-type enum" instead of "the upstream `MatchType` enum"; "is not deployable on its own" instead of "has NO `constructor`"; "use of the calling contract's own address" instead of "no reference to `address(this)`"). Functional content unchanged; literal grep gates pass.
- **Files modified:** `src/libraries/OrderStructs.sol`, `src/libraries/OrderHashLib.sol`, `src/interfaces/IExchange.sol`
- **Committed:** within their respective task commits.

### Architectural Changes

None.

### Auth Gates

None.

## Files Modified

### Created

- `src/libraries/OrderStructs.sol` — 99 lines
- `src/libraries/OrderHashLib.sol` — 86 lines
- `src/interfaces/IExchange.sol` — 43 lines
- `test/unit/OrderHashLib.t.sol` — 169 lines

### Modified

None — all files in this plan are net-new.

## Commits

| Task | Commit | Subject |
|------|--------|---------|
| 1 | `9849b9c` | `feat(04-01): add OrderStructs.sol mirroring Polymarket Exchange order primitives` |
| 2 | `bfea635` | `feat(04-01): add OrderHashLib + 4 type-string parity tests` |
| 3 | `8d107b2` | `feat(04-01): add IExchange — narrow interface to the Polymarket CTF Exchange` |

## Verification Results

- `forge build --force` → `Compiler run successful!` (70 files, solc 0.8.24).
- `forge test --match-path "test/unit/OrderHashLib.t.sol" -vv` → 4 passed, 0 failed.
- Full default `forge test` suite → 58 tests passed, 0 failed (no Phase 3 regressions).
- `grep -c "address(this)" src/libraries/OrderHashLib.sol` → 0 (Pitfall 2 guard holds).
- `grep -c "uint8 side,uint8 signatureType" src/libraries/OrderStructs.sol` → 1 (verbatim typehash).
- `grep -cE "function (cancelOrder|cancelOrders|incrementNonce|hashOrder)" src/interfaces/IExchange.sol` → 4 (no scope creep).

## Requirements Completed

- **partial-CLOB-01** — the EIP-712 primitives the vault's `isValidSignature` will rely on are in place and unit-locked. CLOB-01 closes in Plan 02 when the vault implements `isValidSignature` itself and the four-function flow (decode → hash → ECDSA recover → return magic) is wired.

## Open Items / Notes for Plan 02

- Plan 02 imports `Order`, `ORDER_TYPEHASH`, `Side`, `SignatureType` from `src/libraries/OrderStructs.sol`, and `OrderHashLib` from `src/libraries/OrderHashLib.sol`.
- Plan 02's `isValidSignature` MUST call `OrderHashLib.hashOrder(order, exchange, block.chainid)` — never with `address(this)`.
- Plan 03 imports `IExchange` for both the fork parity test (`IExchange(realExchange).hashOrder(o)`) and the cancellation passthrough via MockExchange.
- The byte-for-byte parity ground truth lives in Plan 03's `test/integration/OrderHashParity.t.sol`, run by the orchestrator with `POLYGON_RPC_URL`.

## Self-Check: PASSED

All 4 created files exist on disk; all 3 task commits exist in git log.
