# Phase 3: On-Chain CTF Actions - Context

**Gathered:** 2026-05-23
**Status:** Ready for planning
**Mode:** Orchestrator-authored (per-phase discuss skipped; design decisions front-loaded in PROJECT.md / ROADMAP.md / research/)

<domain>
## Phase Boundary

Give the **trading key its first real entrypoints** — split, merge, and redeem
through the Gnosis Conditional Tokens Framework (CTF) — for owner-whitelisted
markets only. Every CTF action is value-preserving: it converts between USDC and
outcome tokens (or resolved tokens back to USDC) **with all value staying inside
the vault**. No external recipient. This phase also makes the vault a consumer of
Phase 2's whitelist for the first time.

**In scope:**
- Owner-configurable integration addresses: the CTF (`IConditionalTokens`) and
  the USDC collateral (`IERC20`), with scoped allowance management.
- Trading-key entrypoints on `PolymarketVault`: `splitPosition`,
  `mergePositions`, `redeemPositions` — each gated by `onlyTradingKey` and the
  market whitelist.
- The first application of the `onlyTradingKey` modifier (defined unused in
  Phase 1).
- Unit tests with a mock CTF; the WTHD-03 enumeration guard extended.

**Out of scope (later phases):** EIP-1271 CLOB order validation (Phase 4), loss
guardrails (Phase 5), the factory (Phase 6). Phase 3 does not touch the
Exchange — only the CTF.

**Requirements:** CTFA-01, CTFA-02, CTFA-03.
</domain>

<decisions>
## Implementation Decisions

- **Extend** `src/PolymarketVault.sol`. Add an `IConditionalTokens` interface
  file under `src/interfaces/` (copy the exact signatures from the cloned
  source — see `<code_context>`).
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
  trading key.** `mergePositions` / `redeemPositions` need no allowance (the CTF
  burns the caller's own ERC-1155 balances directly).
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
    owner** (redeem is value-preserving and safe for either; see ROADMAP
    CTFA-03). Whitelisted. Calls `conditionalTokens.redeemPositions(collateral,
    bytes32(0), conditionId, [1,2])`.
- **Binary-market partition.** All three use the binary partition / index sets
  `[1, 2]` (top-level market, `parentCollectionId == bytes32(0)`). A small
  internal helper builds the `[1,2]` array. v1 supports binary markets only
  (multi-outcome / NegRisk is v2).
- **Whitelist gate.** Every CTF entrypoint rejects a non-whitelisted
  `conditionId` (`isConditionWhitelisted` from Phase 2) — this is the first
  consumer of the whitelist and the WHTL-03 "enforcement" side.
- **Value-preservation is structural.** None of these functions takes a
  recipient parameter; the CTF always mints/returns to `msg.sender` (the vault).
  No trading-key path can name an external recipient.
- **Events:** `PositionsSplit`, `PositionsMerged`, `PositionsRedeemed`.

## Threat-model obligations for this phase

- T1 (trader withdraws): the new trading-key entrypoints must have NO external
  recipient — verified by extending the WTHD-03 enumeration test.
- T7 (trader grants allowance to attacker): only the owner sets the CTF address;
  the vault approves only the configured CTF; the trading key has no
  approve/allowance-granting path.
- T2 (shady market): every CTF entrypoint is whitelist-gated — the trading key
  cannot split/merge/redeem a market the owner did not approve.
- T9 (reentrancy): `nonReentrant` on all three (CTF calls + ERC-1155 mint hooks).
</decisions>

<code_context>
## Existing Code Insights

- `src/PolymarketVault.sol` (Phases 1-2): `Ownable2Step, ERC1155Holder,
  ReentrancyGuard`; `onlyOwner` admin pattern; `onlyTradingKey` modifier defined
  but unused — Phase 3 applies it. Whitelist query helpers
  `isConditionWhitelisted` / `isTokenWhitelisted` / `marketOf` exist.
- **CTF interface — copy these exact signatures** (verified in cloned source
  `/tmp/poly-research/ctf-exchange/src/exchange/interfaces/IConditionalTokens.sol`):
  - `splitPosition(IERC20 collateralToken, bytes32 parentCollectionId, bytes32 conditionId, uint256[] partition, uint256 amount)`
  - `mergePositions(IERC20 collateralToken, bytes32 parentCollectionId, bytes32 conditionId, uint256[] partition, uint256 amount)`
  - `redeemPositions(IERC20 collateralToken, bytes32 parentCollectionId, bytes32 conditionId, uint256[] indexSets)`
  - plus `getConditionId`, `getCollectionId`, `getPositionId`, `payoutDenominator` (views).
  Define a project `src/interfaces/IConditionalTokens.sol` with at minimum the
  three action functions; use `@openzeppelin/contracts/.../IERC20.sol`.
- Testing: a **mock CTF** is needed (`test/unit/mocks/MockConditionalTokens.sol`)
  — implement split/merge/redeem against simple ERC-1155 + ERC-20 bookkeeping so
  the vault's logic is unit-testable offline. Real-CTF behavior is exercised in
  Phase 7's fork integration tests.
- `forge build` / `forge test` offline; solc 0.8.24; `@openzeppelin/contracts/...`.
</code_context>

<specifics>
## Specific Ideas

- Phase 3 is offline-unit-testable with a mock CTF. Cover: split decreases vault
  USDC and increases both outcome-token balances by `amount`; merge is the exact
  inverse; redeem of a resolved position returns USDC to the vault; each
  reverts for a non-whitelisted `conditionId`; each reverts when called by a
  non-trading-key (and, for split/merge, by the owner — owner is not the trader)
  except `redeemPositions` which the owner MAY call; paused state blocks all
  three; the CTF allowance is set to the configured CTF and zeroed on the old
  CTF when reconfigured.
- Extend `test/unit/VaultAccessControl.t.sol`'s external-mutator enumeration
  checklist + `test_NoTradingKeyEntrypoint` with `splitPosition`,
  `mergePositions`, `redeemPositions`, `setConditionalTokens`, `setCollateral`.
  Add an explicit assertion that the three CTF entrypoints cannot move assets to
  an external address (value stays in the vault).
- Consider an invariant: any trading-key sequence of split/merge keeps the
  vault's total economic value conserved (USDC + complete sets) — value is only
  transformed, never reduced or extracted.
</specifics>

<deferred>
## Deferred Ideas

- On-chain cross-check that a whitelisted market's owner-supplied token IDs
  equal `getPositionId(...)` for the condition — optional hardening; the owner
  is trusted to supply correct IDs. May be added in Phase 4 when token IDs
  become load-bearing for CLOB order validation.
- Multi-outcome (NegRisk) markets and the NegRiskAdapter — v2.
- Exchange integration and CLOB order validation — Phase 4.
</deferred>
