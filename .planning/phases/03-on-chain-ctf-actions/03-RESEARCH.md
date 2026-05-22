# Phase 3: On-Chain CTF Actions - Research

**Researched:** 2026-05-23
**Domain:** Gnosis Conditional Tokens Framework (CTF) integration — split / merge / redeem on a binary prediction market, called from a custody vault
**Confidence:** HIGH (all CTF signatures and call shapes verified against cloned Polymarket source; CTF redeem semantics verified against the canonical Gnosis contract)

## Summary

Phase 3 gives the trading key its first three real entrypoints. The vault calls
the Gnosis Conditional Tokens Framework directly: `splitPosition` converts USDC
into a complete set of binary outcome tokens, `mergePositions` is its exact
inverse, and `redeemPositions` converts resolved outcome tokens back to USDC.
Every call is value-preserving and confined to the vault — none of the three CTF
functions takes a recipient, so the CTF always mints/returns to `msg.sender`
(the vault). The phase is the first consumer of Phase 2's market whitelist and
the first application of the `onlyTradingKey` modifier defined unused in Phase 1.

The CTF call shapes are not a research question — they are copied verbatim from
the cloned Polymarket source. `AssetOperations.sol` is the canonical reference:
Polymarket's own Exchange builds the binary partition as `partition = [1, 2]`
with `parentCollectionId = bytes32(0)` and calls `splitPosition` /
`mergePositions` identically. The vault replicates exactly that. The only
allowance needed is `collateral → conditionalTokens` for `splitPosition` (it
pulls USDC via `transferFrom`); `mergePositions` and `redeemPositions` burn the
caller's own ERC-1155 balances and need no allowance. The phase is fully
unit-testable offline with a `MockConditionalTokens` that implements split/merge
as ERC-1155 mint/burn paired with ERC-20 transfer; real-CTF behavior is exercised
in Phase 7 fork tests.

**Primary recommendation:** Extend `PolymarketVault.sol` with two owner-only
integration-address setters (`setConditionalTokens`, `setCollateral`) that manage
a scoped max allowance, and three trading-key entrypoints
(`splitPosition` / `mergePositions` / `redeemPositions`) — each `onlyTradingKey`
(redeem also owner-callable), `nonReentrant`, and whitelist-gated, each building
the `[1,2]` partition via a small internal helper. Build a
`MockConditionalTokens.sol` for offline unit + invariant tests. Do not invent the
CTF call shapes — copy them from `AssetOperations.sol`.

## Architectural Responsibility Map

| Capability | Primary Tier | Secondary Tier | Rationale |
|------------|-------------|----------------|-----------|
| Split USDC → outcome-token set | Vault (on-chain entrypoint) → CTF | — | Vault is the only holder of USDC; it must be `msg.sender` to the CTF so the minted ERC-1155 lands in the vault |
| Merge outcome-token set → USDC | Vault → CTF | — | The CTF burns `msg.sender`'s ERC-1155 — only the vault holds the positions, so only the vault can call |
| Redeem resolved positions → USDC | Vault → CTF | — | Same: the CTF burns/credits `msg.sender`; vault must be the caller |
| Integration-address config (CTF, collateral) | Vault owner (admin) | — | Trading key must NEVER change these — owner-only, mirrors `setTradingKey` precedent |
| Scoped allowance (`collateral.approve(CTF, max)`) | Vault (internal, triggered by owner config) | — | Allowance is a side effect of owner setting the addresses; never a trading-key path |
| Whitelist gate on every CTF action | Vault (`isConditionWhitelisted`, Phase 2) | — | First consumer of the whitelist — the WHTL-03 enforcement side |
| Resolution / payout reporting | Gnosis CTF + UMA oracle (external) | — | Out of scope — the vault never reports payouts; it only reads `payoutDenominator` if it pre-checks |

<phase_requirements>
## Phase Requirements

