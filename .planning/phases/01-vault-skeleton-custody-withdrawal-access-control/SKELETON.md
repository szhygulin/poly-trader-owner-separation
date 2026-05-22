# Walking Skeleton — Polymarket Owner-Trader Vault

**Phase:** 1
**Generated:** 2026-05-22

> This is a Solidity smart-contract project. The web-oriented template (routing /
> DB / UI / deploy) is adapted here: the "walking skeleton" is the thinnest
> end-to-end contract slice — `PolymarketVault` compiles, is deployable via a
> `script/` deploy script, and one real custody-to-withdrawal cycle is exercised
> by a passing offline unit test.

## Capability Proven End-to-End

The `PolymarketVault` contract compiles under solc 0.8.24, is constructible via
`script/DeployVault.s.sol`, and a single unit test (`VaultSkeleton.smoke.t.sol`)
proves the full slice: assets are deposited into the vault by plain transfer
(USDC) and `safeTransferFrom` (ERC-1155 outcome token), and the owner withdraws
both back out to an external recipient — the vault ends empty, the recipient
holds the assets.

## Architectural Decisions

| Decision | Choice | Rationale |
|---|---|---|
| Contract language | Solidity, exact pin `0.8.24`; `evm_version = paris` | Pinned by `foundry.toml` and CONTEXT; 0.8.x gives default overflow checks |
| Mutability | Immutable contract — no proxy, no upgrade slot | An upgrade slot is a withdrawal-key bypass; immutable-by-design is a locked project decision (owner exits and redeploys on bugs) |
| Inheritance base | `is Ownable2Step, ERC1155Holder, ReentrancyGuard` (OZ v5.1.0) | Canonical OZ custody-vault shape; every API verified against `lib/` source in RESEARCH.md |
| Owner / withdrawal key | OZ `Ownable2Step` — two-step transfer | ACCS-05; two-step prevents accidental loss of withdrawal authority |
| Trading-key role | A single `address public tradingKey` storage var, owner-settable | A single-holder role; OZ `AccessControl` is heavyweight overkill (CONTEXT decision) |
| Emergency pause | Custom `bool public paused` flag — NOT OZ `Pausable` | Pause must gate trading actions ONLY; a custom flag whose sole consumer is `onlyTradingKey` makes "owner withdrawal works while paused" structurally impossible to misapply |
| Trading-key gate | `onlyTradingKey` modifier — defined in Phase 1, applied to NO function | Phase 1 ships the gate; Phases 3-5 attach real trading entrypoints to it |
| Withdrawal | Owner-only typed entrypoints, generic over token/id, `onlyOwner nonReentrant`; `SafeERC20` for ERC-20 | Owner withdrawing their own assets is always permitted; only the trading key is constrained |
| Generic call | NONE — no `execute(address,bytes)`, multicall, delegatecall, or forwarding fallback | ACCS-06 — the load-bearing property of the whole design |
| Test layout | Unit tests in `test/unit/`, invariant in `test/invariant/`, mocks in `test/unit/mocks/` | Default `forge test` runs unit + invariant offline; `test/integration/` excluded (no Phase 1 fork tests) |
| Deploy | `script/DeployVault.s.sol` Foundry script, env-var-driven `(owner, tradingKey)` | Proves deployability; no fork needed in Phase 1 |

## Stack Touched in Phase 1

- [x] Project scaffold — already in place (`foundry.toml`, `remappings.txt`, `src/`, `test/`, `script/`, `lib/` submodules); Phase 1 does not re-scaffold
- [x] Contract — `src/PolymarketVault.sol`, the immutable custody vault
- [x] Custody — real inbound ERC-20 transfer and ERC-1155 `safeTransferFrom` into the vault (receiver hooks accept)
- [x] State mutation — owner-only withdrawal moves assets out; role rotation/revocation/pause; two-step ownership transfer
- [x] Deploy — `script/DeployVault.s.sol` constructs the vault; a dry `forge script` run is the deployability proof
- [x] Tests — offline unit suite + a custody invariant, run by default `forge test`

## Out of Scope (Deferred to Later Slices)

These are explicitly NOT in the Phase 1 skeleton — later phases must not
re-litigate Phase 1's minimalism:

- Trading-key entrypoints — Phase 1 has none; only the `onlyTradingKey` gate exists, unused
- Market whitelist — Phase 2 (WHTL-01..03)
- CTF split / merge / redeem on-chain actions — Phase 3 (CTFA-01..03)
- Token approvals to Polymarket contracts — Phase 3 (CTF) / Phase 4 (Exchange), scoped to configured addresses only
- EIP-1271 `isValidSignature` CLOB validation — Phase 4 (CLOB-01..06); solady is NOT imported in Phase 1
- Loss guardrails (price band, epoch cap, circuit breaker) — Phase 5 (GRD-01..04, CLOB-03)
- Owner-configurable integration addresses (CTF Exchange, Conditional Tokens, USDC) — Phase 6 (DEPL-02)
- The CREATE2 factory / per-owner deployment — Phase 6 (DEPL-01)
- Fork integration tests against real Polymarket contracts — Phase 7 (QUAL-02); Phase 1 writes nothing under `test/integration/`
- NatSpec completeness audit, `THREAT_MODEL.md`, slither triage — Phase 7 (QUAL-03)

## Subsequent Slice Plan

Each later phase adds one vertical slice on top of this skeleton without
altering its architectural decisions (immutable, three OZ bases, no generic
call, custom `paused` flag, `onlyTradingKey` gate):

- **Phase 2 — Market Whitelist:** owner explicitly whitelists each tradeable market; a query helper later trading paths call to reject non-whitelisted markets.
- **Phase 3 — On-Chain CTF Actions:** trading-key `split` / `merge` / `redeem` entrypoints (the first consumers of `onlyTradingKey`), value-preserving, funds stay in the vault; CTF approvals scoped to the configured address.
- **Phase 4 — EIP-1271 CLOB Order Validation:** the vault becomes a `POLY_1271` maker — `isValidSignature` validates order hash, whitelist, fee cap, and trading-key authorization; bulk-cancel.
- **Phase 5 — Loss Guardrails:** price band, per-epoch net-USDC cap, and a realized-loss circuit breaker wrap the trading paths with auto-pause.
- **Phase 6 — Factory & Deployment:** a CREATE2 `VaultFactory` deploys one isolated vault per owner with owner-configurable integration addresses.
- **Phase 7 — Security-Review Preparation:** invariant suite (extends Phase 1's `VaultCustodyInvariant`), fork integration coverage, NatSpec, threat-model doc.
