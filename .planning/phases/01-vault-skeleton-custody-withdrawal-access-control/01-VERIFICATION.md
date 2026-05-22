---
phase: 01-vault-skeleton-custody-withdrawal-access-control
verified: 2026-05-22T00:00:00Z
status: passed
score: 15/15 must-haves verified
overrides_applied: 0
re_verification: false
---

# Phase 01: Vault Skeleton — Custody, Withdrawal, Access Control — Verification Report

**Phase Goal:** The structural guarantee exists and is proven — the immutable PolymarketVault custodies USDC + ERC-1155 outcome tokens, only the owner (withdrawal key) can withdraw, and the trading-key role can be rotated, revoked, and emergency-paused, with no trading-key path to move assets out.
**Verified:** 2026-05-22
**Status:** PASSED
**Re-verification:** No — initial verification

---

## Build Gate

`forge build` — **Compiler run successful** (solc 0.8.24, no errors, no warnings on phase files).

## Test Gate

`forge test` — **15 tests passed, 0 failed, 0 skipped** across 4 suites:

| Suite | Tests | Result |
|---|---|---|
| `VaultSkeletonSmokeTest` | 1 | PASS |
| `VaultCustodyTest` | 6 | PASS |
| `VaultAccessControlTest` | 7 | PASS |
| `VaultCustodyInvariant` | 1 (256 runs × 64 depth) | PASS |

---

## Goal Achievement

### Observable Truths

| # | Truth | Status | Evidence |
|---|---|---|---|
| 1 | PolymarketVault compiles under solc 0.8.24 with no errors | VERIFIED | `forge build` → "Compiler run successful" |
| 2 | Vault accepts incoming ERC-1155 transfers (receiver hooks return correct selectors) | VERIFIED | `ERC1155Holder` inherited; `test_AcceptsIncomingERC1155` (single + batch) passes; `tryDepositERC1155ViaTransfer`/`ViaBatchTransfer` on invariant fuzz path |
| 3 | Owner can withdraw ERC-20 and ERC-1155 to an external address | VERIFIED | `test_WithdrawERC20`, `test_WithdrawERC1155`, `test_SkeletonDepositWithdrawCycle` all pass; event assertions confirmed |
| 4 | Non-owner withdrawal call reverts with `OwnableUnauthorizedAccount` | VERIFIED | Asserted in `test_WithdrawERC20`, `test_WithdrawERC1155` for both arbitrary attacker and trading key |
| 5 | Vault exposes no generic/arbitrary external-call function | VERIFIED | `grep` confirms 0 hits for `execute|multicall|delegatecall|setApprovalForAll` in non-comment lines; `test_NoGenericCallSurface` asserts raw unknown-selector call returns `success == false`; no fallback/receive forwarding |
| 6 | Deploy script constructs the vault against an EVM with (owner, tradingKey) | VERIFIED | `script/DeployVault.s.sol` compiles; reads env vars with sane defaults; wraps in `startBroadcast/stopBroadcast` |
| 7 | USDC and ERC-1155 deposits land in vault balance | VERIFIED | `test_HoldsERC20AndERC1155`, `test_DepositLandsInBalance` pass |
| 8 | Inbound ERC-1155 accepted via receiver hooks (single and batch) | VERIFIED | `test_AcceptsIncomingERC1155` exercises both `safeTransferFrom` and `safeBatchTransferFrom` |
| 9 | Owner can rotate the trading key; non-owners cannot | VERIFIED | `test_RotateTradingKey` passes; `TradingKeyRotated` event asserted |
| 10 | Owner can revoke the trading key; both `revokeTradingKey()` and `setTradingKey(address(0))` work | VERIFIED | `test_RevokeTradingKey` passes |
| 11 | Emergency pause gates trading key only — owner withdrawal succeeds while paused | VERIFIED | `test_PauseGatesTradingOnly` explicitly asserts `withdrawERC20` and `withdrawERC1155` succeed while `paused() == true`; neither withdrawal function references `paused` |
| 12 | Two-step ownership transfer — proposed owner gains control only after `acceptOwnership()` | VERIFIED | `test_TwoStepOwnership` passes; asserts attacker cannot accept; ownership moves only on pending-owner call |
| 13 | Every external mutator enumerated; none is generic; none is trading-key-callable | VERIFIED | Inline enumeration table in `test_NoGenericCallSurface`; `test_NoTradingKeyEntrypoint` pranks as trading key against all 7 external mutators and asserts each reverts |
| 14 | No trading-key state-transition sequence moves assets out of the vault | VERIFIED | `invariant_NonOwnerCannotDrainVault` holds across 256 runs × 64 depth = 16,384 calls, 0 reverts |
| 15 | `onlyTradingKey` modifier defined but applied to no function | VERIFIED | `grep -cE '\bonlyTradingKey\b' src/PolymarketVault.sol` → 1 (definition only); no function carries it |

