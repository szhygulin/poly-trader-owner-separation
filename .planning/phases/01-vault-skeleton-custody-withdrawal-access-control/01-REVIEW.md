---
phase: 01-vault-skeleton-custody-withdrawal-access-control
reviewed: 2026-05-22T00:00:00Z
depth: standard
files_reviewed: 9
files_reviewed_list:
  - src/PolymarketVault.sol
  - test/unit/mocks/MockERC20.sol
  - test/unit/mocks/MockERC1155.sol
  - test/unit/VaultSkeleton.smoke.t.sol
  - script/DeployVault.s.sol
  - test/unit/VaultCustody.t.sol
  - test/unit/VaultAccessControl.t.sol
  - test/invariant/VaultCustody.invariant.t.sol
  - test/invariant/handlers/VaultHandler.sol
findings:
  critical: 0
  warning: 4
  info: 5
  total: 9
status: issues_found
---

# Phase 1: Code Review Report

**Reviewed:** 2026-05-22
**Depth:** standard
**Files Reviewed:** 9
**Status:** issues_found

## Summary

Reviewed the Phase 1 funds-custody vault (`PolymarketVault.sol`), its two mocks, deploy
script, three unit-test suites, and the invariant suite plus handler. The build compiles
clean on solc 0.8.24; all 14 offline tests pass including the 256-run invariant.

The core security posture is sound. The withdrawal/trading-role separation holds as a
structural guarantee: both `withdrawERC20` and `withdrawERC1155` are `onlyOwner`, there
is no `execute`/multicall/delegatecall surface, no `approve`/`setApprovalForAll`
entrypoint, no call-forwarding `fallback`/`receive`, and the emergency pause correctly
does NOT gate owner withdrawal. SafeERC20 is used for the ERC-20 path, `nonReentrant`
guards both withdrawals, and checks-effects-interactions is respected (the contract
holds no internal accounting that an external-call reentrancy could corrupt).

No BLOCKER-class defects were found. Four WARNINGs are reported. The most consequential
is a dead-code ordering bug in the `onlyTradingKey` modifier: the `TradingKeyRevoked`
revert branch is structurally unreachable, so when Phase 3 attaches trading entrypoints
a revoked trading key will surface the wrong error. The remaining WARNINGs concern test
and invariant coverage gaps that weaken the Phase 1 assurance claims (zero-address
withdrawal recipient untested, invariant suite's revert-tolerance masking, missing
batch-receiver coverage in the invariant). Info items are minor robustness and
consistency notes.

## Warnings

### WR-01: `onlyTradingKey` modifier ordering makes `TradingKeyRevoked` unreachable

**File:** `src/PolymarketVault.sol:63-68`
**Issue:** The modifier checks `msg.sender != tradingKey` before checking
`tradingKey == address(0)`:

```solidity
modifier onlyTradingKey() {
    if (msg.sender != tradingKey) revert NotTradingKey();
    if (tradingKey == address(0)) revert TradingKeyRevoked();
    if (paused) revert TradingPaused();
    _;
}
```

The second branch can only execute when `msg.sender == tradingKey` AND
`tradingKey == address(0)` — i.e. `msg.sender == address(0)`. No EVM transaction can
have `address(0)` as `msg.sender`, so `revert TradingKeyRevoked()` is dead code and the
`TradingKeyRevoked` error is permanently unreachable. When the trading key is revoked
(`tradingKey == address(0)`), any caller hits `NotTradingKey` instead of the
purpose-built `TradingKeyRevoked`. This is harmless in Phase 1 (the modifier is unused),
but it is a latent logic defect: Phase 3 attaches real trading entrypoints to this
modifier, and a revoked-key caller will then receive a misleading error, complicating
incident triage and any client-side error handling that branches on the selector.
**Fix:** Order the revoked-state check first so it is reachable:

