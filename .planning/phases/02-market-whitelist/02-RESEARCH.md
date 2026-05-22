# Phase 2: Market Whitelist - Research

**Researched:** 2026-05-23
**Domain:** Solidity — owner-governed market whitelist on an immutable custody vault (Polymarket CTF data model)
**Confidence:** HIGH (extends an existing contract; the Polymarket `Registry` mixin is the verified reference design)

<user_constraints>
## User Constraints (from CONTEXT.md)

### Locked Decisions

- **Extend** `src/PolymarketVault.sol` — add whitelist storage, admin functions, query helpers. Do NOT create a separate contract (the whitelist is vault state; the vault is immutable + single-contract per the locked design).
- **Market model.** A Polymarket binary market is a CTF `conditionId` (`bytes32`) with two complementary outcome ERC-1155 tokens (YES / NO `positionId`s, `uint256`). The owner supplies all three when whitelisting — the owner is the trusted party and verifies the token IDs correspond to the condition off-chain. Deriving `positionId`s on-chain is Phase 3 territory; Phase 2 takes them as owner-supplied inputs.
- **Storage:**
  - A `Market` record per `conditionId` — its two token IDs and an `active` flag (or presence in a mapping).
  - A reverse index `tokenId → conditionId` so a trading path holding only a `tokenId` (CLOB orders reference `tokenId`) can resolve and check its market.
- **Owner admin (owner-only, `onlyOwner`):**
  - `addMarket(bytes32 conditionId, uint256 yesTokenId, uint256 noTokenId)` — whitelists the market. Reject: zero `conditionId`, duplicate active market, a `tokenId` already mapped to a different condition, `yesTokenId == noTokenId`.
  - `removeMarket(bytes32 conditionId)` — de-whitelists; the market's token IDs must also stop resolving as whitelisted. Reject removing a non-whitelisted market.
- **Query helpers (public `view`):**
  - `isConditionWhitelisted(bytes32 conditionId) returns (bool)`
  - `isTokenWhitelisted(uint256 tokenId) returns (bool)`
  - `marketOf(uint256 tokenId) returns (bytes32 conditionId)` (or expose the `Market` record) — later phases need the reverse lookup.
- **The trading key can NEVER modify the whitelist.** Only the owner. No trading-key-callable whitelist mutator exists.
- **Events:** `MarketWhitelisted(conditionId, yesTokenId, noTokenId)`, `MarketRemoved(conditionId)`.
- The whitelist functions are pure admin/config — they are NOT gated by the emergency `paused` flag (pause gates trading, not owner configuration).

### Claude's Discretion

