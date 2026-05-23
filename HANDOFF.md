# Handoff — Polymarket Owner-Trader Vault

**Status at handoff:** Phases 1–3 complete, Phase 4 planned (not executed). 54 tests + 3 invariants green.

## Resume in a fresh session with

```
/gsd-progress              # see the milestone state
/gsd-execute-phase 4       # execute Phase 4's 3 plans (the planner already committed them)
```

After Phase 4 executes, the orchestrator must run the Polygon-fork parity test
(network gated to the orchestrator, not subagents):

```
POLYGON_RPC_URL=https://polygon-rpc.com FOUNDRY_PROFILE=integration \
  forge test --match-test test_HashParity
```

That gates ROADMAP Phase 4 success criterion 1 (`OrderHashLib.hashOrder` ==
live `CTFExchange.hashOrder`). Then Phases 5 → 6 → 7 complete the milestone.

## What's done

| Phase | Status | Tests | Notes |
|-------|--------|-------|-------|
| 1 — Vault Skeleton | ✓ | 15 + custody invariant | Custody, owner-only withdrawal, trading-key role w/ pause, two-step ownership, no generic call |
| 2 — Market Whitelist | ✓ | +17 (now 32 + 2 invariants) | Owner-governed whitelist + `tokenId→conditionId` reverse index, whitelist-cannot-mutate invariant |
| 3 — On-Chain CTF Actions | ✓ | +20 (now 54 + 3 invariants) | First trading-key entrypoints (split/merge/redeem), Exchange-CTF-side scoped allowance via `forceApprove`, value-conservation invariant. Code review IN-01 fix: owner's `redeemPositions` is whitelist+pause unconstrained (fund-recovery preserved) |
| 4 — EIP-1271 CLOB Validation | **Planned, not executed** | — | 3 plans in 3 waves. Live-validation design (V2 API probe RESOLVED). Plans/research/validation committed |
| 5 — Loss Guardrails | pending | — | Slots into Phase 4's `isValidSignature` at step 8 |
| 6 — Factory & Deployment | pending | — | CREATE2 factory; one vault per owner |
| 7 — Security-Review Prep | pending | — | Invariant suite, fork integration, NatSpec, threat model |

## Key resolved unknowns from the build so far

- **Polymarket V2 CLOB API accepts non-standard `signature` blobs for `POLY_1271`.**
  Live on-chain validation (order contents in the signature field, decoded by
  `isValidSignature`) is operationally viable. On-chain pre-registration
  (REGR-01) is NOT needed — kept as a documented v2 fallback only.
- **Polygon contract addresses verified** in cloned deployment JSON
  (`/tmp/poly-research/ctf-exchange/broadcast/.../137/deployExchange-latest.json`):
  - CTFExchange: `0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E`
  - ConditionalTokens: `0x4D97DCd97eC945f40cF65F87097ACe5EA0476045`
  - Collateral (USDC.e): `0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174` — verify native-USDC migration at deploy time

## Environment constraint (load-bearing for resuming)

Subagents in this environment have **no network access** — they cannot run
`forge install`, fork tests, `git clone`, or any HTTP request. The Foundry
project + deps (forge-std, OZ v5.1.0, solady) are already vendored in `lib/`;
solc 0.8.24 is cached. `workflow.use_worktrees = false` in `.planning/config.json`
forces executors to run sequentially on the main tree so the submodules in
`lib/` are reachable.

`workflow.skip_discuss = true` keeps the autonomous run from stopping for
per-phase discuss tables — per-phase `CONTEXT.md` files are orchestrator-authored
and committed before each plan-phase.

Phase 4's fork test is the first one that needs a Polygon RPC; **the orchestrator
runs it, not the executor**. The planner correctly placed it under
`test/integration/` (excluded from the default `forge test` profile).

## Cloned reference

Polymarket source is at `/tmp/poly-research/`:
- `ctf-exchange/` — CTF Exchange (V1), the authoritative reference for
  `Order`, `ORDER_TYPEHASH`, EIP-712 domain, `verifyPoly1271Signature`,
  `MAX_FEE_RATE_BIPS = 1000`, the Polygon deployment JSON.
- `neg-risk-ctf-adapter/` — multi-outcome (v2 scope; not used in v1).
- `uma-ctf-adapter/` — UMA Optimistic Oracle (resolution; not modified by v1).

If `/tmp` is wiped, re-clone:

```
mkdir -p /tmp/poly-research && cd /tmp/poly-research
git clone --depth 1 https://github.com/Polymarket/ctf-exchange.git
git clone --depth 1 https://github.com/Polymarket/neg-risk-ctf-adapter.git
git clone --depth 1 https://github.com/Polymarket/uma-ctf-adapter.git
```
