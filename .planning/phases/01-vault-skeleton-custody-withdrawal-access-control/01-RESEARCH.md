# Phase 1: Vault Skeleton — Custody, Withdrawal, Access Control - Research

**Researched:** 2026-05-22
**Domain:** EVM smart-contract custody vault — OpenZeppelin v5 access control / ERC-1155 holder / Foundry unit testing
**Confidence:** HIGH (all OZ v5.1.0 APIs verified by reading the actual `.sol` files in `lib/`)

## Summary

Phase 1 builds the structural skeleton of `PolymarketVault` — a single immutable contract
that custodies USDC (ERC-20) and Polymarket outcome tokens (ERC-1155), permits owner-only
withdrawal, and ships the two-role access-control scaffold (owner = withdrawal key,
`tradingKey` = restricted role) with rotation, revocation, and emergency pause. There are
**no trading-key entrypoints in this phase** — only the gate (`onlyTradingKey` modifier)
is defined; later phases attach real entrypoints to it. The load-bearing security property,
"a trading key has no path to move assets out," is established and tested here.

This is well-trodden OpenZeppelin v5 territory. The vault inherits three OZ base contracts —
`Ownable2Step`, `ERC1155Holder`, `ReentrancyGuard` — and uses the `SafeERC20` library for
ERC-20 transfers. Every API in that set was verified by reading the source files in
`lib/openzeppelin-contracts/contracts/` (OZ v5.1.0). The one notable correction to prior
project research: the remapping in `remappings.txt` is `@openzeppelin/contracts/`, **not**
`openzeppelin-contracts/` as STACK.md's install snippet shows — all imports must use the
`@openzeppelin/contracts/...` prefix.

**Primary recommendation:** Build `src/PolymarketVault.sol` as `contract PolymarketVault is
Ownable2Step, ERC1155Holder, ReentrancyGuard`. Constructor `(address owner, address tradingKey)`
forwards `owner` to `Ownable(owner)`. Emergency pause should be a custom `bool _paused` flag
with an owner-only `pause()`/`unpause()` and a `whenNotPaused`-style check folded into
`onlyTradingKey` — do **not** inherit OZ `Pausable`, because `Pausable`'s `whenNotPaused`
modifier would be tempting to apply to withdrawal too, and the phase requires pause to gate
trading actions only (owner withdrawal must succeed while paused). Withdrawals get
`nonReentrant`; ERC-1155 receiver hooks are inherited from `ERC1155Holder` and need no
override in Phase 1. Test offline with Foundry unit + invariant suites; write a project-owned
`MockERC20` and `MockERC1155` because no usable ERC-1155 mock is reachable through the
configured remappings.

## Architectural Responsibility Map

| Capability | Primary Tier | Secondary Tier | Rationale |
|------------|-------------|----------------|-----------|
| Asset custody (USDC balance, ERC-1155 balances) | Vault contract (on-chain storage) | — | Token balances live in the respective token contracts keyed by the vault address; the vault holds, does not mirror |
| ERC-1155 receiver hooks (`onERC1155Received`/`Batch`) | Vault contract (`ERC1155Holder` base) | — | Inherited; returns the correct selectors so CTF transfers into the vault succeed |
| Owner-only withdrawal | Vault contract (`onlyOwner` entrypoints) | — | `Ownable2Step.owner()` is the sole withdrawal authority — a structural, on-chain gate |
| Trading-key role state | Vault contract (`address tradingKey` storage) | — | Single storage var, owner-settable; rotation/revocation are pure storage writes |
| Emergency pause | Vault contract (`bool _paused` storage) | — | Owner-toggled flag; gates only the `onlyTradingKey` modifier |
| Two-step ownership transfer | `Ownable2Step` base | — | `transferOwnership` + `acceptOwnership`; the new owner must accept before control moves |
| Off-chain monitoring | Event log (consumer is off-chain) | Vault emits events | Events on rotation/revocation/pause/withdrawal — Phase 7 invariant tests and ops monitoring consume them |

## Standard Stack

### Core
| Library | Version | Purpose | Why Standard |
|---------|---------|---------|--------------|
| OpenZeppelin Contracts | 5.1.0 (installed in `lib/`) | `Ownable2Step`, `ERC1155Holder`, `ReentrancyGuard`, `SafeERC20`, `IERC20`, `IERC1155` | Battle-tested, widest audit history; OZ v5 is the current major line `[VERIFIED: lib/openzeppelin-contracts source headers read]` |
| Foundry (`forge`) | 1.2.2 (installed) | Build, unit/fuzz/invariant tests | Native invariant runner; offline unit tests; project already configured `[VERIFIED: foundry.toml read]` |
| Solidity | 0.8.24 (pinned) | Contract language | `pragma solidity 0.8.24;` per CONTEXT decision; `evm_version = paris` `[VERIFIED: foundry.toml]` |
| forge-std | 1.16.1 (installed) | `Test`, `Vm` cheatcodes, `StdInvariant`, `console` | `expectRevert`/`expectEmit`/`prank` available `[VERIFIED: lib/forge-std/src listing]` |

### Supporting
| Library | Version | Purpose | When to Use |
|---------|---------|---------|-------------|
| solady | 0.1.26 (installed) | Gas-efficient `ECDSA`/`SignatureCheckerLib` | **Not needed in Phase 1** — relevant to Phase 4 (EIP-1271). Do not import it here. |