| ID | Description | Research Support |
|----|-------------|------------------|
| CTFA-01 | The trading key can split USDC into a complete set of outcome tokens for a whitelisted market | `splitPosition(bytes32 conditionId, uint256 amount)` — `onlyTradingKey` + `nonReentrant` + `isConditionWhitelisted` gate; calls `conditionalTokens.splitPosition(collateral, bytes32(0), conditionId, [1,2], amount)`. Requires the scoped `collateral → CTF` allowance. Call shape verified against `AssetOperations._mint`. See § Standard Stack, § Pattern 1, § Pattern 2. |
| CTFA-02 | The trading key can merge a complete set of outcome tokens back into USDC | `mergePositions(bytes32 conditionId, uint256 amount)` — same gates; calls `conditionalTokens.mergePositions(collateral, bytes32(0), conditionId, [1,2], amount)`. No allowance needed (CTF burns the vault's own ERC-1155). Verified against `AssetOperations._merge`. See § Pattern 1, § Pattern 3. |
| CTFA-03 | The trading key OR owner can redeem resolved positions for USDC | `redeemPositions(bytes32 conditionId)` — callable by trading key OR owner (redeem is value-preserving for either), `nonReentrant`, whitelist-gated; calls `conditionalTokens.redeemPositions(collateral, bytes32(0), conditionId, [1,2])`. See § Redeem Semantics, § Pattern 4. |
</phase_requirements>

<user_constraints>
## User Constraints (from CONTEXT.md)

> Phase 3 had per-phase discuss skipped (`skip_discuss: true`); the
> orchestrator-authored `03-CONTEXT.md` carries the locked decisions. They are
> treated here with the authority of locked decisions.

### Locked Decisions

- **Extend** `src/PolymarketVault.sol`. Add an `IConditionalTokens` interface
  file under `src/interfaces/` (copy the exact signatures from the cloned source).
- **Integration addresses (owner-settable, owner-only):**
  - `IConditionalTokens public conditionalTokens` and `IERC20 public collateral`.
  - Owner setters `setConditionalTokens(address)` and `setCollateral(address)`
    (or one combined setter). The trading key can NEVER change these.
  - Phase 3 introduces these; Phase 6 (DEPL-02) completes the integration-config
    story by adding the Exchange addresses + factory wiring.
- **Scoped allowance.** `splitPosition` requires the CTF to pull USDC from the
  vault. When the CTF address is set (and collateral is set), the vault grants
  `collateral.approve(conditionalTokens, type(uint256).max)`. On
  re-configuration, the vault first zeroes the OLD CTF's allowance
  (`approve(oldCtf, 0)`) then approves the new one. **Allowances are granted
  only to the configured CTF — never to an arbitrary address, never by the
  trading key.** `mergePositions` / `redeemPositions` need no allowance.
- **Trading-key entrypoints** (all `onlyTradingKey` — which already enforces
  `tradingKey != 0` and `!paused` — plus `nonReentrant`):
  - `splitPosition(bytes32 conditionId, uint256 amount)` — requires
    `isConditionWhitelisted(conditionId)`. Calls
    `conditionalTokens.splitPosition(collateral, bytes32(0), conditionId,
    [1,2], amount)`. Pulls `amount` USDC, mints `amount` of each outcome token.
  - `mergePositions(bytes32 conditionId, uint256 amount)` — whitelisted. Calls
    `conditionalTokens.mergePositions(collateral, bytes32(0), conditionId,
    [1,2], amount)`. Burns `amount` of both outcome tokens, returns `amount` USDC.
  - `redeemPositions(bytes32 conditionId)` — callable by **trading key OR
    owner**. Whitelisted. Calls `conditionalTokens.redeemPositions(collateral,
    bytes32(0), conditionId, [1,2])`.
- **Binary-market partition.** All three use the binary partition / index sets
  `[1, 2]` (top-level market, `parentCollectionId == bytes32(0)`). A small
  internal helper builds the `[1,2]` array. v1 supports binary markets only
  (multi-outcome / NegRisk is v2).
- **Whitelist gate.** Every CTF entrypoint rejects a non-whitelisted
  `conditionId` (`isConditionWhitelisted` from Phase 2) — first consumer of the
  whitelist and the WHTL-03 "enforcement" side.
- **Value-preservation is structural.** None of these functions takes a
  recipient parameter; the CTF always mints/returns to `msg.sender` (the vault).
- **Events:** `PositionsSplit`, `PositionsMerged`, `PositionsRedeemed`.

### Claude's Discretion

- One combined setter vs. two separate setters (`setConditionalTokens` /
  `setCollateral`). CONTEXT explicitly allows either. See § Open Questions Q1.
- The exact internal helper shape for building the `[1,2]` partition array.
- Whether `redeemPositions` pre-checks resolution (`payoutDenominator != 0`)
  before calling the CTF. See § Redeem Semantics and § Open Questions Q2.
- Whether `splitPosition` / `mergePositions` reject a zero `amount` with a
  dedicated error or let the CTF revert. See § Open Questions Q3.
- The minimal `MockConditionalTokens` bookkeeping surface.

### Deferred Ideas (OUT OF SCOPE)

- On-chain cross-check that a whitelisted market's owner-supplied token IDs
  equal `getPositionId(...)` for the condition — optional hardening; the owner
  is trusted to supply correct IDs. May be added in Phase 4.
- Multi-outcome (NegRisk) markets and the NegRiskAdapter — v2.
- Exchange integration and CLOB order validation — Phase 4. **Do not research
  the CTF Exchange / EIP-1271 / CLOB in this phase.**
</user_constraints>

## Project Constraints (from CLAUDE.md and PROJECT.md)

The project has no repo-local `CLAUDE.md`; the build/test/environment block lives
in `STATE.md` (orchestrator-maintained) and `PROJECT.md`. Actionable directives:

- **Toolchain is installed — do NOT reinstall.** Foundry `forge` 1.2.2; solc
  `0.8.24` cached; `evm_version = "paris"`. Dependencies in `lib/` as submodules:
  `forge-std` v1.16.1, `openzeppelin-contracts` v5.1.0, `solady` v0.1.26.
- **No network in subagents.** Never run `forge install` / `forge update` /
  `git clone` / `curl` / `npm install`.
- **No fork tests in subagents** — no reachable RPC. Phase 3 is fully offline:
  write unit + invariant tests only, under `test/unit/` and `test/invariant/`.
  Fork/integration testing of the real CTF is Phase 7 — write nothing under
  `test/integration/` in this phase.
- **Build:** `forge build`. **Test:** `forge test` (default profile excludes
  `test/integration/**`).
- Remappings: `@openzeppelin/contracts/`, `forge-std/`, `solady/`.
- `bytecode_hash = "none"`, `optimizer_runs = 200`, fuzz `runs = 256`, invariant
  `runs = 256` / `depth = 64` / `fail_on_revert = false`.
- **fmt:** `line_length = 120`, `tab_width = 4`, `bracket_spacing = true`,
  `int_types = "long"` — match this; existing files use full `uint256` not `uint`.
- **Immutable by design** — no proxy, no upgrade slot, no generic external call,
  no `approve` / `setApprovalForAll` entrypoint callable by the trading key.
- Security: a funds-custody contract — allowances scoped to Polymarket contracts
  only; narrow typed trading-key entrypoints; `nonReentrant` on every entrypoint.

## Standard Stack

### Core
| Library | Version | Purpose | Why Standard |
|---------|---------|---------|--------------|
| OpenZeppelin `SafeERC20` | 5.1.0 (installed) | `forceApprove` for the scoped CTF allowance; already `using SafeERC20 for IERC20` in the vault | `[VERIFIED: lib/openzeppelin-contracts v5.1.0]` USDC on Polygon is non-standard; `forceApprove` handles the zero-then-set allowance race |
| OpenZeppelin `ReentrancyGuard` | 5.1.0 (installed) | `nonReentrant` on all three CTF entrypoints | `[VERIFIED]` Already inherited by `PolymarketVault`; ERC-1155 mint hooks during split are a reentrancy vector (Pitfall 5) |
| OpenZeppelin `IERC20` | 5.1.0 (installed) | Type of `collateral`; the `splitPosition` first argument | `[VERIFIED]` Already imported in the vault; the cloned `IConditionalTokens` also types `collateralToken` as `IERC20` |
| Project `IConditionalTokens` interface | new — `src/interfaces/IConditionalTokens.sol` | The thin interface the vault calls split/merge/redeem through | `[CITED: /tmp/poly-research/ctf-exchange/src/exchange/interfaces/IConditionalTokens.sol]` Copy signatures verbatim from the cloned Polymarket source |

### Supporting
| Library | Version | Purpose | When to Use |
|---------|---------|---------|-------------|
| OpenZeppelin `ERC1155` | 5.1.0 (installed) | Base for `MockConditionalTokens` (it IS an ERC-1155) | `MockConditionalTokens` extends `ERC1155` so the vault's inherited `ERC1155Holder` receiver hooks are exercised when the mock mints during split |
| forge-std `Test` | 1.16.1 (installed) | Unit + invariant test base | All `test/unit/*.t.sol` and `test/invariant/*` files |

### Alternatives Considered
| Instead of | Could Use | Tradeoff |
|------------|-----------|----------|
| `forceApprove` | `approve` directly | `forceApprove` is the OZ5 successor to `safeApprove`; it zeroes then sets when a token requires it (USDC.e historically). Plain `approve` is fine for the max-allowance pattern but `forceApprove` is the documented-safe choice and the codebase already imports `SafeERC20`. **Recommended: `forceApprove`.** |
| Two setters (`setConditionalTokens` / `setCollateral`) | One combined `setIntegration(address ctf, address collateral)` | CONTEXT explicitly allows either. Two setters mirror the granular `setTradingKey` precedent; a combined setter makes the allowance-management ordering atomic in one call. See § Open Questions Q1. |
| Custom `IConditionalTokens` with only 3 functions | Copy the full cloned interface | The full interface adds `payoutDenominator` / `payoutNumerators` / `getPositionId` views — useful if redeem pre-checks resolution (Q2) or if Phase 4 hardening derives position IDs. **Recommended: include the three action functions plus `payoutDenominator` and `payoutNumerators` views** — they are cheap and the planner may want the redeem pre-check option open. |

**Installation:** No new packages. All dependencies (`openzeppelin-contracts`,
`forge-std`) are installed as git submodules in `lib/`. **Do not run `forge
install`.**

## Package Legitimacy Audit

> No external packages are installed in this phase. All dependencies are
> pre-vendored git submodules under `lib/` (`openzeppelin-contracts` v5.1.0,
> `forge-std` v1.16.1, `solady` v0.1.26). The new `IConditionalTokens.sol`
> interface is project source copied from the cloned Polymarket reference at
> `/tmp/poly-research/`, not a registry install.

| Package | Registry | Disposition |
|---------|----------|-------------|
| (none) | — | No installs — phase adds only project source files |

**Packages removed due to slopcheck [SLOP] verdict:** none
**Packages flagged as suspicious [SUS]:** none

## Architecture Patterns

### System Architecture Diagram

```
                  ┌──────────────── owner (withdrawal key) ────────────────┐
                  │ setConditionalTokens(addr)   setCollateral(addr)        │
                  ▼                                                         │
        ┌─────────────────────────────────────────────────────────┐        │
        │                    PolymarketVault                       │        │
        │                                                          │        │
        │  owner config ──► conditionalTokens : IConditionalTokens  │        │
        │              └──► collateral        : IERC20             │        │
        │                          │                                │       │
        │   (on (re)config)  ──────┴──► collateral.forceApprove(    │       │
        │                                  oldCTF, 0) then          │       │
        │                                  forceApprove(newCTF,max) │       │
        │                                                           │       │
        │   trading key ─┐                                          │       │
        │                │  splitPosition(conditionId, amount)      │       │
        │   owner OR ────┤  mergePositions(conditionId, amount)     │       │
        │   trading key  │  redeemPositions(conditionId)            │       │
        │                ▼                                          │       │
        │     [ onlyTradingKey | nonReentrant | whitelist gate ]     │       │
        └───────────────────────────┬──────────────────────────────┘       │
                                    │ external call (msg.sender == vault)   │
                                    ▼                                       │
        ┌─────────────────────────────────────────────────────────┐        │
        │            Gnosis ConditionalTokens (CTF)                │        │
        │                                                          │        │
        │  splitPosition  : transferFrom(vault → CTF) USDC `amount` │        │
        │                   mint vault `amount` of YES + NO         │◄───────┘
        │  mergePositions : burn  vault `amount` of YES + NO        │  (ERC-1155
        │                   transfer(CTF → vault) USDC `amount`     │   mint/burn
        │  redeemPositions: burn  vault's resolved YES/NO           │   hooks back
        │                   transfer(CTF → vault) payout USDC       │   into vault)
        └─────────────────────────────────────────────────────────┘
```

Data-flow trace for the CTFA-01 primary case: trading key calls
`vault.splitPosition(cId, 100e6)` → modifier checks `tradingKey != 0`,
`msg.sender == tradingKey`, `!paused`; `nonReentrant` engaged → vault checks
`isConditionWhitelisted(cId)` → vault calls `conditionalTokens.splitPosition(...)`
→ CTF pulls 100e6 USDC from the vault (consuming the scoped allowance) → CTF
mints 100e6 YES + 100e6 NO ERC-1155 to the vault → each mint fires the vault's
`onERC1155Received` (handled by `ERC1155Holder`, guarded by `nonReentrant`) →
control returns → vault emits `PositionsSplit` → `nonReentrant` released.

### Recommended Project Structure
```
src/
├── PolymarketVault.sol            # extended: +2 setters, +3 entrypoints, +helper
└── interfaces/
    └── IConditionalTokens.sol     # NEW — thin interface, signatures copied from cloned source
test/
├── unit/
│   ├── VaultCtfActions.t.sol      # NEW — split / merge / redeem unit suite (CTFA-01..03)
│   ├── VaultAccessControl.t.sol   # EXTENDED — enumeration checklist + test_NoTradingKeyEntrypoint
│   └── mocks/
│       └── MockConditionalTokens.sol  # NEW — offline split/merge/redeem bookkeeping
└── invariant/
    ├── CtfValueConservation.invariant.t.sol  # NEW (optional) — value-conservation invariant
    └── handlers/
        └── CtfHandler.sol         # NEW (optional) — trading-key split/merge handler
```

### Pattern 1: Trading-Key CTF Entrypoint (split / merge)

**What:** A narrow typed entrypoint that gates on role + pause + reentrancy +
whitelist, builds the binary partition, and forwards to the CTF. Takes no
recipient — value-preservation is structural.

**When to use:** `splitPosition` and `mergePositions` (CTFA-01, CTFA-02).

**Example (call shape verified against `AssetOperations._mint` / `_merge`):**
```solidity
// Source: /tmp/poly-research/ctf-exchange/src/exchange/mixins/AssetOperations.sol
//         lines 38-55 — Polymarket's own Exchange builds [1,2] identically.

/// @notice Splits `amount` USDC into a complete set of binary outcome tokens
///         for the whitelisted market `conditionId`. Value stays in the vault:
///         the CTF mints both outcome tokens to `msg.sender` (this vault).
function splitPosition(bytes32 conditionId, uint256 amount)
    external
    onlyTradingKey
    nonReentrant
{
    if (!isConditionWhitelisted(conditionId)) revert MarketNotWhitelisted();
    conditionalTokens.splitPosition(
        collateral, bytes32(0), conditionId, _binaryPartition(), amount
    );
    emit PositionsSplit(conditionId, amount);
}
```

Notes:
- `MarketNotWhitelisted` already exists as a custom error in the vault (Phase 2
  used it for `removeMarket`). Reusing it keeps the error surface small;
  alternatively a dedicated `ConditionNotWhitelisted` could be added — see
  Open Questions Q4.
- `bytes32(0)` is the literal `parentCollectionId` for a top-level binary
  market — `AssetOperations` declares it as `bytes32 public constant
  parentCollectionId = bytes32(0)`.

### Pattern 2: Binary-Partition Helper

**What:** A tiny `pure`/`view` internal helper that allocates and fills the
`[1, 2]` `uint256[]` partition. The CTF interface takes the partition as a
dynamic `uint256[] calldata`; a Solidity literal `[1,2]` is a fixed-size array
and does not implicitly convert, so the array must be constructed in memory.

**When to use:** All three CTF entrypoints reference it (`redeemPositions` calls
the same array its `indexSets` parameter).

**Example (verified — this is exactly how `AssetOperations` does it):**
```solidity
// Source: /tmp/poly-research/ctf-exchange/src/exchange/mixins/AssetOperations.sol lines 39-41
function _binaryPartition() internal pure returns (uint256[] memory partition) {
    partition = new uint256[](2);
    partition[0] = 1;
    partition[1] = 2;
}
```

For a binary market the `partition` (for split/merge) and the `indexSets` (for
redeem) are the same array: `[1, 2]` — the two singleton index sets `0b01` and
`0b10` covering the two outcome slots.

### Pattern 3: Merge is the Exact Inverse of Split

**What:** `mergePositions` burns `amount` of BOTH outcome tokens the vault holds
and returns `amount` USDC. It is the algebraic inverse of `splitPosition`: a
split followed by a merge of the same `amount` leaves vault balances unchanged.

**When to use:** CTFA-02. The unit test asserts the round-trip identity.

```solidity
function mergePositions(bytes32 conditionId, uint256 amount)
    external
    onlyTradingKey
    nonReentrant
{
    if (!isConditionWhitelisted(conditionId)) revert MarketNotWhitelisted();
    conditionalTokens.mergePositions(
        collateral, bytes32(0), conditionId, _binaryPartition(), amount
    );
    emit PositionsMerged(conditionId, amount);
}
```

No allowance is consumed: the CTF burns the caller's own ERC-1155 stake
directly (verified — `IConditionalTokens.mergePositions` natspec: *"merges CTF
tokens into the underlying collateral"*, and the CTF burns `msg.sender`'s
position tokens, then `transfer`s USDC back — not `transferFrom`).

### Pattern 4: Redeem — Dual-Caller, No Amount Parameter

**What:** `redeemPositions` is callable by the trading key OR the owner (redeem
is value-preserving for either — it can only recover USDC into the vault, never
leak it). It takes no `amount`: the CTF redeems the vault's ENTIRE balance of the
specified index sets at the resolved payout ratio.

**When to use:** CTFA-03.

```solidity
/// @notice Redeems the vault's resolved outcome-token positions for
///         `conditionId` back into USDC. Callable by the trading key OR the
///         owner — redemption can only return value to the vault.
function redeemPositions(bytes32 conditionId) external nonReentrant {
    if (msg.sender != tradingKey && msg.sender != owner()) {
        revert NotTradingKeyOrOwner();
    }
    if (paused && msg.sender == tradingKey) revert TradingPaused();
    if (!isConditionWhitelisted(conditionId)) revert MarketNotWhitelisted();
    conditionalTokens.redeemPositions(
        collateral, bytes32(0), conditionId, _binaryPartition()
    );
    emit PositionsRedeemed(conditionId);
}
```

**Caller / pause subtlety:** `onlyTradingKey` cannot be used as-is because it
hard-rejects every non-trading-key caller (the owner included). The dual-caller
gate must be inline. Decide explicitly whether `paused` blocks an owner-initiated
redeem — recommended: pause blocks the trading-key path only (consistent with
the Phase 1 decision that pause never locks the owner out of fund recovery, and
redeem *is* a recovery action). The snippet above encodes that: `paused` is
checked only when `msg.sender == tradingKey`. See Open Questions Q2/Q5.

### Anti-Patterns to Avoid

- **Adding a `recipient` parameter to any CTF entrypoint.** The CTF always
  mints/returns to `msg.sender`. A recipient parameter would be a trading-key
  withdrawal path — a direct WTHD-03 / threat-T1 violation. None of the three
  functions takes one.
- **Approving an arbitrary spender or letting the trading key approve.** The
  only allowance the vault ever grants is `collateral → conditionalTokens`, and
  only the owner can trigger it (by setting the addresses). A trading-key
  `approve` path is threat T7.
- **Skipping the whitelist gate on `splitPosition`.** Pitfall 6: an
  unwhitelisted split locks USDC in an attacker-chosen unresolvable market.
  Every CTF entrypoint must whitelist-gate.
- **Using a fixed-size array literal `[1, 2]` directly.** Solidity will not
  implicitly convert a `uint256[2] memory` literal to the `uint256[] calldata`
  the CTF expects. Build the dynamic array (Pattern 2).
- **Re-approving the new CTF before zeroing the old one.** On reconfiguration,
  zero the OLD CTF's allowance first, THEN approve the new one (§ Allowance
  Management). Approving the new CTF while the old still has `max` leaves a
  stale allowance to a now-unconfigured contract.

