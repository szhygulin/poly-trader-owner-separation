# Phase 2: Market Whitelist - Context

**Gathered:** 2026-05-23
**Status:** Ready for planning
**Mode:** Orchestrator-authored (per-phase discuss skipped; design decisions front-loaded in PROJECT.md / ROADMAP.md / research/)

<domain>
## Phase Boundary

Add an owner-governed market whitelist to the existing `PolymarketVault`
contract. **This is the core defense against attacker-created "shady" markets:**
the trading key (added in later phases) can only ever touch markets the owner
has explicitly approved.

**In scope:**
- Whitelist storage on `PolymarketVault`: which Polymarket markets are tradeable.
- Owner-only admin: add a market, remove a market.
- Public view query helpers that later phases' trading paths call to reject
  non-whitelisted markets.
- Events for off-chain monitoring.
- Unit tests for add / remove / query, including access control.

**Out of scope (later phases):** the CTF split/merge/redeem paths that *consume*
the whitelist (Phase 3), EIP-1271 CLOB order validation against the whitelist
(Phase 4), loss guardrails (Phase 5). Phase 2 builds the whitelist and its
query surface; later phases call `isConditionWhitelisted` / `isTokenWhitelisted`.

**Requirements:** WHTL-01, WHTL-02, WHTL-03.
</domain>

<decisions>
## Implementation Decisions

- **Extend** `src/PolymarketVault.sol` — add whitelist storage, admin functions,
  query helpers. Do not create a separate contract (the whitelist is vault
  state, and the vault is immutable + single-contract per the locked design).
- **Market model.** A Polymarket binary market is a CTF `conditionId` (`bytes32`)
  with two complementary outcome ERC-1155 tokens (YES / NO `positionId`s,
  `uint256`). The owner supplies all three when whitelisting — the owner is the
  trusted party and verifies the token IDs correspond to the condition
  off-chain. (Deriving `positionId`s on-chain needs CTF collection-id curve math
  + the collateral address; that is Phase 3 territory. Phase 2 takes them as
  owner-supplied inputs. Phase 3 may add an optional cross-check.)
- **Storage:**
  - A `Market` record per `conditionId` — its two token IDs and an `active`
    flag (or presence in a mapping).
  - A reverse index `tokenId → conditionId` so a trading path holding only a
    `tokenId` (CLOB orders reference `tokenId`) can resolve and check its
    market.
- **Owner admin (owner-only, `onlyOwner`):**
  - `addMarket(bytes32 conditionId, uint256 yesTokenId, uint256 noTokenId)` —
    whitelists the market. Reject: zero `conditionId`, duplicate active market,
    a `tokenId` already mapped to a different condition, `yesTokenId == noTokenId`.
  - `removeMarket(bytes32 conditionId)` — de-whitelists; the market's token IDs
    must also stop resolving as whitelisted. Reject removing a non-whitelisted
    market.
- **Query helpers (public `view`):**
  - `isConditionWhitelisted(bytes32 conditionId) returns (bool)`
  - `isTokenWhitelisted(uint256 tokenId) returns (bool)`
  - `marketOf(uint256 tokenId) returns (bytes32 conditionId)` (or expose the
    `Market` record) — later phases need the reverse lookup.
- **The trading key can NEVER modify the whitelist.** Only the owner. This is the
  shady-market guarantee — keep it absolute. No trading-key-callable whitelist
  mutator exists.
- **Events:** `MarketWhitelisted(conditionId, yesTokenId, noTokenId)`,
  `MarketRemoved(conditionId)`.
- The whitelist functions are pure admin/config — they are NOT gated by the
  emergency `paused` flag (pause gates trading, not owner configuration).

## Threat-model obligations for this phase

- T2 (shady market): the whitelist is the structural block — a market not
  added by the owner is not whitelisted, and every later trading path checks
  this. Phase 2 must make the check infallible and impossible for the trading
  key to influence.
</decisions>

<code_context>
## Existing Code Insights

- Phase 1 shipped `src/PolymarketVault.sol` — `is Ownable2Step, ERC1155Holder,
  ReentrancyGuard`; `onlyOwner` admin pattern already established
  (`setTradingKey`, `pause`, etc.); custom errors + events style in place.
- Follow the existing contract's conventions: custom errors (not `require`
  strings), NatSpec on every public/external function, events on state changes.
- Tests: unit tests in `test/unit/` (see `VaultAccessControl.t.sol` for the
  owner-vs-non-owner revert pattern using `Ownable.OwnableUnauthorizedAccount`).
  Reuse the `test/unit/mocks/` mocks if needed.
- `forge build` / `forge test` offline; solc 0.8.24; `@openzeppelin/contracts/...`.
</code_context>

<specifics>
## Specific Ideas

- Phase 2 is fully offline-unit-testable. Cover: owner adds a market (queryable
  by condition AND by both token IDs); owner removes it (no longer queryable by
  any handle); non-owner add/remove reverts; duplicate-add reverts; token-ID
  collision across conditions reverts; `isConditionWhitelisted` /
  `isTokenWhitelisted` return false for unknown inputs.
- Add or extend an invariant: the trading key cannot change the whitelist set.
- Per ROADMAP success criterion 4: document (in the SUMMARY or a NatSpec note)
  that de-whitelisting a market with open CLOB orders requires the owner to
  cancel those orders — a requirement Phase 4 (`cancelOrder`) and Phase 5
  enforce. No code for it this phase; just record the obligation.
</specifics>

<deferred>
## Deferred Ideas

- On-chain cross-check that owner-supplied token IDs actually derive from the
  `conditionId` — deferred to Phase 3 (needs CTF collection-id math).
- Trading paths consuming the whitelist — Phase 3 (CTF) and Phase 4 (CLOB).
- Auto-cancel of open orders on de-whitelist — Phase 4/5.
</deferred>