### Alternatives Considered
| Instead of | Could Use | Tradeoff |
|------------|-----------|----------|
| Custom `bool _paused` flag | OZ `Pausable` | OZ `Pausable` provides `whenNotPaused`/`whenPaused` modifiers and `Paused`/`Unpaused` events for free. **Rejected as a base contract** because its single global modifier invites applying `whenNotPaused` to withdrawal, which would violate the phase requirement that owner withdrawal succeeds while paused. A custom flag makes "pause gates trading only" structurally explicit and impossible to misapply. CONTEXT explicitly allows either; the custom flag is the lower-risk choice. |
| `address tradingKey` storage var | OZ `AccessControl` roles | `AccessControl` is heavyweight (role admin hierarchies, `bytes32` role ids) for a single-holder role. CONTEXT decided a plain `address tradingKey` — keep it. |
| `Ownable2Step` | `Ownable` | One-step `Ownable` risks transferring withdrawal authority to an unreachable address. ACCS-05 mandates two-step. |

**Installation:** No installs. All dependencies are git submodules already in `lib/` (`forge-std` 1.16.1, `openzeppelin-contracts` 5.1.0, `solady` 0.1.26). `forge install`/`forge update` are forbidden — no network. `[VERIFIED: lib/ directory listing, .gitmodules]`

**Import paths — VERIFIED against `remappings.txt` and the actual files:**
```solidity
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";              // for the Ownable(owner) base call
import {ERC1155Holder} from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
```
`[VERIFIED: remappings.txt → @openzeppelin/contracts/=lib/openzeppelin-contracts/contracts/; each .sol file's path confirmed present]`

> **Correction to STACK.md:** STACK.md's install snippet writes `openzeppelin-contracts/=...` and
> `solady/=lib/solady/`. The actual `remappings.txt` in the repo is `@openzeppelin/contracts/=lib/openzeppelin-contracts/contracts/`
> and `solady/=lib/solady/src/`. Use the actual remappings. Imports prefixed `openzeppelin-contracts/`
> will not resolve.

## Package Legitimacy Audit

> All dependencies are pre-vendored git submodules under `lib/` — no registry install occurs in
> this phase. slopcheck (a PyPI/npm registry tool) is not applicable to Foundry git-submodule
> dependencies. Verification was done by reading the vendored source directly.

| Package | Source | Pinned Version | Verified | Disposition |
|---------|--------|----------------|----------|-------------|
| openzeppelin-contracts | `lib/` git submodule | v5.1.0 | Source headers in every file read state `OpenZeppelin Contracts (last updated v5.1.0)` | Approved — in use |
| forge-std | `lib/` git submodule | v1.16.1 | Directory listing matches forge-std layout | Approved — in use |
| solady | `lib/` git submodule | v0.1.26 | Present; **not imported in Phase 1** | Approved — deferred to Phase 4 |

**Packages removed due to slopcheck [SLOP] verdict:** none — no registry install in this phase.
**Packages flagged as suspicious [SUS]:** none.

## Phase Requirements

| ID | Description | Research Support |
|----|-------------|------------------|
| CUST-01 | Vault holds USDC and ERC-1155 outcome tokens | USDC is a plain ERC-20 balance keyed by the vault address — no code needed beyond existing as a contract address. ERC-1155 balances likewise. The vault must be ERC-1155-receivable (see CUST-02). |
| CUST-02 | Vault accepts incoming ERC-1155 transfers (receiver hooks) | Inherit `ERC1155Holder`. It implements `onERC1155Received`/`onERC1155BatchReceived` returning the function selectors, and `supportsInterface` for `IERC1155Receiver`. No override needed in Phase 1. `[VERIFIED: ERC1155Holder.sol read]` |
| CUST-03 | Deposits = ordinary transfers to the vault address | No bespoke deposit function required (CONTEXT). A plain ERC-20 `transfer` and ERC-1155 `safeTransferFrom` to the vault address suffice; ERC-1155 succeeds because of CUST-02. A convenience depositor is optional and must add no trust surface. |
| WTHD-01 | Only owner moves USDC out | `withdrawERC20(IERC20 token, address to, uint256 amount)` with `onlyOwner` + `nonReentrant`, using `SafeERC20.safeTransfer`. `[VERIFIED: SafeERC20.safeTransfer signature read]` |
| WTHD-02 | Only owner moves ERC-1155 out | `withdrawERC1155(IERC1155 token, uint256 id, address to, uint256 amount)` (or a fixed CTF address) with `onlyOwner` + `nonReentrant`, calling `IERC1155.safeTransferFrom(address(this), to, id, amount, "")`. A batch variant is acceptable. `[VERIFIED: IERC1155.safeTransferFrom signature read]` |
| WTHD-03 | No trading-key-callable function moves assets out | Structural: Phase 1 ships zero `onlyTradingKey` entrypoints. The ABI-enumeration test (see Validation Architecture) documents the absence and becomes the extensible guard for later phases. |
| ACCS-01 | Separate withdrawal-key (owner) and trading-key roles | `Ownable2Step` provides the owner; `address tradingKey` storage var provides the second role. |
| ACCS-02 | Owner can rotate the trading key | `setTradingKey(address newKey) onlyOwner` — a single storage write + event. |
| ACCS-03 | Owner can revoke the trading key | `setTradingKey(address(0))` revokes; an explicit `revokeTradingKey()` alias is acceptable. `onlyTradingKey` asserts `tradingKey != address(0)`, so revocation disables every trading path. |
| ACCS-04 | Owner can emergency-pause all trading-key actions | Custom `bool _paused`; `pause()`/`unpause()` `onlyOwner`; `onlyTradingKey` asserts `!_paused`. Pause does **not** gate `onlyOwner` withdrawal. |
| ACCS-05 | Two-step ownership transfer | `Ownable2Step`: `transferOwnership(newOwner)` sets `_pendingOwner`; `acceptOwnership()` (callable only by the pending owner) completes the move. `[VERIFIED: Ownable2Step.sol read]` |
| ACCS-06 | No generic/arbitrary external call | The vault exposes no `execute(address,bytes)`, multicall, or delegatecall. Every external mutator is a narrow typed entrypoint. Phase 1 sets the pattern; the ABI-enumeration test documents it. |