```solidity
modifier onlyTradingKey() {
    if (tradingKey == address(0)) revert TradingKeyRevoked();
    if (msg.sender != tradingKey) revert NotTradingKey();
    if (paused) revert TradingPaused();
    _;
}
```

This also fails the revoked state earlier and more cheaply. Add a Phase 3 test that
calls a trading entrypoint with the key revoked and asserts `TradingKeyRevoked`.

### WR-02: Withdrawal to `address(0)` is untested and not blocked — silent fund loss on owner mistake

**File:** `src/PolymarketVault.sol:113-128`; `test/unit/VaultCustody.t.sol:115-168`
**Issue:** Neither `withdrawERC20` nor `withdrawERC1155` validates `to != address(0)`,
and no test exercises the zero-recipient case. `SafeERC20.safeTransfer` to `address(0)`
will revert on a standard ERC-20 (OZ ERC20 blocks zero-address transfers), but the vault
gives no guarantee about the production USDC implementation, and `IERC1155.safeTransferFrom`
behavior to `address(0)` is token-dependent — a non-reverting token would burn the
position with no recovery path. For a funds-custody contract the recipient address is
the single highest-consequence parameter; relying on the token to reject a zero address
is a fragile, untested assumption. This is a robustness gap rather than an exploitable
vulnerability (only the owner can trigger it), hence WARNING not BLOCKER.
**Fix:** Add an explicit guard and a covering test:

```solidity
error ZeroRecipient();
// in each withdraw function, before the transfer:
if (to == address(0)) revert ZeroRecipient();
```

### WR-03: Invariant suite tolerates reverts and never exercises owner withdrawal — weaker guarantee than claimed