**Score: 15/15 truths verified**

### Required Artifacts

| Artifact | Min Lines | Actual | Key Patterns | Status |
|---|---|---|---|---|
| `src/PolymarketVault.sol` | 60 | 147 | `contract PolymarketVault is Ownable2Step, ERC1155Holder, ReentrancyGuard` at line 25 | VERIFIED |
| `test/unit/mocks/MockERC20.sol` | — | 23 | `contract MockERC20 is ERC20`; `mint`; `decimals()` returns 6 | VERIFIED |
| `test/unit/mocks/MockERC1155.sol` | — | 17 | `contract MockERC1155 is ERC1155`; `mint` | VERIFIED |
| `test/unit/VaultSkeleton.smoke.t.sol` | — | 62 | `contract VaultSkeletonSmokeTest`; `withdrawERC20` | VERIFIED |
| `test/unit/VaultCustody.t.sol` | 80 | 197 | `contract VaultCustodyTest`; `new PolymarketVault`; `MockERC1155` | VERIFIED |
| `test/unit/VaultAccessControl.t.sol` | 100 | 291 | `contract VaultAccessControlTest`; `setTradingKey`; enumeration table | VERIFIED |
| `test/invariant/VaultCustody.invariant.t.sol` | — | 79 | `contract VaultCustodyInvariant`; `targetContract` | VERIFIED |
| `test/invariant/handlers/VaultHandler.sol` | — | 170 | `contract VaultHandler`; `PolymarketVault`; ghost variables | VERIFIED |
| `script/DeployVault.s.sol` | — | 29 | `contract DeployVault`; `new PolymarketVault` | VERIFIED |

### Key Link Verification

| From | To | Via | Status |
|---|---|---|---|
| `src/PolymarketVault.sol` | `@openzeppelin/contracts/access/Ownable2Step.sol` | `is Ownable2Step` | VERIFIED (line 25) |
| `src/PolymarketVault.sol` | `@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol` | `is ERC1155Holder` | VERIFIED (line 25) |
| `test/unit/VaultSkeleton.smoke.t.sol` | `src/PolymarketVault.sol` | `withdrawERC20` call in cycle test | VERIFIED (lines 52–53) |
| `test/unit/VaultCustody.t.sol` | `src/PolymarketVault.sol` | `new PolymarketVault` in setUp | VERIFIED (line 36) |
| `test/unit/VaultCustody.t.sol` | `test/unit/mocks/MockERC1155.sol` | inbound ERC-1155 transfer test | VERIFIED (MockERC1155 deployed and used) |
| `test/unit/VaultAccessControl.t.sol` | `src/PolymarketVault.sol` | `setTradingKey`, `pause`, all role functions | VERIFIED |
| `test/invariant/VaultCustody.invariant.t.sol` | `test/invariant/handlers/VaultHandler.sol` | `targetContract(address(handler))` | VERIFIED (line 59) |
| `test/invariant/handlers/VaultHandler.sol` | `src/PolymarketVault.sol` | fuzzed non-owner vault calls | VERIFIED (vault calls throughout) |

### Data-Flow Trace (Level 4)

Not applicable — this is a smart-contract/test phase with no dynamic rendering components. The Solidity state flows are verified by passing tests.