## Architecture Patterns

### System Architecture Diagram

```
  Owner EOA (withdrawal key)                 Trading Key EOA (restricted)
        │                                            │
        │ onlyOwner calls:                           │ (no entrypoints
        │  - withdrawERC20 / withdrawERC1155         │  exist in Phase 1 —
        │  - setTradingKey / revokeTradingKey        │  onlyTradingKey gate
        │  - pause / unpause                         │  is defined, unused)
        │  - transferOwnership                       │
        ▼                                            ▼
  ┌──────────────────────────────────────────────────────────────┐
  │                     PolymarketVault                          │
  │  is Ownable2Step, ERC1155Holder, ReentrancyGuard             │
  │                                                              │
  │  storage:  address tradingKey   bool _paused                 │
  │            (_owner, _pendingOwner via Ownable/Ownable2Step)  │
  │            (_status via ReentrancyGuard)                     │
  │                                                              │
  │  modifiers: onlyOwner (from Ownable)                         │
  │             onlyTradingKey  ── asserts msg.sender==tradingKey │
  │                                && tradingKey!=0 && !_paused  │
  │                                                              │
  │  inherited receiver hooks: onERC1155Received,                │
  │                            onERC1155BatchReceived            │
  │                            (return selectors → accept tokens)│
  └───────────────┬──────────────────────────┬───────────────────┘
                  │ holds                    │ accepts inbound
                  ▼                          ▼
        USDC (ERC-20 balance)       CTF outcome tokens (ERC-1155)
        keyed by vault address      balances keyed by vault address
                  ▲                          ▲
                  └── deposit = plain ────────┘
                      transfer to vault address (CUST-03)
```

Entry points: owner EOA (all admin + withdrawal); inbound token transfers (anyone can
send tokens to the vault — deposits need no permission). No trading-key entry points exist
in Phase 1. ERC-1155 transfers into the vault trigger the inherited receiver hooks, which
return the magic selectors so the transfer is accepted.

### Recommended Project Structure
```
src/
├── PolymarketVault.sol          # the contract — is Ownable2Step, ERC1155Holder, ReentrancyGuard
├── interfaces/                  # (empty in Phase 1; CTF/Exchange interfaces arrive Phase 3+)
└── libraries/                   # (empty in Phase 1; OrderHashLib arrives Phase 4)
test/
├── unit/
│   ├── PolymarketVault.t.sol    # access control, custody, withdrawal, pause, ownership
│   └── mocks/
│       ├── MockERC20.sol        # minimal mint-able ERC-20 (USDC stand-in)
│       └── MockERC1155.sol      # minimal mint-able ERC-1155 (CTF stand-in)
├── invariant/
│   └── VaultCustody.invariant.t.sol  # "no non-owner can move assets out" — Phase 7 seed
└── integration/                 # empty in Phase 1 (no fork tests this phase)
```
`test/mocks/` may instead sit at `test/mocks/` shared across unit + invariant — planner's
call; keeping it under `test/unit/mocks/` is fine if the invariant test imports across.
`[VERIFIED: test/unit, test/invariant, test/integration directories already exist]`