## Allowance Management (the load-bearing detail)

`splitPosition` is the only CTF call that pulls USDC — the CTF does
`transferFrom(vault, CTF, amount)` internally, so the vault must have granted
`collateral.approve(conditionalTokens, ...)` beforehand. `mergePositions` and
`redeemPositions` need no allowance (the CTF burns the vault's own ERC-1155).

**The vault must self-manage this allowance** — there is no trading-key approve
path. The allowance is a side effect of the owner setting the integration
addresses:

```
On setConditionalTokens(newCtf) [or the combined setter]:
  1. If an old CTF was configured AND collateral is set:
        collateral.forceApprove(oldCtf, 0)        // zero the stale allowance
  2. conditionalTokens = IConditionalTokens(newCtf)
  3. If collateral is set:
        collateral.forceApprove(newCtf, type(uint256).max)

On setCollateral(newCollateral):
  - The new collateral has no allowance to the CTF yet.
  - If a CTF is already configured:
        newCollateral.forceApprove(conditionalTokens, type(uint256).max)
  - (An old collateral's allowance to the CTF becomes irrelevant once the
     vault no longer holds/uses it; optionally zero it for hygiene.)
```

**Re-approval ordering pitfall.** USDC.e (bridged USDC on Polygon) historically
reverts on `approve` when moving a non-zero allowance to another non-zero value.
`SafeERC20.forceApprove` handles this by zeroing first when needed — use
`forceApprove`, not raw `approve`. Even so, on *reconfiguration* the OLD CTF's
allowance must be explicitly set to `0` (it points at a contract the vault no
longer uses); that is a separate concern from `forceApprove`'s internal
zero-then-set and must be coded explicitly.

**Edge cases the planner must handle:**
- Setter called when the *other* address is still zero — defer the approval
  until both are set (the snippet's `If collateral is set` / `If a CTF is
  configured` guards). A `forceApprove` against `address(0)` collateral or to an
  `address(0)` spender would revert or be meaningless.
- Setting the same CTF twice — zeroing then re-`max`-approving the same address
  is harmless and idempotent; no special-case needed.
- Whether to also zero an *old collateral's* allowance to the CTF on
  `setCollateral` — low-stakes hygiene; see Open Questions Q1.

The combined-setter option (Q1) makes this ordering atomic and removes the
"other address still zero" branch entirely — a reason to prefer it.

## Redeem Semantics (Gnosis CTF `redeemPositions`)

`[CITED: github.com/gnosis/conditional-tokens-contracts — ConditionalTokens.sol]`
verified against the cloned `IConditionalTokens.sol` interface and the canonical
Gnosis contract behavior:

- **Signature:** `redeemPositions(IERC20 collateralToken, bytes32
  parentCollectionId, bytes32 conditionId, uint256[] indexSets)`. Note: the last
  parameter is `indexSets`, **not** `partition` — for a binary market it is the
  same `[1, 2]` array, but the natspec name differs from split/merge.
- **No `amount` parameter.** Redeem burns the caller's ENTIRE balance of each
  position in `indexSets` and credits collateral proportional to the resolved
  payout. There is no partial-redeem.
- **Payout math:** the CTF stores `payoutNumerators[conditionId][i]` per outcome
  slot and `payoutDenominator[conditionId]`. For each index set the redeemed
  collateral is `positionBalance * payoutNumerator / payoutDenominator`. For a
  resolved binary market exactly one numerator is non-zero (winner-take-all:
  `[1,0]` or `[0,1]` with denominator `1`), so a complete `[1,2]` redeem returns
  USDC equal to the winning-side balance and burns both sides.
- **Unresolved condition:** before the oracle reports,
  `payoutDenominator[conditionId] == 0`. The canonical Gnosis
  `redeemPositions` executes `require(den > 0, "result for condition not
  received yet")` — **calling `redeemPositions` on an unresolved condition
  reverts.** The vault does NOT need to pre-check resolution for safety; the CTF
  enforces it. (A pre-check buys a clearer custom-error message but is optional.)
- **Resolved condition:** `payoutDenominator > 0`. Redeem succeeds, burns the
  position tokens, emits `PayoutRedemption`, and transfers USDC to the vault.
- **Why owner-callable is safe:** redeem can only move value INTO the vault
  (collateral credited to `msg.sender == vault`) and burns tokens the vault
  already holds. There is no recipient, no leak vector — hence safe for either
  caller (CTFA-03).

**Resolution pre-check decision (Q2):** Recommended — do NOT add a mandatory
`payoutDenominator != 0` pre-check; the CTF already reverts. Optionally the vault
MAY pre-check to surface a dedicated `ConditionNotResolved` error instead of the
CTF's string revert, but this is a cosmetic choice and the mock would then also
need a `payoutDenominator` getter.

## Don't Hand-Roll

| Problem | Don't Build | Use Instead | Why |
|---------|-------------|-------------|-----|
| Splitting USDC into outcome tokens | Custom mint/escrow logic | `conditionalTokens.splitPosition(...)` | The CTF is the canonical, audited primitive; the vault is a thin caller |
| Computing position IDs | Re-derive `getPositionId` | The owner-supplied `yesTokenId`/`noTokenId` already in the `Market` record | Phase 3 references markets by `conditionId`; CTF derives positions internally. On-chain `getPositionId` cross-check is a deferred (Phase 4) hardening |
| Safe ERC-20 allowance | Raw `approve` with manual zero-then-set | `SafeERC20.forceApprove` | OZ5's `forceApprove` is the audited zero-then-set handler for non-standard tokens (USDC.e) |
| Reentrancy protection | Custom mutex / boolean flag | OZ `ReentrancyGuard` `nonReentrant` (already inherited) | Battle-tested; the vault already uses it on withdrawals |
| Accepting CTF-minted ERC-1155 | Custom `onERC1155Received` | Inherited `ERC1155Holder` (already in the vault from Phase 1) | The split mint fires the receiver hook; `ERC1155Holder` already returns the magic value |

**Key insight:** Phase 3 adds almost no new *logic* — it is plumbing. The vault
is a value-preserving forwarder to an audited external primitive. The only
genuinely new logic is the scoped allowance lifecycle and the dual-caller redeem
gate; both are small and must be exact.

## Common Pitfalls

### Pitfall 1: Forgetting the `collateral → CTF` allowance before `splitPosition`
**What goes wrong:** `splitPosition` reverts (`ERC20: insufficient allowance` or
silently for non-reverting USDC paths) because the CTF cannot `transferFrom` the
vault.
**Why it happens:** The allowance is invisible — it is not a parameter of
`splitPosition`; it must have been granted at config time.
**How to avoid:** Grant `collateral.forceApprove(conditionalTokens, max)` as a
side effect of the owner setting BOTH integration addresses (§ Allowance
Management). Unit-test that `collateral.allowance(vault, ctf) == max` after
configuration.
**Warning signs:** `splitPosition` reverts in a unit test even though the vault
holds enough USDC.

### Pitfall 2: Re-approval ordering on reconfiguration
**What goes wrong:** The owner points the vault at a new CTF; the old CTF still
holds a `max` USDC allowance from the vault — a stale grant to a contract the
vault no longer uses.
**Why it happens:** The setter approves the new CTF but never zeroes the old one.
**How to avoid:** On reconfiguration, `forceApprove(oldCtf, 0)` BEFORE
`forceApprove(newCtf, max)`. Unit-test reconfiguration explicitly:
`allowance(vault, oldCtf) == 0` and `allowance(vault, newCtf) == max`.
**Warning signs:** After `setConditionalTokens(newCtf)`,
`collateral.allowance(vault, oldCtf)` is still non-zero.

### Pitfall 3: Trading key splits into a non-whitelisted market (Pitfall 6 from project research)
**What goes wrong:** The trading key converts USDC into outcome tokens for a
market the owner never approved; if that market never resolves, the USDC is
locked — a bounded but real value-loss path.
**Why it happens:** The whitelist gate was applied to CLOB validation only, not
to the CTF entrypoints.
**How to avoid:** Every CTF entrypoint calls `isConditionWhitelisted(conditionId)`
and reverts if false. Mandatory acceptance criterion for CTFA-01/02/03.
**Warning signs:** A unit test shows `splitPosition` succeeding on a
`conditionId` that was never `addMarket`'d.

### Pitfall 4: Reentrancy via the CTF's ERC-1155 mint hook
**What goes wrong:** `splitPosition` makes the CTF mint ERC-1155 to the vault;
each mint fires `onERC1155Received`. A malicious or buggy CTF could re-enter
`splitPosition` / `mergePositions` / a withdrawal before the first call settles.
**Why it happens:** The mint hook fires mid-call, before the vault's call frame
completes.
**How to avoid:** `nonReentrant` on all three CTF entrypoints. The vault already
guards its withdrawals; this extends the same guard. The CTF call is the last
statement before the event (checks-effects-interactions — there is no vault
state to corrupt here, but the guard blocks cross-function reentry).
**Warning signs:** `slither` flags reentrancy; an invariant test detects a
balance inconsistency under a re-entering mock.

### Pitfall 5: `onlyTradingKey` on `redeemPositions` locks the owner out
**What goes wrong:** Applying `onlyTradingKey` to `redeemPositions` makes it
trading-key-ONLY — but CTFA-03 says the owner must also be able to redeem. The
modifier hard-rejects every non-trading-key caller.
**Why it happens:** Reusing the modifier mechanically without re-reading the
requirement.
**How to avoid:** `redeemPositions` uses an inline `msg.sender != tradingKey &&
msg.sender != owner()` gate, not the modifier. A new custom error
(`NotTradingKeyOrOwner`) makes the revert legible. See Pattern 4.
**Warning signs:** A unit test pranking the owner against `redeemPositions`
reverts `NotTradingKey`.

### Pitfall 6: Building the partition as a fixed-size literal
**What goes wrong:** `[1, 2]` written inline is a `uint256[2] memory`; the CTF
expects `uint256[] calldata`. Solidity will not implicitly convert — compile
error, or a subtle wrong-encoding if forced.
**Why it happens:** The literal looks like it should "just work".
**How to avoid:** Build a dynamic `new uint256[](2)` and assign `[0]=1; [1]=2`
(Pattern 2 — exactly `AssetOperations`'s code).
**Warning signs:** `forge build` type-mismatch error on the CTF call.

### Pitfall 7: WTHD-03 enumeration checklist goes stale
**What goes wrong:** Phase 3 adds five new external mutators
(`splitPosition`, `mergePositions`, `redeemPositions`, `setConditionalTokens`,
`setCollateral`) but the inline enumeration in `VaultAccessControl.t.sol`'s
`test_NoGenericCallSurface` and the `test_NoTradingKeyEntrypoint` assertions are
not extended.
**Why it happens:** The checklist is a comment; the compiler does not enforce it.
**How to avoid:** The `VaultAccessControl.t.sol` header explicitly mandates that
*every later phase that adds an entrypoint MUST extend the list and
`test_NoTradingKeyEntrypoint`*. Treat this as a required task. Add the three CTF
entrypoints plus the two setters to the enumeration table; extend
`test_NoTradingKeyEntrypoint` with an assertion that the three CTF entrypoints
move no asset to an external address (value stays in the vault).
**Warning signs:** `grep -c onlyTradingKey src/PolymarketVault.sol` no longer
matches the checklist's stated count.

### Pitfall 8: Whitelist-gate placement relative to the modifier
**What goes wrong:** Checking the whitelist before the `onlyTradingKey` role
check leaks information / wastes gas, or checking it after an external call.
**Why it happens:** Loose ordering.
**How to avoid:** Order is: `onlyTradingKey` modifier (role + pause) →
`nonReentrant` (modifier) → whitelist check (function body, first statement) →
CTF external call → event. The whitelist check is a `view` on the vault's own
storage; it must come before the external CTF call (checks-then-interactions).

## Code Examples

### MockConditionalTokens — minimal offline bookkeeping
```solidity
// src/.. NO — test fixture: test/unit/mocks/MockConditionalTokens.sol
// Purpose: make the vault's split/merge/redeem logic unit-provable offline.
// Real CTF behavior is Phase 7 fork testing.
//
// Design: the mock IS an ERC-1155 (extends OZ ERC1155) so the vault's inherited
// ERC1155Holder receiver hooks are exercised when the mock mints during split.
// It uses deterministic position IDs derived from (conditionId, indexSet).

pragma solidity 0.8.24;

import { ERC1155 } from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IConditionalTokens } from "../../../src/interfaces/IConditionalTokens.sol";

contract MockConditionalTokens is ERC1155, IConditionalTokens {
    // Per-condition resolution state — set by a test-only helper.
    mapping(bytes32 => uint256) public payoutDenominator;          // 0 = unresolved
    mapping(bytes32 => uint256[]) internal _payoutNumerators;

    constructor() ERC1155("") {}

    function _positionId(bytes32 conditionId, uint256 indexSet)
        internal pure returns (uint256)
    {
        return uint256(keccak256(abi.encode(conditionId, indexSet)));
    }

    function splitPosition(
        IERC20 collateralToken, bytes32 /*parentCollectionId*/,
        bytes32 conditionId, uint256[] calldata partition, uint256 amount
    ) external {
        // Pull collateral from the caller (exercises the vault's allowance).
        collateralToken.transferFrom(msg.sender, address(this), amount);
        // Mint `amount` of each outcome position to the caller (the vault).
        for (uint256 i; i < partition.length; ++i) {
            _mint(msg.sender, _positionId(conditionId, partition[i]), amount, "");
        }
    }

    function mergePositions(
        IERC20 collateralToken, bytes32 /*parentCollectionId*/,
        bytes32 conditionId, uint256[] calldata partition, uint256 amount
    ) external {
        // Burn `amount` of each outcome position from the caller.
        for (uint256 i; i < partition.length; ++i) {
            _burn(msg.sender, _positionId(conditionId, partition[i]), amount);
        }
        // Return collateral to the caller.
        collateralToken.transfer(msg.sender, amount);
    }

    function redeemPositions(
        IERC20 collateralToken, bytes32 /*parentCollectionId*/,
        bytes32 conditionId, uint256[] calldata indexSets
    ) external {
        uint256 den = payoutDenominator[conditionId];
        require(den > 0, "result for condition not received yet"); // mirrors Gnosis
        uint256 payout;
        for (uint256 i; i < indexSets.length; ++i) {
            uint256 pid = _positionId(conditionId, indexSets[i]);
            uint256 bal = balanceOf(msg.sender, pid);
            if (bal == 0) continue;
            uint256 num = _payoutNumerators[conditionId][i];
            payout += bal * num / den;
            _burn(msg.sender, pid, bal);
        }
        if (payout > 0) collateralToken.transfer(msg.sender, payout);
    }

    // --- test-only resolution helper (NOT in IConditionalTokens) ---
    function resolve(bytes32 conditionId, uint256[] calldata numerators, uint256 den) external {
        _payoutNumerators[conditionId] = numerators;
        payoutDenominator[conditionId] = den;
    }

    function payoutNumerators(bytes32 conditionId, uint256 index)
        external view returns (uint256)
    {
        return _payoutNumerators[conditionId][index];
    }

    // getConditionId / getCollectionId / getPositionId / prepareCondition /
    // reportPayouts / getOutcomeSlotCount — implement as needed by the interface,
    // or trim the interface to the three action functions + payout views.
}
```

> **Mock fidelity note:** `splitPosition`'s mock pulls collateral via
> `transferFrom` — this is what exercises the vault's scoped allowance, so the
> mock MUST do it (a mock that skips the pull would let an
> allowance-bug regression pass). `mergePositions` / `redeemPositions` burn the
> caller's ERC-1155 and `transfer` collateral OUT of the mock — the mock must be
> pre-funded with USDC for merge/redeem to have collateral to return (in a unit
> test, a prior split deposits exactly that USDC into the mock).

### Two-setter integration config with scoped allowance
```solidity
// In PolymarketVault.sol
using SafeERC20 for IERC20;

IConditionalTokens public conditionalTokens;
IERC20 public collateral;

event ConditionalTokensSet(address indexed previous, address indexed current);
event CollateralSet(address indexed previous, address indexed current);

function setConditionalTokens(address newCtf) external onlyOwner {
    address oldCtf = address(conditionalTokens);
    // Zero the stale allowance from the old CTF first.
    if (oldCtf != address(0) && address(collateral) != address(0)) {
        collateral.forceApprove(oldCtf, 0);
    }
    conditionalTokens = IConditionalTokens(newCtf);
    // Grant the scoped allowance to the new CTF once both addresses are set.
    if (newCtf != address(0) && address(collateral) != address(0)) {
        collateral.forceApprove(newCtf, type(uint256).max);
    }
    emit ConditionalTokensSet(oldCtf, newCtf);
}

function setCollateral(address newCollateral) external onlyOwner {
    address oldCollateral = address(collateral);
    collateral = IERC20(newCollateral);
    // Re-point the allowance: the new collateral has none yet.
    if (newCollateral != address(0) && address(conditionalTokens) != address(0)) {
        IERC20(newCollateral).forceApprove(address(conditionalTokens), type(uint256).max);
    }
    emit CollateralSet(oldCollateral, newCollateral);
}
```

## Runtime State Inventory

> Phase 3 is greenfield code in an existing contract — it adds new functions and
> two new storage slots. It is not a rename/refactor/migration. There is no
> stored data, live-service config, OS state, secret, or build artifact carrying
> a renamed string. **No Runtime State Inventory applies — verified: Phase 3
> introduces `conditionalTokens` and `collateral` as new storage; it renames
> nothing.**

## State of the Art

| Old Approach | Current Approach | Impact |
|--------------|------------------|--------|
| OZ `safeApprove` (deprecated/removed) | OZ5 `forceApprove` | `safeApprove` was removed in OZ5; `forceApprove` is the zero-then-set successor for non-standard tokens — use it for the CTF allowance |
| Hardcoded CTF/collateral addresses as `immutable` | Owner-settable addresses | Project decision (PITFALLS § Tech Debt): hardcoding bricks the vault if Polymarket redeploys; Phase 3 introduces the setters, Phase 6/DEPL-02 completes integration config |

**Deprecated/outdated:** Do not use `safeApprove` (removed in OZ5). Do not use a
fixed-size array literal for the CTF partition (Pitfall 6).

## Assumptions Log

| # | Claim | Section | Risk if Wrong |
|---|-------|---------|---------------|
| A1 | The canonical Gnosis `redeemPositions` reverts (`require(den > 0)`) on an unresolved condition rather than returning silently | Redeem Semantics | LOW — if it does NOT revert, an unresolved redeem would burn nothing and return 0; the vault is still safe (value-preserving). The Phase 7 fork test confirms exact behavior. The mock mirrors the documented `require`. |
| A2 | USDC.e on Polygon reverts on a non-zero→non-zero `approve`, making `forceApprove` (not raw `approve`) the safe choice | Allowance Management | LOW — `forceApprove` is safe regardless; if USDC turns out tolerant, `forceApprove` still works. No downside to the conservative choice. |
| A3 | `mergePositions` / `redeemPositions` need no ERC-20 allowance (CTF burns the caller's own ERC-1155 and `transfer`s collateral out) | Standard Stack, Pattern 3 | LOW — verified against the `IConditionalTokens` natspec ("merges CTF tokens into the underlying collateral") and the canonical Gnosis contract; the CTF holds the collateral and `transfer`s it, no `transferFrom`. |

**Note:** A1–A3 are LOW-risk and verified against the cloned interface + the
canonical Gnosis contract; they are flagged for the Phase 7 fork test, which is
the authoritative confirmation of real-CTF behavior.

## Open Questions (RESOLVED)

1. **RESOLVED: One combined setter vs. two separate setters.**
   CONTEXT explicitly leaves this to Claude's discretion. **Recommendation: two
   separate setters** (`setConditionalTokens`, `setCollateral`) — they mirror the
   granular `setTradingKey` precedent and keep each event/error focused. The
   allowance-management snippet above handles the "other address still zero"
   branch cleanly. If the planner prefers atomic allowance management, a combined
   `setIntegration(address ctf, address collateral)` is equally acceptable and
   removes the deferred-approval branch. Either satisfies the locked decisions.

2. **RESOLVED: Should `redeemPositions` pre-check resolution?**
   No mandatory pre-check is needed — the CTF itself reverts on an unresolved
   condition (`require(payoutDenominator > 0)`). **Recommendation: do not add a
   pre-check** (keeps the vault thin); the CTF's revert is sufficient for safety.
   Optionally a cosmetic `payoutDenominator(conditionId) != 0` pre-check with a
   dedicated `ConditionNotResolved` error improves the revert message — the
   planner may include it; if so, the `IConditionalTokens` interface and the mock
   both need the `payoutDenominator` getter (the mock has it anyway).

3. **RESOLVED: Should split/merge reject a zero `amount`?**
   A zero-amount split/merge is a no-op that wastes gas and emits a meaningless
   event. **Recommendation: add a `ZeroAmount` custom error guard** at the top of
   `splitPosition` and `mergePositions` — cheap, and prevents noise events. Not
   strictly required (the CTF tolerates zero), so this is discretionary.

4. **RESOLVED: Reuse `MarketNotWhitelisted` or add a new error for the CTF gate?**
   `MarketNotWhitelisted` already exists (Phase 2, used by `removeMarket`).
   **Recommendation: reuse it** — the semantics are identical ("this conditionId
   is not on the whitelist"). Keeps the error surface minimal. A dedicated
   `ConditionNotWhitelisted` is acceptable if the planner wants per-call-site
   error granularity, but reuse is the simpler default.

5. **RESOLVED: Does `paused` block an owner-initiated `redeemPositions`?**
   Consistent with the Phase 1 decision (pause never locks the owner out of fund
   recovery; redeem IS a recovery action), **`paused` blocks the trading-key
   redeem path only**. The inline gate checks `paused` only when `msg.sender ==
   tradingKey` (Pattern 4). An owner redeem succeeds while paused. This must be
   an explicit unit-test assertion.

## Environment Availability

| Dependency | Required By | Available | Version | Fallback |
|------------|------------|-----------|---------|----------|
| Foundry `forge` | build + unit/invariant tests | ✓ | 1.2.2 | — |
| solc | compilation | ✓ | 0.8.24 (cached) | — |
| `openzeppelin-contracts` | SafeERC20, ReentrancyGuard, ERC1155, IERC20 | ✓ | 5.1.0 (`lib/`) | — |
| `forge-std` | test base | ✓ | 1.16.1 (`lib/`) | — |
| Cloned Polymarket source | `IConditionalTokens` signature reference | ✓ | `/tmp/poly-research/ctf-exchange/` | — |
| Polygon RPC (fork tests) | real-CTF integration | ✗ | — | Phase 7 only — out of scope; write nothing under `test/integration/` this phase |

**Missing dependencies with no fallback:** none — Phase 3 is fully offline.
**Missing dependencies with fallback:** Polygon RPC is unavailable in this
environment; real-CTF behavior is deferred to Phase 7 fork tests by design. The
`MockConditionalTokens` is the offline substitute.

## Validation Architecture

> `workflow.nyquist_validation: true` in `.planning/config.json` — this section
> is included.

### Test Framework
| Property | Value |
|----------|-------|
| Framework | Foundry `forge-std` `Test` (forge 1.2.2) |
| Config file | `foundry.toml` (default profile; `no_match_path = "test/integration/**"`) |
| Quick run command | `forge test --match-path "test/unit/VaultCtfActions.t.sol"` |
| Full suite command | `forge test` (unit + invariant; excludes integration) |

### Phase Requirements → Test Map
| Req ID | Behavior | Test Type | Automated Command | File Exists? |
|--------|----------|-----------|-------------------|-------------|
| CTFA-01 | Trading key `splitPosition` decreases vault USDC by `amount`, increases both outcome-token balances by `amount` | unit | `forge test --mt test_Split_TradingKeyConvertsCollateral` | ❌ Wave 0 |
| CTFA-01 | `splitPosition` reverts for a non-whitelisted `conditionId` | unit | `forge test --mt test_Split_NonWhitelistedReverts` | ❌ Wave 0 |
| CTFA-01 | `splitPosition` reverts when called by owner or attacker (non-trading-key) | unit | `forge test --mt test_Split_NonTradingKeyReverts` | ❌ Wave 0 |
| CTFA-01 | `splitPosition` reverts while `paused` | unit | `forge test --mt test_Split_PausedReverts` | ❌ Wave 0 |
| CTFA-01 | `splitPosition` emits `PositionsSplit(conditionId, amount)` | unit | `forge test --mt test_Split_EmitsEvent` | ❌ Wave 0 |
| CTFA-02 | `mergePositions` is the exact inverse of split — round-trip leaves balances unchanged | unit | `forge test --mt test_Merge_IsInverseOfSplit` | ❌ Wave 0 |
| CTFA-02 | `mergePositions` reverts non-whitelisted / non-trading-key / paused | unit | `forge test --mt test_Merge_Gates` | ❌ Wave 0 |
| CTFA-02 | `mergePositions` emits `PositionsMerged` | unit | `forge test --mt test_Merge_EmitsEvent` | ❌ Wave 0 |
| CTFA-03 | `redeemPositions` of a resolved condition returns payout USDC to the vault, burns positions | unit | `forge test --mt test_Redeem_ResolvedReturnsCollateral` | ❌ Wave 0 |
| CTFA-03 | `redeemPositions` callable by the OWNER (owner is not blocked) | unit | `forge test --mt test_Redeem_OwnerMayCall` | ❌ Wave 0 |
| CTFA-03 | `redeemPositions` callable by the trading key; reverts for an attacker | unit | `forge test --mt test_Redeem_CallerGate` | ❌ Wave 0 |
| CTFA-03 | `redeemPositions` of an UNRESOLVED condition reverts | unit | `forge test --mt test_Redeem_UnresolvedReverts` | ❌ Wave 0 |
| CTFA-03 | `redeemPositions` reverts non-whitelisted; trading-key path reverts while paused; OWNER path succeeds while paused | unit | `forge test --mt test_Redeem_Gates` | ❌ Wave 0 |
| (config) | `collateral.allowance(vault, ctf) == type(uint256).max` after both addresses configured | unit | `forge test --mt test_Config_GrantsScopedAllowance` | ❌ Wave 0 |
| (config) | Reconfiguring the CTF zeroes the OLD CTF's allowance and max-approves the new one | unit | `forge test --mt test_Config_ReapprovalZeroesOldCtf` | ❌ Wave 0 |
| (config) | `setConditionalTokens` / `setCollateral` revert for a non-owner (trading key, attacker) | unit | `forge test --mt test_Config_NonOwnerReverts` | ❌ Wave 0 |
| WTHD-03 | The three CTF entrypoints move no asset to an external address — value stays in the vault | unit | `forge test --mt test_NoTradingKeyEntrypoint` | ✅ extend `VaultAccessControl.t.sol` |
| T9 | `splitPosition` is `nonReentrant` — a re-entering CTF mock cannot reenter | unit/invariant | `forge test --mt test_Split_NonReentrant` | ❌ Wave 0 (optional) |
| value-conservation | No trading-key split/merge sequence reduces total vault economic value (USDC + complete sets) | invariant | `forge test --match-path "test/invariant/CtfValueConservation*"` | ❌ Wave 0 (optional, per CONTEXT § Specifics) |

### Sampling Rate
- **Per task commit:** `forge test --match-path "test/unit/VaultCtfActions.t.sol"`
  (the targeted unit suite — sub-second).
- **Per wave merge:** `forge test` (full offline suite — unit + invariant; the
  extended `VaultAccessControl.t.sol` and any new invariant run here too).
- **Phase gate:** `forge test` fully green, plus `forge build` clean, before
  `/gsd-verify-work`. Fork/integration suite is NOT run in this phase (Phase 7).

### Wave 0 Gaps
- [ ] `test/unit/mocks/MockConditionalTokens.sol` — the offline CTF mock
      (ERC-1155 + ERC-20 bookkeeping; `resolve()` test helper). **Blocks every
      CTFA test** — must land first.
- [ ] `src/interfaces/IConditionalTokens.sol` — the project interface
      (signatures copied from the cloned source). Blocks both the vault code and
      the mock.
- [ ] `test/unit/VaultCtfActions.t.sol` — the split/merge/redeem + config unit
      suite covering CTFA-01..03 and the allowance lifecycle.
- [ ] `test/unit/VaultAccessControl.t.sol` — EXTEND: add the five new external
      mutators to the inline enumeration table and extend
      `test_NoTradingKeyEntrypoint` with the three CTF entrypoints (assert no
      external recipient).
- [ ] (optional) `test/invariant/CtfValueConservation.invariant.t.sol` +
      `test/invariant/handlers/CtfHandler.sol` — the value-conservation
      invariant suggested in CONTEXT § Specifics.
- Framework install: none — `forge` and all `lib/` dependencies are installed.

## Security Domain

> `security_enforcement: true`, `security_asvs_level: 1` in config — this
> section is included. Phase 3 is an on-chain smart-contract phase; the relevant
> ASVS categories are interpreted for the EVM/custody context.

### Applicable ASVS Categories

| ASVS Category | Applies | Standard Control |
|---------------|---------|-----------------|
| V2 Authentication | yes | Role gates: `onlyTradingKey` (split/merge), inline trading-key-OR-owner gate (redeem), `onlyOwner` (the two setters). No EOA can act outside its role. |
| V3 Session Management | no | No sessions — stateless on-chain calls authenticated per-tx by `msg.sender`. |
| V4 Access Control | yes | Whitelist gate on every CTF entrypoint (`isConditionWhitelisted`); the trading key has no path to the integration-address setters or to grant an allowance (T7). Value-preservation: no entrypoint takes a recipient (T1/WTHD-03). |
| V5 Input Validation | yes | `conditionId` validated against the whitelist; recommended `ZeroAmount` guard on split/merge (Q3); the CTF itself validates the partition and the resolution state. |
| V6 Cryptography | no | No new cryptography in this phase (EIP-712 / EIP-1271 is Phase 4). |

### Known Threat Patterns for the EVM custody / CTF stack

| Pattern | STRIDE | Standard Mitigation |
|---------|--------|---------------------|
| Trading key drains value via a CTF entrypoint with an external recipient (T1) | Elevation of Privilege | No CTF entrypoint takes a recipient; the CTF mints/returns only to `msg.sender` (the vault). Extended `test_NoTradingKeyEntrypoint` asserts it. |
| Trading key splits into an attacker-chosen unresolvable market (T2) | Tampering / DoS | `isConditionWhitelisted` gate on every CTF entrypoint — first consumer of the Phase 2 whitelist. |
| Trading key grants a USDC allowance to an attacker (T7) | Elevation of Privilege | The vault has no trading-key `approve` path; the only allowance is `collateral → conditionalTokens`, granted only as a side effect of an owner-only setter. |
| Reentrancy via the CTF's ERC-1155 mint hook during `splitPosition` (T9) | Tampering | `nonReentrant` on all three CTF entrypoints; checks-effects-interactions (whitelist read before the external call). |
| Stale `max` allowance to a decommissioned CTF after reconfiguration | Tampering | `forceApprove(oldCtf, 0)` before approving the new CTF — explicit zeroing on every reconfiguration. |
| Owner locked out of fund recovery by emergency pause | Denial of Service | `paused` gates the trading-key paths only; owner-initiated `redeemPositions` succeeds while paused (Pattern 4, Q5). |

## Sources

### Primary (HIGH confidence)
- `/tmp/poly-research/ctf-exchange/src/exchange/interfaces/IConditionalTokens.sol`
  — exact `splitPosition` / `mergePositions` / `redeemPositions` /
  `payoutNumerators` / `payoutDenominator` / `getPositionId` signatures and
  natspec.
- `/tmp/poly-research/ctf-exchange/src/exchange/mixins/AssetOperations.sol` —
  Polymarket's own Exchange building the `[1,2]` binary partition and calling
  `splitPosition` / `mergePositions` (`_mint` / `_merge`); `parentCollectionId =
  bytes32(0)`.
- `/tmp/poly-research/ctf-exchange/src/exchange/libraries/TransferHelper.sol` —
  how Polymarket transfers collateral / CTF tokens (reference for the mock).
- `/tmp/poly-research/ctf-exchange/artifacts/ConditionalTokens.json` — the CTF
  ABI: `PositionSplit` / `PositionsMerge` / `PayoutRedemption` event shapes;
  confirmed `redeemPositions` last param is `indexSets`.
- `src/PolymarketVault.sol` — the contract being extended: `Ownable2Step`,
  `ERC1155Holder`, `ReentrancyGuard`, `using SafeERC20`, the unused
  `onlyTradingKey` modifier, `isConditionWhitelisted`, the `Market` record.
- `test/unit/VaultAccessControl.t.sol` / `VaultWhitelist.t.sol` /
  `test/invariant/handlers/*` — existing test conventions and the extensible
  WTHD-03 enumeration guard.
- `.planning/research/PITFALLS.md` — project pitfall catalogue (Pitfall 5
  reentrancy, Pitfall 6 split-into-non-whitelisted, integration-gotchas CTF
  approval).
- `.planning/research/ARCHITECTURE.md` — `IConditionalTokens` interface
  placement, narrow-typed-entrypoint pattern.

### Secondary (MEDIUM confidence)
- Canonical Gnosis `ConditionalTokens.sol` behavior (the interface natspec
  references `github.com/gnosis/conditional-tokens-contracts`) — `redeemPositions`
  `require(payoutDenominator > 0)` on an unresolved condition; payout =
  `balance * numerator / denominator`. Verified against the interface natspec
  and the cloned ABI; authoritative confirmation is the Phase 7 fork test.

### Tertiary (LOW confidence)
- None — no WebSearch was used (no network); all claims trace to cloned source
  or the installed `lib/` dependencies.

## Metadata

**Confidence breakdown:**
- Standard stack: HIGH — all dependencies installed and verified; CTF call
  shapes copied verbatim from cloned Polymarket source.
- Architecture: HIGH — `AssetOperations.sol` is the exact reference for the
  binary-partition split/merge pattern; the vault is a thin forwarder.
- Pitfalls: HIGH — reentrancy, whitelist-gate, and approval pitfalls verified
  against `PITFALLS.md` and the cloned source; the `onlyTradingKey`-locks-owner
  pitfall verified against the Phase 1 modifier definition.
- Redeem semantics: MEDIUM-HIGH — `redeemPositions` signature and `indexSets`
  verified; the unresolved-revert behavior is verified against the canonical
  Gnosis contract's documented `require` and flagged for Phase 7 fork
  confirmation (Assumption A1).

**Research date:** 2026-05-23
**Valid until:** 2026-06-22 (stable — on-chain interfaces and installed
dependencies do not move; the Phase 7 fork test is the only outstanding
verification).