### Behavioral Spot-Checks

| Behavior | Command | Result | Status |
|---|---|---|---|
| Full suite passes offline | `forge test -vv` | 15 passed, 0 failed, 0 skipped | PASS |
| Invariant holds 256×64 | `forge test --match-contract VaultCustodyInvariant` | 256 runs, 16384 calls, 0 reverts | PASS |
| Build clean | `forge build` | "Compiler run successful" | PASS |

### Requirements Coverage

| Requirement | Source Plan | Description | Status | Evidence |
|---|---|---|---|---|
| CUST-01 | 01-01, 01-02 | Vault holds USDC and ERC-1155 | SATISFIED | `test_HoldsERC20AndERC1155` PASS |
| CUST-02 | 01-01, 01-02 | Vault accepts inbound ERC-1155 transfers | SATISFIED | `test_AcceptsIncomingERC1155` (single + batch) PASS |
| CUST-03 | 01-01, 01-02 | Deposit via plain transfer to vault address | SATISFIED | `test_DepositLandsInBalance` PASS |
| WTHD-01 | 01-01, 01-02 | Only owner can withdraw ERC-20 | SATISFIED | `test_WithdrawERC20` — owner success + non-owner/trading-key reverts |
| WTHD-02 | 01-01, 01-02 | Only owner can withdraw ERC-1155 | SATISFIED | `test_WithdrawERC1155` — owner success + non-owner/trading-key reverts |
| WTHD-03 | 01-03 | No trading-key-callable function moves assets out | SATISFIED | `test_NoTradingKeyEntrypoint` — all 7 mutators revert for trading key |
| ACCS-01 | 01-03 | Owner (withdrawal key) and trading key are distinct roles | SATISFIED | `test_RolesSeparate` PASS |
| ACCS-02 | 01-03 | Owner can rotate trading key | SATISFIED | `test_RotateTradingKey` PASS |
| ACCS-03 | 01-03 | Owner can revoke trading key | SATISFIED | `test_RevokeTradingKey` PASS |
| ACCS-04 | 01-03 | Owner can emergency-pause all trading-key actions | SATISFIED | `test_PauseGatesTradingOnly` PASS |
| ACCS-05 | 01-03 | Ownership transfer is two-step | SATISFIED | `test_TwoStepOwnership` PASS |
| ACCS-06 | 01-03 | Trading key acts only through narrow typed entrypoints | SATISFIED | `test_NoGenericCallSurface` PASS; 0 generic-call patterns in contract |

All 12 requirement IDs from PLAN frontmatter accounted for. REQUIREMENTS.md traceability table marks all 12 Complete for Phase 1.

### Anti-Patterns Found

None. Scan result:
- `TBD/FIXME/XXX` debt markers: 0 hits across all phase files.
- `return null / return {} / return []` stubs: none in production contract.
- No `execute`, `multicall`, `delegatecall`, `approve`, `setApprovalForAll` in `src/PolymarketVault.sol` (grep confirms 0).
- No `fallback()` or `receive()` forwarding.
- `onlyTradingKey` appears exactly once (modifier definition); applied to zero functions — documented with `// solhint-disable-next-line no-unused-vars` and NatSpec explaining Phase 1 intent.

### Human Verification Required

None. All phase-goal properties are structurally verifiable and machine-confirmed:
- Contract compilation is binary (success/failure).
- Access-control gates are asserted by passing Foundry tests with typed error selectors.
- The "no generic call" property is asserted at both static (grep) and runtime (raw `call` returning `success == false`) levels.
- The pause-does-not-gate-withdrawal property is asserted by `test_PauseGatesTradingOnly` with both asset types.
- The invariant proves the floor across 16,384 fuzzed non-owner call sequences.

### Gaps Summary

No gaps. The phase goal — structural guarantee that the immutable PolymarketVault custodies USDC + ERC-1155, only the owner withdraws, and the trading key has no asset-extraction path — is fully proven by the offline test suite.

---

_Verified: 2026-05-22_
_Verifier: Claude (gsd-verifier)_
