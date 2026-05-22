# Phase 1: Vault Skeleton — Custody, Withdrawal, Access Control - Context

**Gathered:** 2026-05-22
**Status:** Ready for planning
**Mode:** Orchestrator-authored (per-phase discuss skipped; design decisions front-loaded in PROJECT.md / ROADMAP.md / research/)

<domain>
## Phase Boundary

Build the foundational layer of the immutable `PolymarketVault` contract: asset
custody, owner-only withdrawal, and the two-role access-control model. **The
structural "trader cannot withdraw" guarantee is established and tested here,
before any trading capability exists.**

**In scope:**
- A `PolymarketVault` contract that holds USDC (ERC-20) and Polymarket outcome
  tokens (ERC-1155) and accepts incoming ERC-1155 transfers.
- Owner-only withdrawal of ERC-20 and ERC-1155 assets to an external address.
- Two roles: owner (withdrawal key) and trading key. Owner can rotate the
  trading key, revoke it, and emergency-pause all trading-key actions.
- Two-step ownership transfer.
- The access-control scaffold the later phases attach trading entrypoints to —
  established so no generic/arbitrary external call ever exists.

**Out of scope (later phases):** market whitelist (P2), CTF split/merge/redeem
(P3), EIP-1271 CLOB validation (P4), loss guardrails (P5), factory (P6),
audit-prep (P7). Phase 1 has **no trading-key entrypoints yet** — it ships the
roles, pause, and custody/withdrawal core as a deployable, tested skeleton.

**Requirements:** CUST-01, CUST-02, CUST-03, WTHD-01, WTHD-02, WTHD-03,
ACCS-01, ACCS-02, ACCS-03, ACCS-04, ACCS-05, ACCS-06.
</domain>

<decisions>
## Implementation Decisions

- **Contract:** `src/PolymarketVault.sol`, immutable, `pragma solidity 0.8.24`.
- **Owner / withdrawal key:** use OpenZeppelin `Ownable2Step` (two-step transfer
  satisfies ACCS-05). The owner is the sole withdrawal authority.
- **Trading key:** a single `address tradingKey` storage var, owner-settable.
  - Rotate (ACCS-02): `setTradingKey(address)` — owner only.
  - Revoke (ACCS-03): rotating to `address(0)` revokes; an explicit
    `revokeTradingKey()` alias is fine. While `tradingKey == address(0)` no
    trading-key action is callable.
- **Emergency pause (ACCS-04):** an owner-toggled `paused` flag. Pause gates
  **only** trading-key actions — owner withdrawal must still succeed while
  paused (ROADMAP Phase 1 success criterion 4). Provide `pause()` / `unpause()`,
  owner only. A custom flag or OZ `Pausable` are both acceptable; keep the
  modifier semantics: trading-gated, not owner-gated.
- **Trading-key gate:** an `onlyTradingKey` modifier asserting
  `msg.sender == tradingKey`, `tradingKey != address(0)`, and `!paused`. Phase 1
  defines the modifier; later phases apply it to real entrypoints.
- **Custody:** inherit OZ `ERC1155Holder` so `onERC1155Received` /
  `onERC1155BatchReceived` return the correct selectors (CUST-02). USDC is a
  plain ERC-20 balance (CUST-01). Deposits (CUST-03) are ordinary transfers to
  the vault address — no bespoke deposit function is required, though a
  convenience depositor is acceptable if it adds no trust surface.
- **Withdrawal (WTHD-01/02):** owner-only typed entrypoints —
  `withdrawERC20(IERC20 token, address to, uint256 amount)` and
  `withdrawERC1155(IERC1155 token, uint256 id, address to, uint256 amount)` —
  generic over token/id, mirroring `withdrawERC20` (a batch variant is fine). Generic over any token/id — the owner withdrawing their own assets is
  always permitted. Use `SafeERC20` for ERC-20 transfers.
- **No generic external call (ACCS-06):** the vault must NOT expose any
  `execute(address,bytes)` / multicall / delegatecall / arbitrary-call function.
  Every external mutator is a narrow typed entrypoint. This is the load-bearing
  property of the whole design — Phase 1 sets the pattern.
- **Reentrancy:** apply `ReentrancyGuard` (`nonReentrant`) to withdrawal
  entrypoints — ERC-1155 transfers invoke receiver hooks on `to`.
- **Events:** emit on trading-key rotation/revocation, pause/unpause, and each
  withdrawal — needed for off-chain monitoring and Phase 7 invariant tests.
- **Constructor:** `(address owner, address tradingKey)`. Polymarket integration
  addresses (Exchange, CTF, USDC) are introduced in later phases and are
  owner-configurable (DEPL-02, Phase 6) — Phase 1 does not pin them.

## Threat-model obligations for this phase

- T1 (trader withdraws): no trading-key path may reach `withdrawERC20` /
  `withdrawERC1155` or any external recipient — enforced structurally.
- T7 (trader grants allowance): the vault exposes no trading-key-callable
  `approve` / `setApprovalForAll`. Token approvals are added in later phases and
  scoped to configured Polymarket contracts only.
</decisions>

<code_context>
## Existing Code Insights

- Greenfield. Foundry project scaffolded: `foundry.toml` (solc 0.8.24, evm
  `paris`, default profile excludes `test/integration/**`), `remappings.txt`.
- Dependencies installed in `lib/`: `openzeppelin-contracts` v5.1.0
  (`@openzeppelin/contracts/...`), `solady` v0.1.26 (`solady/...`), `forge-std`
  v1.16.1 (`forge-std/...`).
- OZ v5 imports: `Ownable2Step` (`access/Ownable2Step.sol` — note its
  constructor takes the initial owner via `Ownable(initialOwner)`),
  `ReentrancyGuard` (`utils/ReentrancyGuard.sol`), `SafeERC20`
  (`token/ERC20/utils/SafeERC20.sol`), `ERC1155Holder`
  (`token/ERC1155/utils/ERC1155Holder.sol`), `IERC20`, `IERC1155`.
- Tests: unit tests in `test/unit/`, invariant tests in `test/invariant/`. Both
  run under the default `forge test`. No fork tests needed this phase.
</code_context>

<specifics>
## Specific Ideas

- Phase 1 success is provable purely with offline unit tests — no Polygon fork
  required. Cover: deposit lands in balance; non-owner withdrawal reverts;
  owner withdrawal succeeds (incl. while paused); trading-key rotate/revoke/pause
  transitions; two-step ownership handover (`acceptOwnership`).
- Add an invariant test asserting no state transition lets a non-owner move
  assets out — a seed for the Phase 7 invariant suite.
- For ACCS-06, include a test that documents the "no generic call" property
  (e.g. assert the ABI exposes no arbitrary-call selector); it becomes the
  enumeration test that later phases extend as trading entrypoints are added.
</specifics>

<deferred>
## Deferred Ideas

- Token approvals to Polymarket contracts — deferred to Phase 3 (CTF) / Phase 4
  (Exchange), scoped to configured addresses only.
- Owner-configurable integration addresses — deferred to Phase 6 (DEPL-02).
- The factory and CREATE2 per-owner deployment — Phase 6.
</deferred>
