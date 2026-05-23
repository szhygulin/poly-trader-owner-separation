<!-- GSD:project-start source:PROJECT.md -->
## Project

**Polymarket Owner-Trader Vault**

A smart-contract vault on Polygon that lets a fund owner delegate Polymarket
trading to a separate party — without giving that party any ability to withdraw
funds. The vault custodies the USDC and Polymarket outcome tokens; a restricted
"trading key" can place trades within owner-set guardrails, while a separate
"withdrawal key" is the only key that can move value out. It is for owners who
want a trader to operate their Polymarket capital with a structural, on-chain
guarantee against theft.

**Core Value:** The trading key can trade but can **never** withdraw funds or leak value to an
attacker. The withdrawal/trading separation must be a structural on-chain
guarantee — not a policy, not a trusted off-chain component.

### Constraints

- **Tech stack**: Solidity + Foundry; Polygon mainnet — integrates the Polymarket CTF Exchange and the Gnosis Conditional Tokens Framework
- **Security**: a funds-custody contract — immutable logic, narrow typed trading-key entrypoints, no generic external call, allowances scoped to Polymarket contracts only
- **Dependency**: contract-wallet (`POLY_1271`) CLOB trading requires Polymarket's V2 CLOB API and a "deposit wallet" onboarding flow — must be probed against the live API
- **Environment**: subagent web access is denied in this environment; domain research was performed by the orchestrator directly against cloned Polymarket source
- **Trader profile**: active but not HFT (hundreds-to-thousands of orders/day, frequent re-pricing) — favors live validation over per-batch on-chain registration
- **Trading collateral (V2)**: **PMCT** (`0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB`) — the vault holds and approves PMCT to the V2 Exchange; USDC.e (`0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174`) is the wrap input, converted via the V2 `CollateralOnramp` (`0x93070a847efEf7F70739046A929D47a521F5B8ee`) and `CollateralOfframp` (`0x2957922Eb93258b93368531d39fAcCA3B4dC5854`). See §6 of `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md`.
<!-- GSD:project-end -->

<!-- GSD:stack-start source:research/STACK.md -->
## Technology Stack