**File:** `test/invariant/VaultCustody.invariant.t.sol:34-61`; `foundry.toml` (`fail_on_revert = false`); `test/invariant/handlers/VaultHandler.sol:86-128`
**Issue:** The invariant is asserted with `fail_on_revert = false` and every handler
action is additionally wrapped in `try/catch`. The handler's non-owner action functions
(`tryWithdrawERC20`, `tryWithdrawERC1155`, `trySetTradingKey`, `tryPause`) therefore
cannot fail the run by reverting — but they also cannot fail it by *succeeding* in a way
that does not move the tracked balance. The only thing the invariant proves is the
balance assertion in `invariant_NonOwnerCannotDrainVault`. That is a real guarantee, but
two coverage gaps weaken it relative to what the suite docstring claims ("NO non-owner
state-transition sequence can move assets out"):

1. The handler never has the vault paused or the trading key rotated to a fuzzed actor
   in a way that is then exercised against a withdrawal — `trySetTradingKey` and
   `tryPause` only ever run as non-owners, so they are guaranteed no-ops and contribute
   nothing to the state space.
2. The owner withdrawal path is never driven, so the invariant cannot detect a
   checks-effects-interactions or accounting regression introduced in later phases when
   the floor stops being "the full deposited total."

**Fix:** For Phase 1 this is acceptable as a seed, but document the limitation
explicitly in the suite header (the current header overstates coverage). When later
phases add trading-key actions, either drop the redundant per-handler `try/catch` in
favor of a single `fail_on_revert` policy, or keep `try/catch` and add ghost-variable
assertions that a caught revert left state unchanged — otherwise a handler action that
silently succeeds-then-self-corrects would pass unnoticed.

### WR-04: Invariant suite does not exercise the ERC-1155 batch-receiver hook

**File:** `test/invariant/handlers/VaultHandler.sol:77-81`; `test/invariant/VaultCustody.invariant.t.sol`
**Issue:** `VaultHandler.tryDepositERC1155` mints directly to the vault
(`ctf.mint(address(vault), ...)`), which bypasses `onERC1155Received` and
`onERC1155BatchReceived` entirely — minting does not invoke receiver hooks the way
`safeTransferFrom`/`safeBatchTransferFrom` do. The unit suite covers single and batch
inbound transfers (`VaultCustody.t.sol:57-92`), but the invariant — the suite the
docstring frames as the structural custody guarantee — never drives an inbound
`safeBatchTransferFrom`. If a later phase overrides `onERC1155BatchReceived` (e.g. to add
deposit accounting), a regression that rejects or mis-accounts a batch deposit would not
be caught by the invariant.
**Fix:** Add a handler action that performs a real `safeTransferFrom` /
`safeBatchTransferFrom` from a funded non-owner actor into the vault, so the receiver
hooks are on the fuzzed path. Track the deposited total the same way as the existing
ghost variables.

## Info

### IN-01: Inconsistent parameter order between the two withdrawal functions

**File:** `src/PolymarketVault.sol:113,125`
**Issue:** `withdrawERC20(IERC20 token, address to, uint256 amount)` places `to` second;
`withdrawERC1155(IERC1155 token, uint256 id, address to, uint256 amount)` places `to`
third. A caller (or a future internal helper) that mentally generalizes the signature
can transpose `id` and `to`. Both are owner-only so this is a usability/maintainability
note, not a security finding.
**Fix:** Consider `withdrawERC1155(IERC1155 token, address to, uint256 id, uint256 amount)`
so `(token, to, ...)` is the stable prefix across both functions. If changed, update the
WTHD-03 enumeration comment and the tests.

### IN-02: No event emitted on construction recording the initial trading key

**File:** `src/PolymarketVault.sol:75-77`
**Issue:** The constructor sets `tradingKey = tradingKey_` without emitting
`TradingKeyRotated`. `Ownable` emits `OwnershipTransferred` on construction, so
off-chain indexers can reconstruct the owner from genesis but must read storage (or the
constructor calldata) to learn the initial trading key — there is no log for it. Every
subsequent change emits `TradingKeyRotated`, so the event history has a gap at index 0.
**Fix:** Emit `TradingKeyRotated(address(0), tradingKey_)` in the constructor for a
complete, log-derivable history of the trading-key role.

### IN-03: `withdrawERC1155` always passes empty `data` to the receiver hook

**File:** `src/PolymarketVault.sol:126`
**Issue:** `token.safeTransferFrom(address(this), to, id, amount, "")` hardcodes empty
`data`. This is correct and safe for Phase 1 (the owner withdraws to a plain recipient),
but if a future recipient is a contract that needs callback data the entrypoint cannot
supply it. Noting for completeness — no change required this phase.
**Fix:** None for Phase 1. If a later phase needs to forward `data`, add it as a typed
parameter rather than reaching for a generic call surface.

### IN-04: `MockERC1155` returns an empty metadata URI

**File:** `test/unit/mocks/MockERC1155.sol:11`
**Issue:** `ERC1155("")` sets an empty URI. Harmless for custody tests, but if any later
test asserts on `uri(id)` it will get an empty string. Test-fixture only.
**Fix:** None required; optionally set a placeholder URI if later tests need it.

### IN-05: Deploy script default trading key of `address(0)` ships a revoked-from-deploy vault silently

**File:** `script/DeployVault.s.sol:19`
**Issue:** `vm.envOr("VAULT_TRADING_KEY", address(0))` means a `forge script` run with
no env var deploys a vault whose trading role is revoked. The contract intentionally
permits this state, and the script logs the trading key, so it is observable — but an
operator who forgets to set `VAULT_TRADING_KEY` for a real deploy gets a vault that
cannot trade until the owner rotates the key. The log line is the only signal.
**Fix:** For Phase 1 this is acceptable (the docstring states the default is
intentional). Before a mainnet deploy, consider failing the script when
`VAULT_TRADING_KEY` is unset on a broadcast run, or printing a louder warning, so a
revoked-from-deploy vault is a deliberate choice rather than a forgotten env var.

---

_Reviewed: 2026-05-22_
_Reviewer: Claude (gsd-code-reviewer)_
_Depth: standard_