- Exact `Market` struct field layout and storage slot packing.
- Whether `marketOf` exposes the full `Market` record or just `conditionId` (CONTEXT.md says "or expose the `Market` record").
- Whether `active` is a struct field or presence is encoded by a non-zero `conditionId` in the reverse index.
- Custom-error names and exact NatSpec wording (must match the existing contract's style).
- Test file name and split of test cases across files within `test/unit/`.

### Deferred Ideas (OUT OF SCOPE)

- On-chain cross-check that owner-supplied token IDs actually derive from the `conditionId` — deferred to Phase 3 (needs CTF collection-id math).
- Trading paths consuming the whitelist — Phase 3 (CTF split/merge/redeem) and Phase 4 (CLOB / EIP-1271).
- Auto-cancel of open orders on de-whitelist — Phase 4/5. Phase 2 only **documents** the obligation.
</user_constraints>

<phase_requirements>
## Phase Requirements

| ID | Description | Research Support |
|----|-------------|------------------|
| WHTL-01 | The owner can add a market (conditionId and its outcome token IDs) to the tradeable whitelist | `addMarket(bytes32,uint256,uint256)` `onlyOwner` — writes the `Market` record + two reverse-index entries; emits `MarketWhitelisted`. Rejection set verified against Polymarket's `Registry._registerToken` (zero-id, equal-id, already-registered all rejected there too). See Standard Stack + Architecture Patterns. |
| WHTL-02 | The owner can remove a market from the whitelist | `removeMarket(bytes32)` `onlyOwner` — deletes the `Market` record AND both reverse-index entries so no handle resolves; emits `MarketRemoved`. Reverts on a non-whitelisted condition. See Pitfall 1 (orphaned reverse index) and Pitfall 4. |
| WHTL-03 | Any trading-key action referencing a market not on the whitelist is rejected | Phase 2 builds only the *query surface* (`isConditionWhitelisted`, `isTokenWhitelisted`, `marketOf`) that Phase 3/4 trading paths call. The infallible-check guarantee is structural: the query returns `false`/zero for any input the owner did not add. Enforcement *inside* trading paths is Phase 3/4. See "WHTL-03 scope note" below. |

**WHTL-03 scope note:** REQUIREMENTS.md maps WHTL-03 to Phase 2, but CONTEXT.md "Out of scope" explicitly defers the *consuming* trading paths to Phase 3/4. Phase 2 satisfies WHTL-03 by delivering a query surface that is (a) impossible for the trading key to influence and (b) returns a safe default (`false`) for every non-whitelisted input. The plan should state this split in the SUMMARY so the traceability matrix is not misread as "trading enforcement shipped in Phase 2."
</phase_requirements>

## Summary

Phase 2 adds an owner-governed market whitelist to the existing `PolymarketVault` contract. This is a small, well-bounded extension: a struct mapping keyed by `conditionId`, a reverse-index mapping `tokenId → conditionId`, two `onlyOwner` admin functions, three public `view` helpers, two events, and a handful of custom errors. No new external dependency, no new contract, no network calls. Fully offline unit-testable.

The design has a high-confidence reference: Polymarket's own `CTFExchange` solves the identical problem with its `Registry` mixin (`/tmp/poly-research/ctf-exchange/src/exchange/mixins/Registry.sol`). The Exchange maintains `mapping(uint256 tokenId => OutcomeToken { uint256 complement; bytes32 conditionId })` and uses it to resolve a CLOB `Order.tokenId` back to its market. `[VERIFIED: /tmp/poly-research/ctf-exchange/src/exchange/mixins/Trading.sol]` confirms `Order.tokenId` is the *only* market handle a CLOB order carries — `Trading.sol` calls `getConditionId(order.tokenId)` to find the market for mint/merge. Phase 4's whitelist check therefore *must* go through a `tokenId → conditionId` reverse index; this is not optional, and Phase 2 must build it.

The whitelist is the structural defense against threat T2 (attacker-created shady markets). The two correctness properties that matter: (1) the trading key has zero callable path to mutate the whitelist set, and (2) removal must clear *every* handle — the `conditionId` record AND both reverse-index entries — so a de-whitelisted market's token IDs stop resolving as whitelisted. A partial delete that leaves an orphaned reverse-index entry is the single most likely correctness bug in this phase (Pitfall 1).

**Primary recommendation:** Mirror Polymarket's `Registry` mixin structure — `mapping(bytes32 => Market)` plus `mapping(uint256 => bytes32)` reverse index. Reuse Polymarket's exact rejection set in `addMarket` (`_registerToken` rejects zero-id, equal token IDs, and already-registered tokens — verified in source). Delete all three storage entries in `removeMarket`. Mirror `VaultAccessControl.t.sol`'s owner-vs-non-owner revert pattern and extend its WTHD-03 enumeration checklist with the two new admin selectors.

## Architectural Responsibility Map

| Capability | Primary Tier | Secondary Tier | Rationale |
|------------|-------------|----------------|-----------|
| Whitelist storage (which markets are tradeable) | Vault contract state | — | The vault is the single immutable contract; the whitelist is vault state per the locked single-contract design |
| Whitelist mutation (add/remove market) | Vault — `onlyOwner` admin | — | Owner is the trusted party; trading key must have zero mutation path (threat T2) |
| Whitelist query (`isConditionWhitelisted` / `isTokenWhitelisted` / `marketOf`) | Vault — public `view` | Consumed by Phase 3/4 trading paths | Read surface must be `staticcall`-safe and callable by any later trading path |
| Off-chain verification that token IDs match the condition | Owner (off-chain, human) | — | Deriving positionIds on-chain needs CTF collection-id curve math — deferred to Phase 3; Phase 2 trusts the owner-supplied triple |
| Open-order cancellation on de-whitelist | Owner action (Phase 4 `cancelOrder` / Phase 5) | — | Phase 2 only records the obligation in NatSpec/SUMMARY — no code |

## Standard Stack

### Core

| Library | Version | Purpose | Why Standard |
|---------|---------|---------|--------------|
| Solidity | 0.8.24 | Contract language | Pinned by the existing `src/PolymarketVault.sol` pragma; `evm_version = "paris"` per CLAUDE.md |
| OpenZeppelin `Ownable` / `Ownable2Step` | v5.1.0 | `onlyOwner` modifier + `OwnableUnauthorizedAccount` error | Already inherited by `PolymarketVault`; the whitelist admin functions reuse the established `onlyOwner` gate `[VERIFIED: lib/openzeppelin-contracts/contracts/access/Ownable.sol:26,48]` |
| forge-std `Test` | v1.16.1 | Unit-test base | Already used by `VaultAccessControl.t.sol` |

**No new dependency.** Phase 2 is a pure extension of the existing contract using libraries already in `lib/`. The "Package Legitimacy Audit" section is omitted — no external package is installed.

### Supporting

| Library | Version | Purpose | When to Use |
|---------|---------|---------|-------------|
| `test/unit/mocks/MockERC20.sol`, `MockERC1155.sol` | existing | Funding the vault in tests | Only if a whitelist test also exercises a withdrawal path; pure whitelist tests need no mock `[VERIFIED: test/unit/mocks/ directory listing]` |

### Alternatives Considered

| Instead of | Could Use | Tradeoff |
|------------|-----------|----------|
| `struct Market` with explicit `active` bool | Encode presence via non-zero `conditionId` in the reverse index + non-zero token IDs in the struct | Saves one storage write per add and one slot. But a struct re-add after removal would need careful zeroing; an explicit `active` (or `delete`-based presence check) is clearer and the gas delta is negligible for an owner-only admin function. Recommendation: use `delete`-based presence — see Pattern 1. |
| Two reverse-index mappings (one per outcome) | Single `mapping(uint256 => bytes32)` covering both YES and NO token IDs | A single mapping is correct and simpler — YES and NO are distinct `uint256` keys; both point at the same `conditionId`. This is exactly Polymarket's `Registry` design. Use the single mapping. |
| Enumerable set (`EnumerableSet`) of conditionIds | Plain mapping | An enumerable set adds gas and code for on-chain iteration that no Phase 2 requirement needs. Off-chain monitoring uses the `MarketWhitelisted`/`MarketRemoved` events to reconstruct the set. Do NOT add `EnumerableSet`. |

**Installation:** None — no package install. `forge build` against existing `lib/` submodules.

## Architecture Patterns

### System Architecture Diagram

```
  Owner EOA (withdrawal key, trusted)
       │
       │ addMarket(conditionId, yesTokenId, noTokenId)   ──┐
       │ removeMarket(conditionId)                         │ onlyOwner gate
       ▼                                                   │ (reverts OwnableUnauthorizedAccount
  ┌─────────────────────────────────────────────────┐      │  for any non-owner, incl. trading key)
  │              PolymarketVault                     │ ◄────┘
  │                                                  │
  │   markets:  mapping(bytes32 conditionId          │   ── add: write Market + 2 reverse entries
  │                     => Market {                  │   ── remove: delete Market + 2 reverse entries
  │                          uint256 yesTokenId;     │
  │                          uint256 noTokenId;      │
  │                     })                           │
  │                                                  │
  │   tokenToCondition: mapping(uint256 tokenId      │   ◄── reverse index: CLOB Order.tokenId
  │                             => bytes32)          │       resolves to its market here
  │                                                  │
  │   ── emits MarketWhitelisted / MarketRemoved ────┼──► off-chain monitoring
  └───────────────────┬──────────────────────────────┘
                      │ public view query surface
                      │   isConditionWhitelisted(conditionId) -> bool
                      │   isTokenWhitelisted(tokenId)         -> bool
                      │   marketOf(tokenId)                   -> bytes32
                      ▼
        Phase 3 (CTF split/merge) ── Phase 4 (CLOB isValidSignature)
        will CALL these helpers; Phase 2 only builds the surface.
```

### Recommended Project Structure

No new files for the contract — Phase 2 edits `src/PolymarketVault.sol` in place.

```
src/
└── PolymarketVault.sol          # EDIT: add whitelist storage, admin fns, query helpers, events, errors
test/
└── unit/
    ├── VaultAccessControl.t.sol # EDIT: extend the WTHD-03 enumeration checklist + test_NoTradingKeyEntrypoint
    └── VaultWhitelist.t.sol     # NEW: add/remove/query + access-control tests for the whitelist
test/
└── invariant/
    └── (existing or new)        # OPTIONAL: invariant "trading key cannot change the whitelist set"
```

### Pattern 1: Reverse-Index Whitelist (mirror Polymarket `Registry`)

**What:** A market record keyed by `conditionId`, plus a `tokenId → conditionId` reverse index covering both outcome tokens. Presence is encoded by a non-zero `conditionId` in the reverse index and a non-zero token id in the `Market` struct — `delete` clears both to the zero value.

**When to use:** Always for this phase — it is the locked design and the verified Polymarket pattern.

**Reference (Polymarket's own implementation of the identical problem):**
```solidity
// Source: /tmp/poly-research/ctf-exchange/src/exchange/mixins/Registry.sol  [VERIFIED]
struct OutcomeToken { uint256 complement; bytes32 conditionId; }
mapping(uint256 => OutcomeToken) public registry;

function _registerToken(uint256 token0, uint256 token1, bytes32 conditionId) internal {
    if (token0 == token1 || (token0 == 0 || token1 == 0)) revert InvalidTokenId();
    if (registry[token0].complement != 0 || registry[token1].complement != 0) revert AlreadyRegistered();
    registry[token0] = OutcomeToken({complement: token1, conditionId: conditionId});
    registry[token1] = OutcomeToken({complement: token0, conditionId: conditionId});
    // emits TokenRegistered(token0, token1, conditionId) twice
}
```

**Phase 2 adaptation** (illustrative — match the existing contract's NatSpec/error style):
```solidity
struct Market {
    uint256 yesTokenId;
    uint256 noTokenId;
}

/// @notice Whitelisted markets keyed by CTF conditionId. A zero yesTokenId
///         (and noTokenId) means the conditionId is not whitelisted.
mapping(bytes32 => Market) public markets;

/// @notice Reverse index: outcome tokenId -> its market's conditionId.
///         A zero value means the tokenId is not whitelisted.
mapping(uint256 => bytes32) public tokenToCondition;

function addMarket(bytes32 conditionId, uint256 yesTokenId, uint256 noTokenId)
    external onlyOwner
{
    if (conditionId == bytes32(0)) revert ZeroConditionId();
    if (yesTokenId == 0 || noTokenId == 0) revert ZeroTokenId();
    if (yesTokenId == noTokenId) revert DuplicateTokenId();
    if (markets[conditionId].yesTokenId != 0) revert MarketAlreadyWhitelisted();
    if (tokenToCondition[yesTokenId] != bytes32(0)
        || tokenToCondition[noTokenId] != bytes32(0)) revert TokenAlreadyMapped();

    markets[conditionId] = Market({ yesTokenId: yesTokenId, noTokenId: noTokenId });
    tokenToCondition[yesTokenId] = conditionId;
    tokenToCondition[noTokenId]  = conditionId;
    emit MarketWhitelisted(conditionId, yesTokenId, noTokenId);
}

function removeMarket(bytes32 conditionId) external onlyOwner {
    Market memory m = markets[conditionId];
    if (m.yesTokenId == 0) revert MarketNotWhitelisted();
    delete tokenToCondition[m.yesTokenId];   // clear BOTH reverse entries
    delete tokenToCondition[m.noTokenId];
    delete markets[conditionId];
    emit MarketRemoved(conditionId);
}

function isConditionWhitelisted(bytes32 conditionId) public view returns (bool) {
    return markets[conditionId].yesTokenId != 0;
}
function isTokenWhitelisted(uint256 tokenId) public view returns (bool) {
    return tokenToCondition[tokenId] != bytes32(0);
}
function marketOf(uint256 tokenId) public view returns (bytes32) {
    return tokenToCondition[tokenId];
}
```

### Pattern 2: Owner-Only Admin, Not Pause-Gated

**What:** Both `addMarket` and `removeMarket` carry `onlyOwner` and nothing else — no `nonReentrant` (no external calls, no token transfers), no `paused` check.

**When to use:** Always. Per CONTEXT.md, whitelist mutation is owner configuration; the emergency `paused` flag gates trading-key actions only. The existing `setTradingKey`/`pause`/`unpause` admin functions are the precedent — none is pause-gated `[VERIFIED: src/PolymarketVault.sol:93-116]`.

**Why no `nonReentrant`:** `addMarket`/`removeMarket` make no external call. The existing `nonReentrant` usages are on the withdrawal functions because `safeTransfer`/`safeTransferFrom` invoke recipient hooks. Whitelist mutation touches only the vault's own storage — adding `nonReentrant` would be dead weight.

### Pattern 3: Events for Off-Chain Reconstruction

**What:** Emit `MarketWhitelisted(bytes32 indexed conditionId, uint256 yesTokenId, uint256 noTokenId)` and `MarketRemoved(bytes32 indexed conditionId)`. Index `conditionId` so monitors can filter by market.

**When to use:** Always — the whitelist set is intentionally not enumerable on-chain (no `EnumerableSet`); the canonical off-chain view is reconstructed from these events. Match the existing event style in `src/PolymarketVault.sol` (e.g. `TradingKeyRotated` indexes addresses).

### Anti-Patterns to Avoid

- **Partial delete on removal:** Deleting only `markets[conditionId]` and forgetting the two `tokenToCondition` entries leaves the token IDs resolving as whitelisted forever. This is Pitfall 1 — the most likely correctness bug. `removeMarket` MUST delete all three entries.
- **Reading token IDs after `delete markets[conditionId]`:** Copy the `Market` into memory *before* deleting it, then use the memory copy to clear the reverse index. The illustrative code does this (`Market memory m = ...`).
- **Adding an `EnumerableSet`:** No Phase 2 requirement needs on-chain iteration; it is gas and audit surface for nothing. Use events.
- **Gating whitelist mutation behind `paused`:** Pause gates trading. The owner must be able to whitelist/de-whitelist during an incident.
- **Trusting `markets[conditionId]` zero-check on a zero conditionId:** `addMarket` rejects `conditionId == bytes32(0)` first, so `isConditionWhitelisted(bytes32(0))` correctly returns `false` (the zero key can never hold a non-zero `yesTokenId`). Keep the explicit `ZeroConditionId` reject anyway — it makes the precondition self-documenting and gives a precise revert.

## Don't Hand-Roll

| Problem | Don't Build | Use Instead | Why |
|---------|-------------|-------------|-----|
| Owner authorization | A custom `require(msg.sender == owner)` | The inherited OZ `onlyOwner` modifier | `PolymarketVault` already inherits `Ownable2Step`; the established admin functions all use `onlyOwner` — consistency and audited behavior `[VERIFIED: src/PolymarketVault.sol:93]` |
| `tokenId → conditionId` resolution design | An invented mapping shape | Mirror Polymarket's `Registry` mixin layout | Polymarket already shipped and audited the exact pattern; deviating invites a reverse-index bug `[VERIFIED: ctf-exchange/src/exchange/mixins/Registry.sol]` |
| Add-time rejection set | A guessed set of input checks | Copy Polymarket `_registerToken`'s checks (zero-id, equal-id, already-registered) | These are the checks a security-audited contract uses for the identical operation; CONTEXT.md's required rejection set is a strict superset (it adds zero-conditionId and duplicate-active-market) `[VERIFIED: ctf-exchange/src/exchange/mixins/Registry.sol:41-43]` |
| On-chain whitelist enumeration | An `EnumerableSet` + getter | Emit events; reconstruct off-chain | No requirement needs it; events are the standard off-chain source of truth |

**Key insight:** Phase 2's whitelist is structurally the same data structure as Polymarket's own `CTFExchange.Registry` — both answer "given a CLOB `Order.tokenId`, what market is this?" The Exchange registers tokens via a permissioned operator; the vault registers them via the owner. Copy the storage shape and the rejection logic; the only deltas are the access gate (`onlyOwner` vs operator) and CONTEXT.md's two extra rejections.

## Runtime State Inventory

> Phase 2 is greenfield within the contract (new storage, never deployed yet) — not a rename/refactor. This section is included for completeness; all categories are empty.

| Category | Items Found | Action Required |
|----------|-------------|------------------|
| Stored data | None — the vault is not yet deployed to any network; this milestone is pre-deployment. Phase 2 adds *new* storage slots to an in-development contract. | None |
| Live service config | None — no external service holds whitelist state. | None |
| OS-registered state | None. | None |
| Secrets/env vars | None — `addMarket`/`removeMarket` take no secrets; integration addresses are not pinned until Phase 6 (DEPL-02). | None |
| Build artifacts | `forge build` artifacts in `out/` regenerate on every build — no stale-artifact risk. | None |

**Storage-layout note (not a runtime-state item, but plan-relevant):** The new mappings append storage slots to `PolymarketVault`. The contract has no proxy and is not yet deployed, so there is no storage-layout-compatibility constraint. Append the new state after the existing `tradingKey`/`paused` declarations; order is free.

## Common Pitfalls

### Pitfall 1: Orphaned Reverse-Index Entry on Removal

**What goes wrong:** `removeMarket` deletes `markets[conditionId]` but leaves one or both `tokenToCondition` entries set. `isTokenWhitelisted(yesTokenId)` then returns `true` for a market the owner believes is removed — a Phase 4 CLOB order on that `tokenId` would pass the whitelist check.

**Why it happens:** The reverse index is a second data structure; a developer focused on the `conditionId`-keyed record forgets it. Or they `delete markets[conditionId]` first and then can no longer read the token IDs needed to clear the reverse entries.

**How to avoid:** Copy the `Market` struct into memory *before* deleting it; use the memory copy to `delete` both reverse-index entries; delete the `markets` record last. A unit test must assert that after `removeMarket`, all three handles (`isConditionWhitelisted`, `isTokenWhitelisted(yes)`, `isTokenWhitelisted(no)`) return `false`/zero.

**Warning signs:** A removal test that only checks `isConditionWhitelisted == false` and never re-queries the token IDs.

### Pitfall 2: Token-ID Collision Across Conditions

**What goes wrong:** The owner adds market B whose `yesTokenId` equals a `tokenId` already mapped to market A. Without a check, the reverse index silently overwrites — `tokenToCondition[tokenId]` flips from A to B, corrupting A's reverse lookup while A's `markets[conditionIdA]` record still claims that token.

**Why it happens:** CTF `positionId`s are `keccak`-derived `uint256`s and are globally unique in practice, but the contract must not *trust* owner input to be collision-free — owner error or a copy-paste mistake is realistic.

**How to avoid:** In `addMarket`, reject if `tokenToCondition[yesTokenId] != 0` or `tokenToCondition[noTokenId] != 0` (a `TokenAlreadyMapped` error). This is exactly Polymarket's `AlreadyRegistered` check `[VERIFIED: ctf-exchange/src/exchange/mixins/Registry.sol:43]`. A unit test must add market A, then attempt to add market B reusing one of A's token IDs, and assert revert.

### Pitfall 3: Identical YES/NO Token IDs in One Market

**What goes wrong:** `addMarket(conditionId, X, X)` — both outcomes set to the same `tokenId`. The reverse index would map `X → conditionId` once (the second write is a no-op of the same value), and the `Market` record would store `X` twice. A binary market has two *distinct* complementary tokens; collapsing them breaks every downstream assumption.

**How to avoid:** Reject `yesTokenId == noTokenId` with a `DuplicateTokenId` error. Polymarket's `_registerToken` rejects `token0 == token1` for the same reason `[VERIFIED: ctf-exchange/src/exchange/mixins/Registry.sol:42]`. Unit test required.

### Pitfall 4: Removing a Non-Whitelisted Market Silently Succeeds

**What goes wrong:** `removeMarket(conditionId)` on a `conditionId` that was never added (or already removed) does nothing but `delete` zero-valued slots and emits a `MarketRemoved` event. Off-chain monitors see a removal event for a market that was never whitelisted — a confusing, misleading signal.

**How to avoid:** Reject if `markets[conditionId].yesTokenId == 0` (a `MarketNotWhitelisted` error). CONTEXT.md explicitly requires this rejection. Unit test required.

### Pitfall 5: Zero ConditionId Treated as a Valid Market

**What goes wrong:** `addMarket(bytes32(0), yes, no)` writes `markets[bytes32(0)]`. Then `isConditionWhitelisted(bytes32(0))` returns `true`. Any code path that defaults an unset `conditionId` to zero (e.g. a struct's uninitialized field) would accidentally pass the whitelist check.

**How to avoid:** Reject `conditionId == bytes32(0)` in `addMarket` with a `ZeroConditionId` error. CONTEXT.md requires this. With the reject in place the zero key can never be populated, so `isConditionWhitelisted(bytes32(0)) == false` holds by construction. Unit test required.

### Pitfall 6: Stale CLOB Order Settles After De-Whitelisting (documentation obligation only)

**What goes wrong:** An open CLOB order placed while a market was whitelisted can still be matched and settled by the Polymarket operator *after* the owner removes that market. In the live-validation path (Phase 4) `isValidSignature` re-checks the whitelist at settlement and correctly rejects it. But the owner's *intent* in de-whitelisting is "stop trading here now" — open orders are a loose end.

**Why it matters for Phase 2:** No code in Phase 2. But ROADMAP success criterion 4 and `.planning/research/PITFALLS.md` Pitfall 4 require Phase 2 to **document** the obligation: de-whitelisting a market with open CLOB orders requires the owner to cancel those orders (Phase 4 `cancelOrder` / `incrementNonce`; Phase 5 may enforce). Record this in the `removeMarket` NatSpec and in the phase SUMMARY. The plan should include an explicit task or acceptance criterion for this documentation.

**How to avoid:** Add a NatSpec `@dev` note on `removeMarket` stating the cancellation obligation and pointing at Phase 4/5. This is the deliverable — not enforcement code.

## Code Examples

### Mirroring the existing custom-error + event style

```solidity
// Source: src/PolymarketVault.sol existing style  [VERIFIED]
// Existing errors use NatSpec + terse names; events index addresses.
// Phase 2 additions should follow the same shape, e.g.:

/// @notice Thrown when addMarket is called with a zero conditionId.
error ZeroConditionId();
/// @notice Thrown when addMarket is called with a zero outcome token id.
error ZeroTokenId();
/// @notice Thrown when a market's two outcome token ids are identical.
error DuplicateTokenId();
/// @notice Thrown when addMarket targets an already-whitelisted conditionId.
error MarketAlreadyWhitelisted();
/// @notice Thrown when an outcome token id is already mapped to another market.
error TokenAlreadyMapped();
/// @notice Thrown when removeMarket targets a conditionId that is not whitelisted.
error MarketNotWhitelisted();

/// @notice Emitted when the owner whitelists a market.
event MarketWhitelisted(bytes32 indexed conditionId, uint256 yesTokenId, uint256 noTokenId);
/// @notice Emitted when the owner removes a market from the whitelist.
event MarketRemoved(bytes32 indexed conditionId);
```

### Unit-test pattern — owner success + non-owner revert (mirror `VaultAccessControl.t.sol`)

```solidity
// Source: test/unit/VaultAccessControl.t.sol pattern  [VERIFIED]
function test_AddMarket_OwnerSucceeds() public {
    vm.expectEmit(true, false, false, true, address(vault));
    emit PolymarketVault.MarketWhitelisted(CONDITION_A, YES_A, NO_A);
    vm.prank(owner);
    vault.addMarket(CONDITION_A, YES_A, NO_A);

    assertTrue(vault.isConditionWhitelisted(CONDITION_A));
    assertTrue(vault.isTokenWhitelisted(YES_A));
    assertTrue(vault.isTokenWhitelisted(NO_A));
    assertEq(vault.marketOf(YES_A), CONDITION_A);
    assertEq(vault.marketOf(NO_A), CONDITION_A);
}

function test_AddMarket_NonOwnerReverts() public {
    // Trading key is a non-owner — it must NOT be able to mutate the whitelist.
    vm.prank(tradingKey);
    vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
    vault.addMarket(CONDITION_A, YES_A, NO_A);

    vm.prank(attacker);
    vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
    vault.removeMarket(CONDITION_A);
}
```

The `Ownable.OwnableUnauthorizedAccount` selector is the verified OZ v5.1.0 error `[VERIFIED: lib/openzeppelin-contracts/contracts/access/Ownable.sol:26]` and is the exact pattern `VaultAccessControl.t.sol` already uses.

## State of the Art

| Old Approach | Current Approach | When Changed | Impact |
|--------------|------------------|--------------|--------|
| OZ v4 `Ownable` reverted with a string `"Ownable: caller is not the owner"` | OZ v5 reverts with the custom error `OwnableUnauthorizedAccount(address)` | OZ v5.0 | Tests must `expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller))`, not a string. The codebase already uses v5.1.0 and `VaultAccessControl.t.sol` already does this — no change needed, just don't regress. |

**Deprecated/outdated:** Nothing in Phase 2's surface is on a deprecation path. `mapping` + `struct` + custom errors is current idiomatic Solidity 0.8.x.

## Assumptions Log

| # | Claim | Section | Risk if Wrong |
|---|-------|---------|---------------|
| A1 | A Polymarket binary market has exactly two complementary outcome tokens, and a CLOB `Order` references a market solely via `Order.tokenId` (one of those two). | Summary, Pattern 1 | LOW — verified in `OrderStructs.sol` (`Order.tokenId` is the only market handle) and `Registry.sol`/`Trading.sol` (`getConditionId(tokenId)` is how the Exchange resolves the market). This is `[VERIFIED]`, not assumed; listed only because v2 NegRisk multi-outcome markets break the two-token assumption — but NegRisk is explicitly out of v1 scope (REQUIREMENTS.md). |
| A2 | The `Market` struct should store the two token IDs and use `delete`-based presence (non-zero `yesTokenId` ⇒ whitelisted) rather than an explicit `active` bool. | Pattern 1, Alternatives | LOW — this is a discretion area per CONTEXT.md ("an `active` flag (or presence in a mapping)"). Either works; the plan may pick the explicit `active` bool if preferred. No requirement turns on it. |

**Note:** This research introduced no compliance, retention, or security-standard assumptions. The two entries above are low-risk and either verified-in-fact (A1) or explicitly discretionary (A2).

## Open Questions (RESOLVED)

1. **Does a CLOB order carry the `conditionId`, or only the `tokenId`? (Determines whether the reverse index is mandatory.)**
   RESOLVED: Only the `tokenId`. `Order` in `/tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol` has a `uint256 tokenId` field and no `conditionId` field. `Trading.sol` resolves the market by calling `getConditionId(order.tokenId)` against the `Registry`. Phase 4's whitelist check therefore *must* go through a `tokenId → conditionId` reverse index — building it in Phase 2 is mandatory, not optional.

2. **What is the exact add-time rejection set, and does it match an audited reference?**
   RESOLVED: Polymarket's `Registry._registerToken` (`ctf-exchange/src/exchange/mixins/Registry.sol:41-43`) rejects three conditions: `token0 == token1`, either token id `== 0`, and either token already registered. CONTEXT.md's required set is a strict superset: it adds (4) `conditionId == bytes32(0)` and (5) duplicate *active market* (same conditionId added twice). Final rejection set for `addMarket`: zero conditionId, zero token id, equal YES/NO token ids, conditionId already whitelisted, token id already mapped to another condition. Five custom errors.

3. **Should `removeMarket` revert on a non-whitelisted market, or be idempotent?**
   RESOLVED: Revert. CONTEXT.md "Owner admin" explicitly states "Reject removing a non-whitelisted market." Rationale: a silent no-op would still emit `MarketRemoved`, giving off-chain monitors a false signal (Pitfall 4). Use a `MarketNotWhitelisted` error.

4. **Does Phase 2 enforce the whitelist on any trading path (the literal reading of WHTL-03)?**
   RESOLVED: No. CONTEXT.md "Out of scope" defers all consuming trading paths to Phase 3 (CTF) and Phase 4 (CLOB). Phase 2 satisfies WHTL-03 by delivering a query surface that (a) the trading key cannot influence and (b) returns a safe default for non-whitelisted inputs. The SUMMARY must state this split so the traceability matrix is not misread.

5. **Do `addMarket`/`removeMarket` need `nonReentrant` or a `paused` check?**
   RESOLVED: Neither. They make no external call (no reentrancy surface) and they are owner configuration, not trading-key actions (CONTEXT.md: pause gates trading, not owner config). The existing `setTradingKey`/`pause`/`unpause` admin functions set the precedent — none carries `nonReentrant` or a `paused` gate (`src/PolymarketVault.sol:93-116`).

## Environment Availability

| Dependency | Required By | Available | Version | Fallback |
|------------|------------|-----------|---------|----------|
| `forge` (build + unit test) | All of Phase 2 | ✓ | 1.2.2 | — |
| solc 0.8.24 | Compilation | ✓ | 0.8.24 (cached) | — |
| `lib/openzeppelin-contracts` | `Ownable` `onlyOwner` | ✓ | v5.1.0 | — |
| `lib/forge-std` | Unit-test base | ✓ | v1.16.1 | — |
| Polygon RPC | — | ✗ | — | Not needed — Phase 2 has zero fork/integration tests; the whitelist is fully offline-unit-testable |

**Missing dependencies with no fallback:** None.
**Missing dependencies with fallback:** None — Phase 2 needs no network access. Do not write any test under `test/integration/` for this phase.

## Validation Architecture

### Test Framework

| Property | Value |
|----------|-------|
| Framework | Foundry `forge-std` Test v1.16.1 |
| Config file | `foundry.toml` (default profile excludes `test/integration/**`) |
| Quick run command | `forge test --match-contract VaultWhitelistTest` |
| Full suite command | `forge test` (runs `test/unit/**` + `test/invariant/**`, offline) |

### Phase Requirements → Test Map

| Req ID | Behavior | Test Type | Automated Command | File Exists? |
|--------|----------|-----------|-------------------|--------------|
| WHTL-01 | Owner adds a market; queryable by conditionId AND both token IDs | unit | `forge test --match-test test_AddMarket_OwnerSucceeds` | ❌ Wave 0 |
| WHTL-01 | Add reverts: zero conditionId | unit | `forge test --match-test test_AddMarket_ZeroConditionReverts` | ❌ Wave 0 |
| WHTL-01 | Add reverts: zero token id | unit | `forge test --match-test test_AddMarket_ZeroTokenReverts` | ❌ Wave 0 |
| WHTL-01 | Add reverts: identical YES/NO token ids | unit | `forge test --match-test test_AddMarket_DuplicateTokenReverts` | ❌ Wave 0 |
| WHTL-01 | Add reverts: conditionId already whitelisted | unit | `forge test --match-test test_AddMarket_DuplicateMarketReverts` | ❌ Wave 0 |
| WHTL-01 | Add reverts: token id already mapped to another condition | unit | `forge test --match-test test_AddMarket_TokenCollisionReverts` | ❌ Wave 0 |
| WHTL-01 | Add reverts: non-owner caller (incl. trading key) | unit | `forge test --match-test test_AddMarket_NonOwnerReverts` | ❌ Wave 0 |
| WHTL-01 | `MarketWhitelisted` event emitted with correct args | unit | `forge test --match-test test_AddMarket_EmitsEvent` | ❌ Wave 0 |
| WHTL-02 | Owner removes a market; no handle resolves afterward (condition + both tokens) | unit | `forge test --match-test test_RemoveMarket_ClearsAllHandles` | ❌ Wave 0 |
| WHTL-02 | Remove reverts: market not whitelisted | unit | `forge test --match-test test_RemoveMarket_NotWhitelistedReverts` | ❌ Wave 0 |
| WHTL-02 | Remove reverts: non-owner caller (incl. trading key) | unit | `forge test --match-test test_RemoveMarket_NonOwnerReverts` | ❌ Wave 0 |
| WHTL-02 | `MarketRemoved` event emitted | unit | `forge test --match-test test_RemoveMarket_EmitsEvent` | ❌ Wave 0 |
| WHTL-02 | Re-add a previously removed market succeeds (storage fully cleared) | unit | `forge test --match-test test_RemoveThenReAdd` | ❌ Wave 0 |
| WHTL-03 | Query helpers return false/zero for unknown conditionId and tokenId | unit | `forge test --match-test test_Query_UnknownReturnsFalse` | ❌ Wave 0 |
| WHTL-03 | `isConditionWhitelisted(bytes32(0))` returns false | unit | `forge test --match-test test_Query_ZeroConditionFalse` | ❌ Wave 0 |
| WHTL-03 | Trading key has zero callable whitelist mutator (invariant) | invariant | `forge test --match-contract WhitelistInvariant` | ❌ Wave 0 (optional — see note) |
| WHTL-03 | WTHD-03 enumeration checklist + `test_NoTradingKeyEntrypoint` extended for `addMarket`/`removeMarket` | unit | `forge test --match-test test_NoTradingKeyEntrypoint` | ✅ exists — must be EXTENDED |

### Sampling Rate

- **Per task commit:** `forge build && forge test --match-contract VaultWhitelistTest`
- **Per wave merge:** `forge test` (full offline suite — unit + invariant)
- **Phase gate:** `forge test` fully green before `/gsd-verify-work`; `forge build` with no warnings.

### Wave 0 Gaps

- [ ] `test/unit/VaultWhitelist.t.sol` — new file; covers WHTL-01 / WHTL-02 / WHTL-03 add/remove/query/access-control cases above. Mirror `VaultAccessControl.t.sol` structure (named addresses via `makeAddr`, `setUp` constructs the vault, owner/trading-key/attacker actors).
- [ ] `test/unit/VaultAccessControl.t.sol` — EDIT, not create: extend the inline EXTERNAL-MUTATOR ENUMERATION checklist with `addMarket(bytes32,uint256,uint256)` and `removeMarket(bytes32)` (both `onlyOwner`, both non-generic), and extend `test_NoTradingKeyEntrypoint` to prank the trading key against both new selectors and assert `OwnableUnauthorizedAccount`. This checklist is the load-bearing WTHD-03 guard — the test file's own NatSpec mandates every later phase update it.
- [ ] (Optional) `test/invariant/WhitelistInvariant.t.sol` — handler-based invariant: across any sequence of non-owner calls, the whitelist set is never mutated. CONTEXT.md "Specific Ideas" suggests "Add or extend an invariant: the trading key cannot change the whitelist set." Phase 1 already ships a handler-based custody invariant — extend that pattern or add a sibling. Confidence MEDIUM that this is required vs. covered by `test_NoTradingKeyEntrypoint`; the plan should decide. The unit test proves no *direct* mutator exists; an invariant additionally proves no *sequence* of calls mutates the set. Recommend including it — it is cheap and the project already invests in invariants.
- [ ] Framework install: none — Foundry and all `lib/` deps are present.

## Security Domain

### Applicable ASVS Categories

ASVS is a web-application standard; the relevant analog for a custody contract is the project's own STRIDE threat model (`.planning/research/PITFALLS.md` T1–T9). Mapping the spirit of ASVS to this phase:

| ASVS Category (analog) | Applies | Standard Control |
|---------------|---------|-----------------|
| V4 Access Control | yes | OZ `onlyOwner` on both `addMarket`/`removeMarket`; the trading key is structurally a non-owner and has zero whitelist-mutation path. Verified by `test_NoTradingKeyEntrypoint` extension. |
| V5 Input Validation | yes | Five add-time rejections (zero conditionId, zero token id, equal token ids, duplicate market, token-collision) + one remove-time rejection (not whitelisted). Mirrors Polymarket `Registry._registerToken`'s audited check set. |
| V6 Cryptography | no | Phase 2 performs no signature/hash/crypto operation. EIP-712 / EIP-1271 is Phase 4. |
| V2 Authentication / V3 Session | no | No auth tokens or sessions — on-chain `msg.sender` only. |

### Known Threat Patterns for this stack

| Pattern | STRIDE | Standard Mitigation |
|---------|--------|---------------------|
| T2 — trading key references an attacker-created "shady" market | Elevation of Privilege / Tampering | The whitelist is the structural block: a market the owner did not `addMarket` is not whitelisted; every later trading path (Phase 3/4) checks `isConditionWhitelisted` / `isTokenWhitelisted`. Phase 2 makes the check infallible (safe default `false`) and impossible for the trading key to influence (`onlyOwner` mutation only). |
| Trading key mutates the whitelist to self-approve a shady market | Elevation of Privilege | No trading-key-callable whitelist mutator exists. `addMarket`/`removeMarket` are `onlyOwner`. Verified by unit test + recommended invariant. |
| Reverse-index corruption via token-id collision | Tampering | `TokenAlreadyMapped` rejection in `addMarket` (mirrors Polymarket `AlreadyRegistered`). |
| Orphaned reverse-index entry survives removal → de-whitelisted token still resolves | Tampering | `removeMarket` deletes the `Market` record AND both reverse-index entries; unit test asserts all three handles return false/zero. |
| T8 — stale CLOB order settles after de-whitelisting | Tampering | Out of Phase 2 code scope; Phase 2 *documents* the owner's cancel-open-orders obligation in `removeMarket` NatSpec + SUMMARY (Phase 4 `cancelOrder` / Phase 5 enforce). |

## Sources

### Primary (HIGH confidence)
- `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Registry.sol` — verified: `OutcomeToken { uint256 complement; bytes32 conditionId }` struct, `mapping(uint256 => OutcomeToken) registry`, `_registerToken` rejection set (`token0 == token1`, zero ids, already-registered), `getConditionId`/`getComplement`/`validateTokenId`.
- `/tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol` — verified: `Order` struct has `uint256 tokenId` and no `conditionId`; `tokenId` is the sole market handle on a CLOB order.
- `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Trading.sol` — verified: `validateTokenId(order.tokenId)` and `getConditionId(takerAssetId/makerAssetId)` — the Exchange resolves a market from a token id via the reverse index.
- `/tmp/poly-research/ctf-exchange/docs/mixins/Registry.md` — verified: "there needs to be a way for the `conditionId` to be gotten from the `tokenId`. The `Registry` is responsible for this function."
- `src/PolymarketVault.sol` — verified: existing `onlyOwner` admin pattern, custom-error + indexed-event style, `setTradingKey`/`pause`/`unpause` precedent (no `nonReentrant`, no `paused` gate on admin config).
- `test/unit/VaultAccessControl.t.sol` — verified: owner-vs-non-owner revert pattern (`OwnableUnauthorizedAccount` via `abi.encodeWithSelector`), `vm.expectEmit` usage, the extensible WTHD-03 enumeration checklist that Phase 2 must update.
- `lib/openzeppelin-contracts/contracts/access/Ownable.sol` v5.1.0 — verified: `error OwnableUnauthorizedAccount(address)` (line 26), `onlyOwner` modifier (line 48).
- `.planning/research/PITFALLS.md` — Pitfall 4 (stale order after de-whitelist) and the pitfall-to-phase mapping assigning the de-whitelist documentation obligation to Phase 2.
- `.planning/phases/02-market-whitelist/02-CONTEXT.md` — the authoritative phase spec.

### Secondary (MEDIUM confidence)
- None — all claims are verified against local source.

### Tertiary (LOW confidence)
- None.

## Metadata

**Confidence breakdown:**
- Standard stack: HIGH — no new dependency; all libraries already in `lib/` and verified.
- Architecture: HIGH — the design mirrors Polymarket's own audited `Registry` mixin for the identical `tokenId → conditionId` problem; verified against source.
- Pitfalls: HIGH — the rejection set and the orphaned-reverse-index risk are confirmed against Polymarket's `_registerToken` and the project's own PITFALLS.md.

**Research date:** 2026-05-23
**Valid until:** 2026-06-22 (30 days — stable; Phase 2 has no fast-moving external dependency. No network access was used; all references are local cloned source pinned by the project.)