## Recommended Stack
### Core Technologies
| Technology | Version | Purpose | Why Recommended |
|------------|---------|---------|-----------------|
| Solidity | ^0.8.24 | Smart-contract language | 0.8.x eliminates integer overflow/underflow by default; 0.8.20+ adds PUSH0 optimisation; stay current within 0.8.x for security patches. CTFExchange pins 0.8.15 — the vault can run a newer patch, it just needs identical EIP-712 encoding |
| Foundry (forge / cast / anvil) | latest stable | Build, test, fork-test, deploy | Polymarket's own repos use Foundry; native Polygon fork testing via `--fork-url`; built-in fuzzer and invariant-test runner; `cast` for deployment scripting. Hardhat cannot match fork-fuzz ergonomics for this domain |
| OpenZeppelin Contracts | ^5.x | Access control, EIP-712, ReentrancyGuard, SafeERC20, ERC1155Holder | Battle-tested; Ownable2Step, ReentrancyGuard, ECDSA are direct requirements. OZ5 dropped legacy patterns; use it unless a dependency forces OZ4 |
| solady | latest | Gas-efficient SignatureCheckerLib, ECDSA | CTFExchange itself uses `solady/utils/SignatureCheckerLib` — verified in Signatures.sol. Using the same library eliminates a class of signature-encoding mismatches |
### Supporting Libraries
| Library | Version | Purpose | When to Use |
|---------|---------|---------|-------------|
| OpenZeppelin `EIP712` | included in OZ | EIP-712 domain separator + `_hashTypedDataV4` helper | Required in the vault's EIP-712 order-hash library; must replicate domain name "Polymarket CTF Exchange" and version "1" exactly |
| OpenZeppelin `Ownable2Step` | included in OZ | Two-step ownership transfer | Owner = withdrawal key; two-step prevents accidental loss of withdrawal authority |
| OpenZeppelin `ReentrancyGuard` | included in OZ | Reentrancy protection | ERC-1155 receiver hooks (`onERC1155Received`) create reentrancy vectors; guard all state-changing entry points |
| OpenZeppelin `SafeERC20` | included in OZ | Safe USDC transfers | USDC on Polygon does not revert on failure on some code paths; SafeERC20 wraps this correctly |
| OpenZeppelin `ERC1155Holder` | included in OZ | Accept incoming ERC-1155 transfers | Required for vault to hold CTF outcome tokens |
### Development Tools
| Tool | Purpose | Notes |
|------|---------|-------|
| `forge test` | Unit + fuzz + invariant tests | `--match-test`, `--fuzz-runs`, `--invariant-runs` flags; run invariant suite pre-audit |
| `forge test --fork-url <polygon-rpc>` | Fork-based integration tests against live Polymarket contracts | Use a Polygon archive RPC (Alchemy / QuickNode); pin block number for reproducibility |
| `forge coverage` | Line/branch coverage report | Gate on coverage before external audit |
| `forge script` | Deployment scripts | Use `--broadcast` + `--verify` for Polygon mainnet deploys; check `script/` folder conventions |
| `cast call` | Query live state during development | Useful to inspect Exchange `nonces`, `orderStatus`, `isAdmin` etc. |
| `slither` | Static analysis | Run before audit; catches common Solidity issues |
| `echidna` | Property-based fuzzing (optional) | Use alongside Foundry invariants for audit prep |
## Installation
# Install Foundry
# Initialise project
# Install dependencies via forge soldeer or git submodules
# remappings.txt
## Alternatives Considered
| Recommended | Alternative | When to Use Alternative |
|-------------|-------------|-------------------------|
| Custom immutable vault | Gnosis Safe + Zodiac roles | Safe is viable if immutability is relaxed and the team already operates a Safe; Zodiac lacks EIP-712 order-hash validation primitives out of the box |
| Custom immutable vault | ERC-4337 account abstraction | 4337 paymaster/bundler infrastructure is still maturing on Polygon; adds complexity without security benefit for a custody-only vault |
| OpenZeppelin | solmate | solmate is lighter but OZ has wider audit history; for a fund-custody contract, audit history beats gas savings |
| Foundry fork tests | Hardhat mainnet forking | Hardhat lacks native invariant testing; Foundry's `--fork-url` is simpler to configure for Polygon |
## What NOT to Use
| Avoid | Why | Use Instead |
|-------|-----|-------------|
| Upgradeable proxy (TransparentUpgradeableProxy, UUPS) | An upgrade slot is a withdrawal-key bypass: a compromised owner can upgrade the logic to drain funds; violates the immutable-by-design decision | Immutable contract; owner exits and redeployes a new vault on bugs |
| Hardhat | No native invariant-test runner; slower fork tests; not used by Polymarket's own repos | Foundry |
| Generic multicall / `execute(address, bytes)` entrypoint | Lets the trading key call arbitrary contracts, defeating the "no generic external call" security model | Narrow typed entrypoints only |
| ERC-4337 `UserOperation` flow | EntryPoint contract on Polygon is a third-party dependency; adds bundle-latency on top of CLOB latency; POLY_1271 + the vault's own `isValidSignature` already handle the EIP-1271 flow | Direct EIP-1271 |
| `tx.origin` for authorisation | Classic vulnerability; always fails in calls from Polymarket's operator | `msg.sender` checks |
## Stack Patterns by Variant
- Use on-chain order pre-registration: the trading key calls `vault.registerOrderHash(hash)` before submitting the order off-chain; `isValidSignature` checks the registry map
- This removes the need to carry order contents in the signature blob, at the cost of one extra on-chain tx per order batch
- Swap OZ `ECDSA` for `solady/utils/ECDSA` (the same library ctf-exchange uses internally)
- Avoid dynamic arrays in the guardrail state; pack epoch counters into a single storage slot
- Keep the EIP-712 library (OrderHashLib) as a pure library with no storage; makes it trivially auditable in isolation
## Version Compatibility
| Package | Compatible With | Notes |
|---------|-----------------|-------|
| OZ Contracts ^5.x | Solidity ^0.8.20 | OZ5 requires 0.8.20+; if Solidity 0.8.15–0.8.19 is needed, use OZ 4.x |
| solady latest | Solidity ^0.8.x | No breaking changes in SignatureCheckerLib across recent versions |
| Foundry latest | Solidity 0.8.x any patch | Foundry auto-downloads the correct solc version from `foundry.toml` |
## Sources
- Cloned `Polymarket/ctf-exchange` source — `foundry.toml` (solc = 0.8.15), `Signatures.sol` (solady import verified), `CTFExchange.sol` (Foundry project structure confirmed)
- Cloned `OrderStructs.sol` — `pragma solidity <0.9.0` (open upper bound, any 0.8.x works)
- OpenZeppelin documentation — Ownable2Step, ReentrancyGuard, ERC1155Holder APIs
<!-- GSD:stack-end -->