### Pattern 1: Inherit the three OZ bases; constructor forwards owner
**What:** `PolymarketVault is Ownable2Step, ERC1155Holder, ReentrancyGuard`. The constructor
takes `(address owner, address tradingKey)` and forwards `owner` to the `Ownable` base
(`Ownable2Step` has no constructor of its own — it inherits `Ownable`'s).
**When to use:** Always — this is the contract's declaration.
**Example:**
```solidity
// Source: lib/openzeppelin-contracts/contracts/access/Ownable.sol (constructor(address initialOwner)),
//         Ownable2Step.sol (abstract contract Ownable2Step is Ownable — no own constructor)
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ERC1155Holder} from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract PolymarketVault is Ownable2Step, ERC1155Holder, ReentrancyGuard {
    address public tradingKey;
    bool public paused;

    constructor(address owner_, address tradingKey_) Ownable(owner_) {
        // Ownable(owner_) reverts OwnableInvalidOwner if owner_ == address(0).
        // tradingKey_ may legitimately be address(0) at deploy (revoked from the start).
        tradingKey = tradingKey_;
        // ReentrancyGuard and ERC1155Holder have parameterless constructors — nothing to forward.
    }
}
```
Notes verified from source:
- `Ownable`'s constructor `revert`s `OwnableInvalidOwner(address(0))` if `owner_` is zero — so no separate zero-check on the owner is needed. `[VERIFIED: Ownable.sol constructor]`
- `Ownable2Step` declares `abstract contract Ownable2Step is Ownable` with **no constructor** — the `Ownable(owner_)` base call in `PolymarketVault`'s constructor is what initializes ownership. `[VERIFIED: Ownable2Step.sol]`
- `ReentrancyGuard`'s constructor sets `_status = NOT_ENTERED` and takes no args. `ERC1155Holder`/`ERC165` take no args. `[VERIFIED: ReentrancyGuard.sol, ERC1155Holder.sol]`

### Pattern 2: `onlyTradingKey` modifier — defined now, applied later
**What:** A modifier asserting all three conditions: caller is the trading key, the trading
key is not revoked, and the vault is not paused. Phase 1 defines it; **no function uses it
yet** — later phases attach trading entrypoints.
**When to use:** Every trading-key entrypoint added in Phases 3–5.
**Example:**
```solidity
error NotTradingKey();
error TradingKeyRevoked();
error TradingPaused();

modifier onlyTradingKey() {
    if (msg.sender != tradingKey) revert NotTradingKey();
    if (tradingKey == address(0)) revert TradingKeyRevoked(); // defense-in-depth; first check already covers it
    if (paused) revert TradingPaused();
    _;
}
```
The `tradingKey == address(0)` check is technically redundant after `msg.sender != tradingKey`
(a transaction's `msg.sender` is never `address(0)`), but keeping it makes the revoked-state
intent explicit and self-documenting for auditors. Either form is acceptable; pick one and
be consistent. Solidity ≥0.8.4 custom errors are gas-cheaper than string reverts.

### Pattern 3: Owner-only typed withdrawal with `nonReentrant`
**What:** Two narrow withdrawal functions, each `onlyOwner nonReentrant`. ERC-20 uses
`SafeERC20.safeTransfer` (USDC on Polygon needs the no-bool-return tolerance SafeERC20
provides). ERC-1155 calls `safeTransferFrom`, which invokes the recipient's receiver hook —
hence `nonReentrant`.
**Example:**
```solidity
// Source: SafeERC20.sol (safeTransfer), IERC1155.sol (safeTransferFrom)
using SafeERC20 for IERC20;

event ERC20Withdrawn(address indexed token, address indexed to, uint256 amount);
event ERC1155Withdrawn(address indexed token, address indexed to, uint256 id, uint256 amount);

function withdrawERC20(IERC20 token, address to, uint256 amount)
    external onlyOwner nonReentrant
{
    token.safeTransfer(to, amount);
    emit ERC20Withdrawn(address(token), to, amount);
}

function withdrawERC1155(IERC1155 token, uint256 id, address to, uint256 amount)
    external onlyOwner nonReentrant
{
    token.safeTransferFrom(address(this), to, id, amount, "");
    emit ERC1155Withdrawn(address(token), to, id, amount);
}
```
CONTEXT permits the withdrawal entrypoints to be generic over any token/id — the owner
withdrawing their own assets is always allowed; only the *trading key* is constrained.

### Anti-Patterns to Avoid
- **Inheriting OZ `Pausable` and reusing `whenNotPaused` on withdrawal.** `Pausable`'s single
  modifier is global; applying it to `withdrawERC20`/`withdrawERC1155` would block the owner
  from recovering funds during an incident — directly violating ROADMAP Phase 1 success
  criterion 4 and the CONTEXT decision. Use a custom flag whose only consumer is `onlyTradingKey`.
- **Any `execute(address,bytes)` / multicall / delegatecall.** ACCS-06 — the load-bearing
  property. Never add a generic call path.
- **`approve` / `setApprovalForAll` callable by the trading key.** T7. Phase 1 exposes no
  approval function at all; later phases scope approvals to configured Polymarket contracts only.
- **Forgetting `nonReentrant` on the ERC-1155 withdrawal.** `safeTransferFrom` calls the
  recipient's `onERC1155Received` — a reentrancy vector. Guard it.
- **A zero-check that rejects `tradingKey == address(0)` in the constructor.** Revocation-from-deploy
  is a legitimate state; only the *owner* must be non-zero (and `Ownable` already enforces that).

## Don't Hand-Roll

| Problem | Don't Build | Use Instead | Why |
|---------|-------------|-------------|-----|
| Two-step ownership transfer | Custom `pendingOwner` + `acceptOwnership` | OZ `Ownable2Step` | Audited; correct `OwnershipTransferStarted` event; correct `_transferOwnership` override that clears the pending owner. `[VERIFIED: Ownable2Step.sol]` |
| ERC-1155 receivability | Hand-written `onERC1155Received` returning a hardcoded magic value | OZ `ERC1155Holder` | Returns `this.onERC1155Received.selector` (the correct value) and wires `supportsInterface`. Hardcoding the wrong bytes4 silently bricks inbound transfers. `[VERIFIED: ERC1155Holder.sol]` |
| Reentrancy lock | Custom mutex bool | OZ `ReentrancyGuard` | Audited; uses `1/2` sentinel values (gas-refund-aware), custom `ReentrancyGuardReentrantCall` error. `[VERIFIED: ReentrancyGuard.sol]` |
| Safe ERC-20 transfer | Raw `token.transfer()` + bool check | OZ `SafeERC20.safeTransfer` | USDC and USDT-family tokens return no bool / behave non-standardly; `SafeERC20` handles both the bool-returning and no-return cases. `[VERIFIED: SafeERC20.sol _callOptionalReturn]` |
| Owner access gate | Custom `require(msg.sender == owner)` | `Ownable`'s `onlyOwner` | Comes with `Ownable2Step`; consistent `OwnableUnauthorizedAccount` error. |

**Key insight:** Every piece of Phase 1 except the `tradingKey` storage var, the `paused`
flag, and the typed withdrawal/admin functions is already an audited OZ primitive. The
custom surface to write and test is deliberately tiny — that is the point of a "skeleton"
phase. Keep it that way; resist adding helpers.

## Common Pitfalls

### Pitfall 1: Emergency pause blocking owner withdrawal
**What goes wrong:** Pause is implemented as a global gate (e.g., OZ `Pausable` with
`whenNotPaused` applied broadly) and the owner cannot withdraw funds during the exact
incident the pause was meant for.
**Why it happens:** `Pausable` offers one global modifier; the path of least resistance is
to slap it on every state-changing function.
**How to avoid:** Pause is consumed **only** inside `onlyTradingKey`. Owner withdrawal
functions carry `onlyOwner nonReentrant` and nothing pause-related. Write an explicit test:
`pause()` then assert owner `withdrawERC20`/`withdrawERC1155` still succeed.
**Warning signs:** Any `whenNotPaused` (or a custom equivalent) on a function that is not
trading-key-gated.

### Pitfall 2: Reentrancy via ERC-1155 receiver hooks
**What goes wrong:** `withdrawERC1155` → `safeTransferFrom` → `onERC1155Received` on the
recipient → recipient re-enters the vault before the first call's state settles.
**Why it happens:** ERC-1155 transfer hooks fire after the balance update but reentrancy
guards are often only on top-level user functions, and the inherited `ERC1155Holder` hooks
are easy to overlook as entry points.
**How to avoid:** `nonReentrant` on `withdrawERC1155` (and `withdrawERC20` for symmetry and
future-proofing). PITFALLS.md Pitfall 5 explicitly assigns "apply `nonReentrant` globally
from the start" to Phase 1 — cheaper now than retrofitting. Note the inherited
`ERC1155Holder` hooks in Phase 1 are no-op (just return selectors), so they need no guard
*yet*; later phases that add logic to overridden hooks must guard them. Follow
checks-effects-interactions in every entrypoint.
**Warning signs:** `slither` flags reentrancy; invariant test detects a balance
inconsistency under a recursive ERC-1155 callback.

### Pitfall 3: Wrong import prefix (`openzeppelin-contracts/` vs `@openzeppelin/contracts/`)
**What goes wrong:** Imports written as `import ".../openzeppelin-contracts/contracts/..."`
fail to resolve; `forge build` errors with "file not found."
**Why it happens:** STACK.md's install snippet shows the old `openzeppelin-contracts/=`
remapping form. The repo's actual `remappings.txt` uses `@openzeppelin/contracts/=`.
**How to avoid:** Use the `@openzeppelin/contracts/...` prefix exactly as in the verified
import block above. `[VERIFIED: remappings.txt]`
**Warning signs:** `forge build` "Source not found" on an OZ import.

### Pitfall 4: `nonReentrant` functions calling each other
**What goes wrong:** OZ `ReentrancyGuard` uses one shared `_status` flag — a `nonReentrant`
function calling another `nonReentrant` function reverts with `ReentrancyGuardReentrantCall`.
**Why it happens:** Tempting to factor a shared internal helper but mark it `nonReentrant` too.
**How to avoid:** In Phase 1 the two withdrawal functions are independent and never call each
other, so this does not bite — but note it for later phases. If shared logic is needed, make
the inner function `private`/`internal` and leave the guard only on the external entrypoint.
`[VERIFIED: ReentrancyGuard.sol — single `_status`, doc comment states this constraint]`

### Pitfall 5: `supportsInterface` ambiguity if more ERC-165 bases are added later
**What goes wrong:** `ERC1155Holder` overrides `supportsInterface` from `ERC165`. If a future
phase inherits another contract that also implements `supportsInterface`, Solidity demands an
explicit `override(...)` list naming all bases.
**Why it happens:** Multiple inheritance diamond on `ERC165`.
**How to avoid:** Not an issue in Phase 1 (`ERC1155Holder` is the only ERC-165 base). Just be
aware when Phase 4 adds EIP-1271 — `isValidSignature` is not an ERC-165 interface so it likely
stays clean, but flag it for the Phase 4 researcher.
**Warning signs:** Compiler error "Derived contract must override function supportsInterface."

## Runtime State Inventory

> Not applicable. Phase 1 is greenfield contract creation, not a rename/refactor/migration.
> No stored data, live service config, OS-registered state, secrets, or build artifacts carry
> a prior name. (Verified: `src/` contains only empty `interfaces/` and `libraries/` directories;
> no existing `PolymarketVault.sol`.)

## Code Examples

### Trading-key rotation, revocation, and pause (owner-only admin)
```solidity
// All four functions are onlyOwner. Events feed off-chain monitoring + Phase 7 invariants.
event TradingKeyRotated(address indexed previousKey, address indexed newKey);
event Paused(address indexed by);
event Unpaused(address indexed by);

function setTradingKey(address newKey) external onlyOwner {
    emit TradingKeyRotated(tradingKey, newKey);   // newKey may be address(0) — that revokes
    tradingKey = newKey;
}

function revokeTradingKey() external onlyOwner {  // explicit alias for clarity (ACCS-03)
    emit TradingKeyRotated(tradingKey, address(0));
    tradingKey = address(0);
}

function pause() external onlyOwner {
    paused = true;
    emit Paused(msg.sender);
}

function unpause() external onlyOwner {
    paused = false;
    emit Unpaused(msg.sender);
}
```

### Two-step ownership handover (inherited — no code to write, only to test)
```solidity
// From Ownable2Step.sol — already provided by the base contract:
//   transferOwnership(address newOwner) onlyOwner  -> sets _pendingOwner, emits OwnershipTransferStarted
//   acceptOwnership()                              -> caller must be _pendingOwner; emits OwnershipTransferred
//   pendingOwner() view                            -> returns the pending owner
// Test flow:
//   vm.prank(owner);    vault.transferOwnership(newOwner);
//   assertEq(vault.owner(), owner);                  // unchanged until accepted
//   assertEq(vault.pendingOwner(), newOwner);
//   vm.prank(newOwner); vault.acceptOwnership();
//   assertEq(vault.owner(), newOwner);
```

### Minimal test mocks (project-owned — see Don't-Hand-Roll caveat below)
```solidity
// test/unit/mocks/MockERC20.sol  — OZ ERC20Mock IS importable as an alternative:
//   import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
//   (it exposes mint(account,amount) and burn(account,amount) — VERIFIED: ERC20Mock.sol read)
// A USDC-realistic mock should set decimals() to 6; OZ ERC20Mock defaults to 18.
// For Phase 1 custody tests decimals are irrelevant, so ERC20Mock is sufficient.

// test/unit/mocks/MockERC1155.sol — MUST be project-owned. There is NO OZ ERC1155Mock,
// and solady's MockERC1155 lives under lib/solady/test/ which is NOT reachable through the
// `solady/=lib/solady/src/` remapping. Write a thin one:
pragma solidity 0.8.24;
import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
contract MockERC1155 is ERC1155 {
    constructor() ERC1155("") {}
    function mint(address to, uint256 id, uint256 amount) external { _mint(to, id, amount, ""); }
}
```
`[VERIFIED: lib/openzeppelin-contracts/contracts/mocks/token/ — ERC20Mock.sol present, no ERC1155Mock;
lib/openzeppelin-contracts/contracts/token/ERC1155/ERC1155.sol present (concrete base);
lib/solady/test/utils/mocks/MockERC1155.sol exists but is outside the remapped src path]`

## State of the Art

| Old Approach | Current Approach | When Changed | Impact |
|--------------|------------------|--------------|--------|
| OZ v4 `Ownable` constructor took no args (owner = deployer) | OZ v5 `Ownable(address initialOwner)` — owner is an explicit constructor arg | OZ v5.0 (Oct 2023) | The vault must pass `owner_` explicitly via `Ownable(owner_)`; a deployer-as-owner assumption is wrong. `[VERIFIED: Ownable.sol v5.0.0 header + constructor]` |
| OZ v4 `ERC1155Receiver` / `ERC1155Holder` from `token/ERC1155/utils/` with string-revert internals | OZ v5 `ERC1155Holder` (same path) — `ERC1155Receiver` base merged in; custom errors | OZ v5.0 | Import path is `token/ERC1155/utils/ERC1155Holder.sol` and it still composes via `ERC165`. `[VERIFIED: ERC1155Holder.sol v5.1.0 header]` |
| OZ v4 used `require` strings | OZ v5 uses custom errors (`OwnableUnauthorizedAccount`, `ReentrancyGuardReentrantCall`, `EnforcedPause`, `SafeERC20FailedOperation`) | OZ v5.0 | Tests must `vm.expectRevert(Ownable.OwnableUnauthorizedAccount.selector)` (or the encoded error with args), not `vm.expectRevert("Ownable: caller is not the owner")`. |

**Deprecated/outdated:**
- OZ v4 string-revert assertions in tests — replace with custom-error selectors.
- `Ownable` (one-step) for a custody contract — superseded by `Ownable2Step` per ACCS-05.

## Assumptions Log

| # | Claim | Section | Risk if Wrong |
|---|-------|---------|---------------|
| A1 | A custom `bool paused` flag is preferable to inheriting OZ `Pausable`. | Standard Stack / Pattern, Pitfall 1 | Low — CONTEXT explicitly allows either; both satisfy ACCS-04. If the planner prefers `Pausable`, the only requirement is that pause gate trading actions, not owner withdrawal. |
| A2 | `redeemPositions`-style or convenience-deposit functions are out of scope for Phase 1. | Phase Requirements (CUST-03) | Low — CONTEXT states no bespoke deposit function is required; a convenience depositor is optional. |
| A3 | Test mocks for ERC-20/ERC-1155 are project-owned (or OZ `ERC20Mock` for the ERC-20 side). | Code Examples | Low — verified no ERC-1155 mock is reachable via remappings; writing a 6-line mock is trivial and standard. |

**Note:** All OZ API claims in this research are `[VERIFIED]` by reading the actual v5.1.0
source files — they are not assumptions. The table above lists only genuine design-choice
assumptions, all low-risk and all already sanctioned by CONTEXT.

## Open Questions (RESOLVED)

1. **Should `withdrawERC1155` hardcode the CTF token address or take it as a parameter?**
   - What we know: CONTEXT specifies `withdrawERC1155(uint256 id, address to, uint256 amount)` —
     i.e. CTF address not a parameter. But the CTF (ConditionalTokens) address is owner-configurable
     and not introduced until Phase 6 (DEPL-02).
   - What's unclear: Phase 1 has no CTF address pinned, so a hardcoded form has nothing to point at.
   - RESOLVED: For Phase 1, make `withdrawERC1155` take `IERC1155 token` as a parameter
     (generic, mirrors `withdrawERC20(IERC20 token, ...)`). This is consistent with "the owner
     withdrawing their own assets is always permitted" and avoids depending on a not-yet-existing
     CTF address. The planner can revisit narrowing it once the CTF address storage exists.

2. **Should the ABI-enumeration / "no generic call" test be a unit test or a separate artifact?**
   - What we know: CONTEXT/specifics ask for a test documenting that the ABI exposes no
     arbitrary-call selector, extensible as trading entrypoints are added.
   - What's unclear: Foundry has no built-in ABI introspection cheatcode; the test is effectively
     an assertion that no `execute`/`multicall`/`delegatecall` function exists.
   - RESOLVED: Implement it as a unit test that (a) asserts the contract has no fallback/receive
     that forwards calls, and (b) is a documented checklist the planner extends each phase. A
     low-tech but durable form: a test with explicit comments enumerating every external selector
     and asserting each is either `onlyOwner` or (later) `onlyTradingKey` — never generic.

## Environment Availability

| Dependency | Required By | Available | Version | Fallback |
|------------|------------|-----------|---------|----------|
| Foundry `forge` | Build + test | ✓ | 1.2.2 | — |
| solc 0.8.24 | Compilation | ✓ (cached) | 0.8.24 | — |
| openzeppelin-contracts | All OZ imports | ✓ (`lib/` submodule) | 5.1.0 | — |
| forge-std | Test framework | ✓ (`lib/` submodule) | 1.16.1 | — |
| solady | Phase 4 only — not used here | ✓ (`lib/` submodule) | 0.1.26 | — |
| Polygon RPC | Fork/integration tests | ✗ (no network) | — | Phase 1 needs none — all tests are offline unit + invariant |

**Missing dependencies with no fallback:** none — Phase 1 is fully offline-provable.
**Missing dependencies with fallback:** Polygon RPC is unavailable, but Phase 1 requires no
fork tests (CONTEXT confirms success is provable with offline unit tests). Do not write
anything under `test/integration/` this phase.

## Validation Architecture

> `.planning/config.json` was not present in the read set; `nyquist_validation` is therefore
> treated as enabled (default). Phase 1 is fully validatable offline.

### Test Framework
| Property | Value |
|----------|-------|
| Framework | Foundry `forge` 1.2.2 with forge-std 1.16.1 |
| Config file | `foundry.toml` (default profile; `no_match_path = "test/integration/**"`) |
| Quick run command | `forge test --match-contract PolymarketVault` |
| Full suite command | `forge test` (runs `test/unit/**` + `test/invariant/**`; excludes `test/integration/**`) |

### Phase Requirements → Test Map
| Req ID | Behavior | Test Type | Automated Command | File Exists? |
|--------|----------|-----------|-------------------|-------------|
| CUST-01 | Vault holds USDC + ERC-1155 balances | unit | `forge test --match-test test_HoldsERC20AndERC1155 -vvv` | ❌ Wave 0 |
| CUST-02 | Inbound ERC-1155 transfer accepted (receiver hooks) | unit | `forge test --match-test test_AcceptsIncomingERC1155` | ❌ Wave 0 |
| CUST-03 | Deposit via plain transfer lands in vault balance | unit | `forge test --match-test test_DepositLandsInBalance` | ❌ Wave 0 |
| WTHD-01 | Owner withdraws ERC-20; non-owner reverts | unit | `forge test --match-test test_WithdrawERC20` | ❌ Wave 0 |
| WTHD-02 | Owner withdraws ERC-1155; non-owner reverts | unit | `forge test --match-test test_WithdrawERC1155` | ❌ Wave 0 |
| WTHD-03 | No trading-key path moves assets out | unit | `forge test --match-test test_NoGenericCallSurface` | ❌ Wave 0 |
| ACCS-01 | Owner and trading-key roles are distinct | unit | `forge test --match-test test_RolesSeparate` | ❌ Wave 0 |
| ACCS-02 | Owner rotates trading key; non-owner cannot | unit | `forge test --match-test test_RotateTradingKey` | ❌ Wave 0 |
| ACCS-03 | Owner revokes trading key (set to address(0)) | unit | `forge test --match-test test_RevokeTradingKey` | ❌ Wave 0 |
| ACCS-04 | Pause gates trading actions; owner withdrawal still works while paused | unit | `forge test --match-test test_PauseGatesTradingOnly` | ❌ Wave 0 |
| ACCS-05 | Two-step ownership transfer + accept | unit | `forge test --match-test test_TwoStepOwnership` | ❌ Wave 0 |
| ACCS-06 | No generic/arbitrary external call exists | unit | `forge test --match-test test_NoGenericCallSurface` | ❌ Wave 0 |
| (invariant) | No non-owner state transition moves assets out of the vault | invariant | `forge test --match-contract VaultCustodyInvariant` | ❌ Wave 0 |

### Sampling Rate
- **Per task commit:** `forge build` + `forge test --match-contract PolymarketVault`
- **Per wave merge:** `forge test` (full offline suite)
- **Phase gate:** `forge test` green, `forge fmt --check` clean, before `/gsd-verify-work`

### Wave 0 Gaps
- [ ] `test/unit/PolymarketVault.t.sol` — covers CUST-01..03, WTHD-01..03, ACCS-01..06
- [ ] `test/unit/mocks/MockERC20.sol` — USDC stand-in (or use `@openzeppelin/contracts/mocks/token/ERC20Mock.sol`)
- [ ] `test/unit/mocks/MockERC1155.sol` — CTF outcome-token stand-in (project-owned; no reachable OZ/solady mock)
- [ ] `test/invariant/VaultCustody.invariant.t.sol` — "no non-owner moves assets out" handler-based invariant; seeds the Phase 7 suite
- [ ] No framework install needed — Foundry + forge-std already present.

## Security Domain

> `security_enforcement` not found in config read set — treated as enabled.

### Applicable ASVS Categories

ASVS is a web-app standard; for a smart-contract custody vault the equivalent controls map
to access control, cryptographic correctness, and reentrancy. Translated:

| ASVS Category | Applies | Standard Control |
|---------------|---------|-----------------|
| V2 Authentication | yes | On-chain `msg.sender` checks — `onlyOwner` (from `Ownable`), `onlyTradingKey` modifier. Never `tx.origin`. |
| V3 Session Management | no | No sessions in a stateless-call contract. |
| V4 Access Control | yes | Two distinct roles; owner-only withdrawal + admin; trading-key gated and pausable/revocable. The core of this phase. |
| V5 Input Validation | yes | Constructor rejects zero owner (via `Ownable`); withdrawal `to`/`amount` are owner-supplied (owner is trusted for their own funds — no extra validation needed). |
| V6 Cryptography | no (Phase 1) | No signature verification in Phase 1; deferred to Phase 4 (EIP-1271). |

### Known Threat Patterns for an immutable Solidity custody vault

| Pattern | STRIDE | Standard Mitigation |
|---------|--------|---------------------|
| Trading key drains funds (T1) | Elevation of Privilege | Structural — zero `onlyTradingKey` withdrawal/transfer paths; all withdrawal is `onlyOwner`. |
| Trading key grants token allowance to an attacker (T7) | Elevation of Privilege | No trading-key-callable `approve`/`setApprovalForAll`; Phase 1 exposes no approval function at all. |
| Reentrancy via ERC-1155 receiver hook (T9) | Tampering | `nonReentrant` on withdrawal entrypoints; checks-effects-interactions. |
| Generic-call escape hatch defeats the model (ACCS-06) | Elevation of Privilege | No `execute`/`multicall`/`delegatecall`; narrow typed entrypoints only; ABI-enumeration test. |
| Accidental loss of withdrawal authority via mistyped transfer | Denial of Service | `Ownable2Step` — the new owner must `acceptOwnership()`. |
| Emergency pause locks owner out of their own funds | Denial of Service | Pause gates `onlyTradingKey` only; owner withdrawal is never pause-gated. |
| Non-standard ERC-20 (USDC) silent transfer failure | Tampering | `SafeERC20.safeTransfer` — handles no-bool-return tokens. |
| Upgrade slot as a withdrawal bypass | Elevation of Privilege | Immutable contract — no proxy, no upgrade slot (locked decision). |

## Project Constraints (from CLAUDE.md / project docs)

`./CLAUDE.md` (the repo-local one read for this phase) is the user-global instruction file —
it contains git/PR workflow, tool-usage, and delegation discipline, none of which constrain
the Solidity contract design. The binding build/test constraints come from STATE.md's
"Build, Test & Environment" block and `foundry.toml`:

- `pragma solidity 0.8.24;` exactly; `evm_version = paris`.
- Unit tests under `test/unit/`, invariant tests under `test/invariant/` — both run by default `forge test`.
- Fork/integration tests under `test/integration/` — **do not write or run any in Phase 1**;
  excluded by `no_match_path` and the orchestrator owns the integration run.
- No network: never `forge install`/`forge update`/`git clone`/`curl`. All deps are vendored.
- `forge fmt` config: `line_length = 120`, `tab_width = 4`, `bracket_spacing = true`, `int_types = "long"`.
- Immutable contract — no proxy, no upgradeability (locked project decision).
- No generic external call — ACCS-06, load-bearing.

## Sources

### Primary (HIGH confidence — read directly this session)
- `lib/openzeppelin-contracts/contracts/access/Ownable2Step.sol` (v5.1.0) — abstract, no own constructor, `transferOwnership`/`acceptOwnership`/`pendingOwner`, `OwnershipTransferStarted` event.
- `lib/openzeppelin-contracts/contracts/access/Ownable.sol` (v5.0.0) — `constructor(address initialOwner)`, reverts `OwnableInvalidOwner(address(0))`; `onlyOwner`; `OwnableUnauthorizedAccount` error.
- `lib/openzeppelin-contracts/contracts/token/ERC1155/utils/ERC1155Holder.sol` (v5.1.0) — `onERC1155Received`/`onERC1155BatchReceived` return selectors; `supportsInterface` override.
- `lib/openzeppelin-contracts/contracts/token/ERC1155/IERC1155Receiver.sol` / `IERC1155.sol` — receiver interface and `safeTransferFrom`/`safeBatchTransferFrom` signatures.
- `lib/openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol` (v5.1.0) — `nonReentrant`, single `_status`, `ReentrancyGuardReentrantCall` error.
- `lib/openzeppelin-contracts/contracts/utils/Pausable.sol` (v5.0.0) — `whenNotPaused`/`whenPaused`, `EnforcedPause`/`ExpectedPause` errors (referenced for the alternatives analysis).
- `lib/openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol` (v5.1.0) — `safeTransfer` signature and `_callOptionalReturn` behavior.
- `lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol` — `transfer`/`balanceOf`/`approve` signatures.
- `lib/openzeppelin-contracts/contracts/mocks/token/ERC20Mock.sol` — importable test mock with `mint`/`burn`.
- `remappings.txt`, `foundry.toml`, `.gitmodules`, repo directory tree — verified remappings, solc/evm config, dependency versions, existing `test/{unit,invariant,integration}` dirs.

### Secondary (project research — HIGH confidence, on-chain facts pre-verified)
- `.planning/research/STACK.md`, `ARCHITECTURE.md`, `PITFALLS.md` — stack rationale, anti-patterns, Pitfall 5 (reentrancy → Phase 1), threat model T1/T7/T9.
- `.planning/phases/01-.../01-CONTEXT.md` — locked implementation decisions for this phase.
- `.planning/REQUIREMENTS.md`, `STATE.md` — requirement definitions, build/test/environment constraints.

### Tertiary (LOW confidence)
- None. No network sources used (no network access); no unverified claims.

## Metadata

**Confidence breakdown:**
- Standard stack: HIGH — every OZ v5.1.0 API verified by reading the installed source files.
- Architecture: HIGH — three-base-inheritance pattern is the canonical OZ custody-vault shape; constructor wiring verified against `Ownable`/`Ownable2Step` source.
- Pitfalls: HIGH — drawn from project PITFALLS.md (on-chain-verified) plus source-confirmed `ReentrancyGuard` single-`_status` constraint and the verified remapping prefix.

**Research date:** 2026-05-22
**Valid until:** Stable — the dependencies are vendored at pinned versions; this research stays valid as long as `lib/` is not updated.
