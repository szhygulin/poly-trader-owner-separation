# Polymarket Owner-Trader Vault

A Solidity vault on Polygon that lets a fund owner delegate Polymarket trading to a
separate party — without that party being able to withdraw funds. The vault custodies
the collateral and outcome tokens; a restricted **trading key** places orders within
owner-set guardrails, and a separate **withdrawal key** is the only key that can move
value out.

## The structural guarantee

The trading key can trade but can **never** withdraw funds or leak value to an
attacker. The separation is not a policy or an off-chain check — it is enforced by
the contract's surface: no generic external call, no asset-to-arbitrary-address
function callable by the trading key, and token allowances scoped to the Polymarket
Exchange and Conditional Tokens contracts only. Both contracts can only return a
maker's assets to the maker.

The trading key can shuffle value between collateral and whitelisted outcome tokens
inside the vault. It cannot reach any other destination.

## Architecture

```
                      ┌──────────────────────────────┐
   withdrawal key ──► │     PolymarketVault          │
   (owner, Ownable2-  │                              │
    Step)             │  • holds PMCT + CTF tokens   │
                      │  • emergency pause           │
                      │  • rotate/revoke trading key │
                      │  • whitelisted markets only  │
                      │                              │
   trading key  ────► │  • POLY_1271 isValidSignature│
   (rotatable, narrow │  • split/merge/redeem (CTF)  │
    typed entrypoints)│  • pauseUser on Exchange     │
                      └────────────┬─────────────────┘
                                   │  scoped allowances only
                       ┌───────────┴────────────┐
                       ▼                        ▼
              Polymarket CTF Exchange V2   Gnosis ConditionalTokens
              (settles orders the vault   (split / merge / redeem
               signs via EIP-1271)         binary outcome tokens)
```

The vault is **immutable** — no proxy, no upgrade slot. If a bug is found, the owner
withdraws and migrates to a redeployed vault. Integration addresses (Exchange, CTF,
collateral) are owner-configurable so the vault can survive Polymarket redeployments.

## What's residual risk

The "trader can never withdraw" guarantee holds unconditionally. The trading key
*can*, within whitelisted markets and inside the price band / per-epoch / realized-
loss guardrails, leak bounded value via bad-priced trades to a colluding
counterparty. That residual loss is bounded, not eliminated — the vault has no
oracle for fair pricing of unresolved markets. Phase 5 sets the bounds; Phase 7
documents the threat model.

## Project status

| Phase | What it builds | Status |
|-------|----------------|--------|
| 1 | Custody, withdrawal, trading-key access control | ✓ |
| 2 | Owner-governed market whitelist | ✓ |
| 3 | On-chain CTF actions (split / merge / redeem) | ✓ |
| 4 | EIP-1271 CLOB order validation (POLY_1271 maker) | retargeting V2 |
| 5 | Price band + per-epoch cap + realized-loss circuit breaker | pending |
| 6 | CREATE2 factory (one isolated vault per owner) | pending |
| 7 | Invariant suite + fork coverage + NatSpec + threat model | pending |

The initial build targeted the archived V1 CTF Exchange. A retarget to
[CTF Exchange V2](https://github.com/Polymarket/ctf-exchange-v2) is in progress —
V2 supports `POLY_1271` natively, uses a wrapped collateral token (PMCT) instead of
raw USDC, and replaces per-order cancellation with `pauseUser()`. See
`.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md` for the
field-by-field delta.

**This code has not been audited. Do not use with real funds.**

## Build & test

```bash
forge build
forge test                          # offline: unit + fuzz + invariant
```

Fork integration tests (Polygon RPC required):

```bash
FOUNDRY_PROFILE=integration forge test \
    --fork-url "$POLYGON_RPC_URL" \
    --no-match-path "nonexistent-dir/**"  # workaround for forge 1.2.2 glob handling
```

Pinned toolchain: Foundry 1.2.2-stable, solc 0.8.24, `evm_version = paris`. All
dependencies (forge-std, OpenZeppelin v5, solady) are git submodules under `lib/`.

## Polygon contracts the vault integrates with

| Contract | Address |
|----------|---------|
| [CTF Exchange V2](https://polygonscan.com/address/0xE111180000d2663C0091e4f400237545B87B996B) | `0xE111180000d2663C0091e4f400237545B87B996B` |
| [CollateralToken (PMCT)](https://polygonscan.com/address/0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB) | `0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB` |
| [CollateralOnramp](https://polygonscan.com/address/0x93070a847efEf7F70739046A929D47a521F5B8ee) | `0x93070a847efEf7F70739046A929D47a521F5B8ee` |
| [CollateralOfframp](https://polygonscan.com/address/0x2957922Eb93258b93368531d39fAcCA3B4dC5854) | `0x2957922Eb93258b93368531d39fAcCA3B4dC5854` |
| [CtfCollateralAdapter](https://polygonscan.com/address/0xADa100874d00e3331D00F2007a9c336a65009718) | `0xADa100874d00e3331D00F2007a9c336a65009718` |
| [Gnosis ConditionalTokens](https://polygonscan.com/address/0x4D97DCd97eC945f40cF65F87097ACe5EA0476045) | `0x4D97DCd97eC945f40cF65F87097ACe5EA0476045` |
| Bridged USDC.e (wrap input) | `0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174` |

## Layout

```
src/
  PolymarketVault.sol           the vault
  libraries/
    OrderStructs.sol            EIP-712 Order struct + ORDER_TYPEHASH
    OrderHashLib.sol            hashOrder (parity with Exchange.hashOrder)
  interfaces/
    IExchange.sol               narrow surface to CTF Exchange V2
    ICollateralOnramp.sol       USDC.e → PMCT wrap
    ICollateralOfframp.sol      PMCT → USDC.e unwrap
test/
  unit/                         offline unit + fuzz tests (default profile)
  invariant/                    offline invariant tests (default profile)
  integration/                  Polygon-fork tests (integration profile, RPC required)
.planning/                      planning artifacts (specs, phase plans, summaries)
lib/                            vendored dependencies (forge-std, OZ v5, solady)
```

## License

MIT