<!-- GSD:conventions-start source:CONVENTIONS.md -->
## Conventions

Conventions not yet established. Will populate as patterns emerge during development.
<!-- GSD:conventions-end -->

<!-- GSD:architecture-start source:ARCHITECTURE.md -->
## Architecture

Architecture not yet mapped. Follow existing patterns found in the codebase.
<!-- GSD:architecture-end -->

<!-- GSD:skills-start source:skills/ -->
## Project Skills

No project skills found. Add skills to any of: `.claude/skills/`, `.agents/skills/`, `.cursor/skills/`, `.github/skills/`, or `.codex/skills/` with a `SKILL.md` index file.
<!-- GSD:skills-end -->

<!-- GSD:workflow-start source:GSD defaults -->
## GSD Workflow Enforcement

Before using Edit, Write, or other file-changing tools, start work through a GSD command so planning artifacts and execution context stay in sync.

Use these entry points:
- `/gsd-quick` for small fixes, doc updates, and ad-hoc tasks
- `/gsd-debug` for investigation and bug fixing
- `/gsd-execute-phase` for planned phase work

Do not make direct repo edits outside a GSD workflow unless the user explicitly asks to bypass it.
<!-- GSD:workflow-end -->



<!-- GSD:profile-start -->
## Developer Profile

> Profile not yet configured. Run `/gsd-profile-user` to generate your developer profile.
> This section is managed by `generate-claude-profile` -- do not edit manually.
<!-- GSD:profile-end -->

---

## Build, Test & Environment

> Orchestrator-maintained. Read before any build, test, or dependency action.

**Toolchain — already installed, do NOT reinstall:**
- Foundry (`forge` 1.2.2); solc `0.8.24` cached; `evm_version = "paris"`.
- Dependencies in `lib/` as git submodules: `forge-std` v1.16.1, `openzeppelin-contracts` v5.1.0, `solady` v0.1.26.
- Remappings in `remappings.txt`: `@openzeppelin/contracts/`, `forge-std/`, `solady/`.

**Commands:**
- Build: `forge build`
- Unit / fuzz / invariant tests: `forge test` — the default profile excludes `test/integration/**`.
- Fork integration tests: `FOUNDRY_PROFILE=integration forge test --fork-url "$POLYGON_RPC_URL"` — needs a Polygon RPC.

**Environment constraints — critical:**
- Subagents have NO network access. Never run `forge install`, `forge update`, `git clone`, `curl`, or `npm install` — all dependencies are already installed.
- Subagents CANNOT run fork/integration tests (no reachable RPC). Write fork tests under `test/integration/` so the default `forge test` skips them; do NOT run them — the orchestrator runs the integration suite.
- Unit, fuzz, and invariant tests run fully offline — write and run those normally.

**Test layout:**
- `test/unit/` — offline unit tests, run by default.
- `test/invariant/` — offline invariant tests, run by default.
- `test/integration/` — Polygon-fork tests against real Polymarket contracts; excluded from default `forge test`; run by the orchestrator only.

**Reference source:** the cloned Polymarket contracts are at `/tmp/poly-research/`:
- `ctf-exchange-v2/` — **authoritative for Phase 4+ and the V2 retrofit** (V2 mainnet `0xE111180000d2663C0091e4f400237545B87B996B`, Quantstamp + Cantina audited March 2026). Includes `src/collateral/CollateralToken.sol`, `CollateralOnramp.sol`, `CollateralOfframp.sol` (PMCT wrap/unwrap surface).
- `ctf-exchange/` — V1, archived; reference only for the V1→V2 delta in `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md`.
- `neg-risk-ctf-adapter/`, `uma-ctf-adapter/` — supporting reference for V2 features.

Use these via Read/Grep as the authoritative reference for the `Order` struct, EIP-712 domain, signature validation, fees, addresses, and the V2 collateral wrap/unwrap surface — do not fetch from the network.
