// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { ERC1155Holder } from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC1155 } from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import { IConditionalTokens } from "./interfaces/IConditionalTokens.sol";
import { Order, SignatureType, Side } from "./libraries/OrderStructs.sol";
import { OrderHashLib } from "./libraries/OrderHashLib.sol";
import { IExchange } from "./interfaces/IExchange.sol";
import { ICollateralOnramp } from "./interfaces/ICollateralOnramp.sol";
import { ICollateralOfframp } from "./interfaces/ICollateralOfframp.sol";
import { ICtfCollateralAdapter } from "./interfaces/ICtfCollateralAdapter.sol";
import { ECDSA } from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @title PolymarketVault
/// @notice Immutable custody vault that holds USDC (ERC-20) and Polymarket
///         outcome tokens (ERC-1155 CTF positions). Two roles are separated by
///         design: the owner is the sole withdrawal authority, and a distinct
///         `tradingKey` is the restricted role that later phases attach trading
///         entrypoints to. The structural guarantee established here is that no
///         trading-key path can ever move assets out of the vault.
/// @dev    Inherits OpenZeppelin `Ownable2Step` (two-step ownership transfer),
///         `ERC1155Holder` (inbound ERC-1155 receiver hooks), and
///         `ReentrancyGuard` (withdrawal reentrancy protection). The contract is
///         immutable — no proxy, no upgrade slot. There is intentionally no
///         generic external-call surface (`execute` / multicall / delegatecall)
///         and no `approve` / `setApprovalForAll` entrypoint in this phase.
contract PolymarketVault is Ownable2Step, ERC1155Holder, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice The restricted trading-key role. Owner-settable; `address(0)`
    ///         means the role is revoked. No function consumes this role yet —
    ///         later phases attach trading entrypoints gated by the
    ///         trading-key modifier defined below.
    address public tradingKey;

    /// @notice Emergency-pause flag. When true, every trading-key action is
    ///         blocked. Owner withdrawal is deliberately NOT gated by this flag —
    ///         the owner must be able to recover funds during an incident.
    bool public paused;

    /// @notice The Gnosis Conditional Tokens Framework (CTF) the vault splits /
    ///         merges / redeems through. Owner-settable only — the trading key
    ///         can NEVER change it. `address(0)` means the integration is not
    ///         yet configured; the CTF entrypoints have no usable target until
    ///         the owner sets it.
    IConditionalTokens public conditionalTokens;

    /// @notice The underlying collateral asset (USDC / USDC.e on Polygon under
    ///         V2) the vault splits into outcome tokens via the CTF and
    ///         wraps into PMCT via the V2 `CollateralOnramp`. Owner-settable
    ///         only — the trading key can NEVER change it. The vault grants
    ///         this token a max allowance scoped to exactly the configured
    ///         CTF (and to no other address) so `splitPosition` can pull
    ///         collateral; the trading key has no allowance-granting path.
    /// @dev    UNDER V2: the meaning of this slot was sharpened — it is the
    ///         underlying USDC variant (USDC.e canonical for Polymarket binary
    ///         markets), NOT the trading collateral. The trading collateral
    ///         is PMCT (`pmct` below). Owner deposits of either USDC or USDC.e
    ///         still go through `withdrawERC20` symmetrically (token-agnostic
    ///         recovery path). The storage slot is preserved for
    ///         backward-compatibility with Phase 1 / Phase 3 tests that
    ///         pre-date the V2 retrofit.
    IERC20 public collateral;

    /// @notice The V2 Polymarket trading collateral token (PMCT — the
    ///         `CollateralToken` proxy at `0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB`
    ///         on Polygon mainnet). Owner-settable only — the trading key can
    ///         NEVER change it. The vault grants this token a max allowance to
    ///         exactly the configured Exchange (set by `setExchange`) so V2
    ///         settlement can pull PMCT on BUY fills the vault makes.
    /// @dev    UNDER V2 the Exchange settles in PMCT, not in raw USDC. The
    ///         vault must hold PMCT (acquired via `wrapCollateral`) for any
    ///         BUY order it places to settle. `address(0)` means PMCT is not
    ///         yet configured — in that state `setExchange` reverts
    ///         `PmctNotSet` because granting a max allowance against a zero
    ///         spender or a zero token would be a useless / reverting
    ///         operation. See §6 of `04-V2-DELTA.md`.
    address public pmct;

    /// @notice The V2 `CollateralOnramp` address — the contract the vault
    ///         calls (`wrapCollateral`) to convert USDC.e into PMCT. Owner-
    ///         settable only. `address(0)` means the wrap path is not yet
    ///         configured; `wrapCollateral` reverts in that state.
    /// @dev    On Polygon mainnet: `0x93070a847efEf7F70739046A929D47a521F5B8ee`.
    ///         Permissionless `wrap(asset, to, amount)` per V2 source.
    address public collateralOnramp;

    /// @notice The V2 `CollateralOfframp` address — the contract the vault
    ///         calls (`unwrapCollateral`) to convert PMCT back into USDC.e.
    ///         Owner-settable only. `address(0)` means the unwrap path is not
    ///         yet configured; `unwrapCollateral` reverts in that state.
    /// @dev    On Polygon mainnet: `0x2957922Eb93258b93368531d39fAcCA3B4dC5854`.
    ///         Permissionless `unwrap(asset, to, amount)` per V2 source.
    address public collateralOfframp;

    /// @notice The V2 `CtfCollateralAdapter` address — the contract the vault
    ///         routes Phase 3 CTF actions (`splitPosition` / `mergePositions` /
    ///         `redeemPositions`) through under V2. Owner-settable only — the
    ///         trading key has NO callable path here. `address(0)` means the
    ///         CTF actions path is not yet configured; each entrypoint reverts
    ///         `AdapterNotSet` in that state.
    /// @dev    On Polygon mainnet: `0xADa100874d00e3331D00F2007a9c336a65009718`.
    ///         The adapter wraps the legacy Gnosis CTF: it pulls PMCT from
    ///         the vault, unwraps to USDC.e internally, calls the legacy CTF,
    ///         and ships outcome tokens (standard Gnosis CTF ERC-1155) back
    ///         to the vault. See §6.3 / §9.3 of `04-V2-DELTA.md`.
    ///
    ///         The vault grants this address a max PMCT allowance and an
    ///         ERC-1155 `setApprovalForAll(true)` on the legacy Gnosis CTF
    ///         via `setCtfAdapter`. The legacy `conditionalTokens` storage
    ///         slot is RETAINED (the Gnosis CTF address is unchanged across
    ///         V1/V2 — `0x4D97DCd97eC945f40cF65F87097ACe5EA0476045`); the
    ///         adapter is a SECOND integration target alongside the CTF, not
    ///         a replacement for it.
    address public ctfAdapter;

    /// @notice The Polymarket CTF Exchange the vault routes CLOB orders
    ///         through. Owner-settable only — the trading key can NEVER change
    ///         it. `address(0)` means the integration is not yet configured;
    ///         in that state the EIP-1271 `isValidSignature` path returns
    ///         non-magic for every order because hash recomputation against
    ///         `exchange = address(0)` cannot match the live Exchange's hash.
    address public exchange;

    /// @notice EIP-1271 magic value (`bytes4(keccak256("isValidSignature(bytes32,bytes)"))`).
    ///         Returned by `isValidSignature` when every validation step
    ///         passes; every rejection path returns `bytes4(0)`.
    bytes4 internal constant EIP1271_MAGIC_VALUE = 0x1626ba7e;

    /// @notice A whitelisted Polymarket binary market: a CTF `conditionId`
    ///         (the mapping key) paired with its two complementary ERC-1155
    ///         outcome token ids (YES / NO `positionId`s). A zero `yesTokenId`
    ///         means the conditionId is not whitelisted — presence is encoded by
    ///         a non-zero record, cleared with `delete`.
    struct Market {
        uint256 yesTokenId;
        uint256 noTokenId;
    }

    /// @notice Whitelisted markets keyed by CTF `conditionId`. A zero
    ///         `yesTokenId` in the record means the conditionId is not
    ///         whitelisted — `addMarket` rejects a zero `yesTokenId`, so a
    ///         present market always has a non-zero record.
    mapping(bytes32 => Market) public markets;

    /// @notice Reverse index: outcome `tokenId` -> its market's `conditionId`.
    ///         Covers BOTH the YES and NO token ids of every whitelisted market
    ///         so a trading path holding only a `tokenId` (a CLOB order
    ///         references the market solely via `tokenId`) can resolve and check
    ///         it. A zero value means the `tokenId` is not whitelisted.
    mapping(uint256 => bytes32) public tokenToCondition;

    // ============================================================
    // Phase 5.1 — Loss-Guardrails (CLOB-03 / GRD-01..04)
    // ============================================================
    //
    // New storage is APPENDED after the existing Phase 1-4 slots so the
    // earlier layout is preserved byte-for-byte (CLAUDE.md "Surgical Changes"
    // + Pitfall "Storage layout change in Phase 5.1 corrupts Phase 4 slot
    // reads" from 05.1-RESEARCH §"Known Threat Patterns").

    /// @notice Per-epoch state — packed into a single storage slot
    ///         (64+64+128=256). Read ONCE per `isValidSignature` step 8d.
    ///         `length == 0` disables the epoch-cap check entirely
    ///         (the accumulator is treated as the lifetime accumulator
    ///         and never rolls).
    /// @dev    `startTime`   — Unix-seconds timestamp at which the current
    ///                         epoch began. Reset by `setEpochLength` (D-03)
    ///                         and by the lazy mutating rollover inside
    ///                         `_applyFillSettlement` (D-07 companion).
    ///         `length`      — Epoch length in seconds. Owner-configurable
    ///                         via `setEpochLength`. Zero disables the gate.
    ///         `netDeployed` — PMCT-denominated accumulator advanced by
    ///                         `recordFillSettlement[s]` (off-chain monitor
    ///                         is the owner-trusted data source — see D-01
    ///                         and 05.1-RESEARCH §"Pattern 2").
    struct EpochState {
        uint64 startTime;
        uint64 length;
        uint128 netDeployed;
    }

    /// @notice Packed epoch state — single SLOAD inside `isValidSignature`
    ///         step 8d. Internal because the struct mixes uint64/uint128
    ///         fields; the external read surface is `epochState()`.
    EpochState internal _epochState;

    /// @notice Per-epoch PMCT deployment cap (PMCT base units).
    ///         Owner-configurable via `setEpochCap`. Zero disables the
    ///         cap check in step 8d (gate is opt-in).
    uint128 public epochCap;

    /// @notice Cumulative loss state — packed into a single storage slot
    ///         (128+128=256). `threshold == 0` disables the auto-trip
    ///         (the breaker can still be tripped explicitly via a future
    ///         setter, but no `recordFillSettlement` will flip it).
    /// @dev    `realizedLoss` — Cumulative PMCT loss accumulator advanced
    ///                          by `recordFillSettlement[s]`. Monotonic
    ///                          non-decreasing between `resetLossBreaker`
    ///                          calls (D-04 / GRD-02).
    ///         `threshold`    — Owner-configurable trip threshold.
    struct LossState {
        uint128 realizedLoss;
        uint128 threshold;
    }

    /// @notice Packed loss state — single SLOAD inside the threshold-check
    ///         branch of `_applyFillSettlement`. Internal; external read
    ///         surface is `lossState()`.
    LossState internal _lossState;

    /// @notice Loss-breaker tripped flag. True iff a prior `_applyFillSettlement`
    ///         observed `realizedLoss >= threshold` with `threshold != 0`.
    ///         Reset only via `resetLossBreaker()` (owner-only). When true,
    ///         `isValidSignature` step 8a returns `bytes4(0)` for every
    ///         trading-key order. Does NOT gate owner withdrawal or
    ///         redemption — preserves WTHD-01/02.
    bool public lossBreakerTripped;

    /// @notice Per-tokenId implied-price band in basis points (0..10000).
    ///         Packed into a single mapping-value slot (64+64+8=136 bits,
    ///         fits in one slot). `configured == false` means no band is
    ///         set — step 8c treats unconfigured tokens as PASS-THROUGH
    ///         (gate is opt-in per market, matching existing pause +
    ///         whitelist defaults per D-02 specifics).
    /// @dev    `lowerBp == upperBp` is permitted (locked-price band).
    ///         `lowerBp == 0` is permitted (no floor). `upperBp` MUST
    ///         be `<= 10000` (validated by `setPriceBand`).
    struct PriceBand {
        uint64 lowerBp;
        uint64 upperBp;
        bool configured;
    }

    /// @notice Per-tokenId price bands. Internal — external read surface
    ///         is `priceBand(tokenId)`.
    mapping(uint256 tokenId => PriceBand) internal _priceBands;

    /// @notice Per-orderHash fill-replay protection. `recordFillSettlement`
    ///         reverts `FillAlreadyRecorded(orderHash)` on a second call
    ///         with the same hash (D-01). Public for off-chain monitor
    ///         to verify replay state without RPC `eth_call` boilerplate.
    mapping(bytes32 orderHash => bool) public recordedFills;

    /// @notice Thrown when a trading-key-gated call is made by a non-trading-key.
    error NotTradingKey();
    /// @notice Thrown when a trading-key-gated call is made while the role is revoked.
    error TradingKeyRevoked();
    /// @notice Thrown when a trading-key-gated call is made while the vault is paused.
    error TradingPaused();
    /// @notice Thrown when a withdrawal names `address(0)` as the recipient —
    ///         the recipient is the highest-consequence withdrawal parameter, so
    ///         the vault rejects a zero address rather than relying on the token.
    error ZeroRecipient();
    /// @notice Thrown when `addMarket` is called with a zero `conditionId`.
    error ZeroConditionId();
    /// @notice Thrown when `addMarket` is called with a zero outcome token id.
    error ZeroTokenId();
    /// @notice Thrown when a market's two outcome token ids are identical.
    error DuplicateTokenId();
    /// @notice Thrown when `addMarket` targets an already-whitelisted `conditionId`.
    error MarketAlreadyWhitelisted();
    /// @notice Thrown when an outcome token id is already mapped to another market.
    error TokenAlreadyMapped();
    /// @notice Thrown when `removeMarket`, or a CTF entrypoint, targets a
    ///         `conditionId` that is not whitelisted.
    error MarketNotWhitelisted();
    /// @notice Thrown when `redeemPositions` is called by neither the trading
    ///         key nor the owner.
    error NotTradingKeyOrOwner();
    /// @notice Thrown when `splitPosition` / `mergePositions` is called with a
    ///         zero `amount` — a no-op that would only waste gas and emit a
    ///         meaningless event.
    error ZeroAmount();
    /// @notice Thrown when `splitPosition` requests a split larger than the
    ///         vault's collateral balance. A purpose-built vault error so the
    ///         trading key and off-chain tooling can distinguish "insufficient
    ///         vault balance" from an opaque inner CTF/allowance revert.
    error InsufficientCollateral();
    /// @notice Thrown when `pauseUserOnExchange` / `unpauseUserOnExchange` is
    ///         called before the owner has configured the Exchange address.
    ///         Surfaces a typed vault-side error so callers can distinguish
    ///         "vault not wired" from an opaque inner Exchange failure.
    error ExchangeNotSet();
    /// @notice Thrown when `setExchange` is called before the owner has
    ///         configured PMCT (the V2 trading collateral). Granting an
    ///         Exchange allowance over `address(0)` would revert in
    ///         `forceApprove`; failing fast with a typed error makes the
    ///         missing-config root cause explicit.
    error PmctNotSet();
    /// @notice Thrown when `setPmct(address(0))` is called while any
    ///         downstream integration that consumes PMCT (`exchange`,
    ///         `ctfAdapter`, or `collateralOfframp`) is still wired. Clearing
    ///         PMCT in that state would leave the downstream holding a stale
    ///         max allowance to a now-orphaned PMCT slot and would also
    ///         transition the vault to `pmct == 0 && exchange != 0` — a state
    ///         from which `splitPosition` / `mergePositions` revert with an
    ///         opaque "call to zero-code address" rather than the typed
    ///         `PmctNotSet`. The canonical un-wiring order is: unwire each
    ///         downstream via its own setter first, then clear PMCT.
    error PmctInUseByDownstream();
    /// @notice Thrown when `wrapCollateral` / `setCollateralOnramp` is called
    ///         before the owner has configured the V2 `CollateralOnramp`
    ///         address. Typed error so the missing-wiring failure mode is
    ///         distinguishable from an opaque inner-onramp revert.
    error CollateralOnrampNotSet();
    /// @notice Thrown when `unwrapCollateral` / `setCollateralOfframp` is
    ///         called before the owner has configured the V2 `CollateralOfframp`
    ///         address. Symmetric counterpart to `CollateralOnrampNotSet`.
    error CollateralOfframpNotSet();
    /// @notice Thrown when `wrapCollateral` is called while the underlying
    ///         (`collateral`) is unset — there is no asset to wrap.
    error CollateralNotSet();
    /// @notice Thrown when `splitPosition` / `mergePositions` / `redeemPositions`
    ///         is called before the owner has configured the V2
    ///         `CtfCollateralAdapter` address. Surfaces a typed vault-side
    ///         error so the missing-wiring failure mode is distinguishable
    ///         from an opaque inner adapter / CTF revert.
    error AdapterNotSet();
    /// @notice Thrown only by Phase 5.1 explicit-revert paths (not by
    ///         `isValidSignature`, which uses `bytes4(0)` rejections). Reserved
    ///         so a future mutator that wants a typed revert (e.g., a setter
    ///         that fails when the breaker is tripped) can use this canonical
    ///         error rather than introducing a name overlap.
    error LossBreakerActive();
    /// @notice Reserved typed-revert counterpart to step 8b's `bytes4(0)`
    ///         rejection. `isValidSignature` itself returns `bytes4(0)` per
    ///         the EIP-1271 contract; this error is for any future mutator
    ///         that wants to reject zero amounts with a typed revert.
    error OrderAmountZero();
    /// @notice Reserved typed-revert counterpart to step 8c's pass-through
    ///         on `configured == false`. Step 8c does NOT revert on an
    ///         unconfigured band (gate is opt-in per D-02), but mutators
    ///         that want to require a band can use this typed error.
    error PriceBandUnconfigured(uint256 tokenId);
    /// @notice Reserved typed-revert counterpart to step 8c's `bytes4(0)`
    ///         rejection on out-of-band orders.
    error PriceOutOfBand(uint256 tokenId, uint256 impliedBp, uint64 lowerBp, uint64 upperBp);
    /// @notice Reserved typed-revert counterpart to step 8d's `bytes4(0)`
    ///         rejection on cap-exceeding orders.
    error EpochCapExceeded(uint128 netDeployed, uint128 makerAmount, uint128 epochCap);
    /// @notice Thrown by `recordFillSettlement[s]` when the supplied
    ///         orderHash has already been recorded (per-orderHash
    ///         dedupe, D-01). The batched variant deduplicates
    ///         intra-batch via the same map — a batch that repeats an
    ///         orderHash inside itself reverts on the second occurrence.
    error FillAlreadyRecorded(bytes32 orderHash);
    /// @notice Thrown by `setPriceBand` / `setMarketBand` when the
    ///         submitted bounds violate the contract (`upperBp > 10000`
    ///         or `lowerBp > upperBp`). `lowerBp == upperBp` is permitted
    ///         (locked-price band).
    error PriceBandInvalid(uint64 lowerBp, uint64 upperBp);
    /// @notice Thrown by `recordFillSettlements` when the three input
    ///         arrays do not all have the same length.
    error ArrayLengthMismatch();

    /// @notice Emitted when the trading key is rotated or revoked (revoke = `newKey` is zero).
    event TradingKeyRotated(address indexed previousKey, address indexed newKey);
    /// @notice Emitted when the vault is emergency-paused.
    event Paused(address indexed by);
    /// @notice Emitted when the vault is unpaused.
    event Unpaused(address indexed by);
    /// @notice Emitted on every owner ERC-20 withdrawal.
    event ERC20Withdrawn(address indexed token, address indexed to, uint256 amount);
    /// @notice Emitted on every owner ERC-1155 withdrawal.
    event ERC1155Withdrawn(address indexed token, address indexed to, uint256 id, uint256 amount);
    /// @notice Emitted when the owner whitelists a market.
    event MarketWhitelisted(bytes32 indexed conditionId, uint256 yesTokenId, uint256 noTokenId);
    /// @notice Emitted when the owner removes a market from the whitelist.
    event MarketRemoved(bytes32 indexed conditionId);
    /// @notice Emitted when the owner sets or changes the Conditional Tokens address.
    event ConditionalTokensSet(address indexed previous, address indexed current);
    /// @notice Emitted when the owner sets or changes the USDC collateral address.
    event CollateralSet(address indexed previous, address indexed current);
    /// @notice Emitted when the owner sets or changes the Polymarket CTF
    ///         Exchange address. Allowance reconfiguration is performed in
    ///         the setter (revoke-then-grant); the event records only the
    ///         storage transition.
    event ExchangeSet(address indexed previous, address indexed current);
    /// @notice Emitted when the owner sets or changes the V2 trading-collateral
    ///         (PMCT) address. Allowance reconfiguration on the Exchange side
    ///         lives in `setExchange` — this setter only updates storage.
    event PmctSet(address indexed previous, address indexed current);
    /// @notice Emitted when the owner sets or changes the V2
    ///         `CollateralOnramp` address. Allowance reconfiguration is
    ///         performed in the setter (revoke-then-grant on the underlying);
    ///         the event records only the storage transition.
    event CollateralOnrampSet(address indexed previous, address indexed current);
    /// @notice Emitted when the owner sets or changes the V2
    ///         `CollateralOfframp` address. Symmetric to `CollateralOnrampSet`.
    event CollateralOfframpSet(address indexed previous, address indexed current);
    /// @notice Emitted when the owner sets or changes the V2
    ///         `CtfCollateralAdapter` address. Allowance reconfiguration
    ///         (PMCT + CTF ERC-1155) is performed in the setter
    ///         (revoke-then-grant); the event records only the storage
    ///         transition.
    event CtfAdapterSet(address indexed previous, address indexed current);
    /// @notice Emitted when the owner wraps `amount` of the underlying
    ///         (`collateral`) into PMCT via the configured `CollateralOnramp`.
    event CollateralWrapped(uint256 amount);
    /// @notice Emitted when the owner unwraps `amount` of PMCT into the
    ///         underlying (`collateral`) via the configured `CollateralOfframp`.
    event CollateralUnwrapped(uint256 amount);
    /// @notice Emitted when the trading key splits collateral into a complete
    ///         binary outcome-token set.
    event PositionsSplit(bytes32 indexed conditionId, uint256 amount);
    /// @notice Emitted when the trading key merges a complete binary
    ///         outcome-token set back into collateral.
    event PositionsMerged(bytes32 indexed conditionId, uint256 amount);
    /// @notice Emitted when the trading key or the owner redeems resolved
    ///         outcome-token positions for collateral.
    event PositionsRedeemed(bytes32 indexed conditionId);
    /// @notice Emitted by `setEpochCap` on every transition. Records the
    ///         prior and new caps for off-chain monitoring; zero on either
    ///         side denotes "gate disabled".
    event EpochCapSet(uint128 oldCap, uint128 newCap);
    /// @notice Emitted by `setEpochLength` AND by the lazy mutating
    ///         rollover inside `_applyFillSettlement`. Records the
    ///         prior and new lengths plus the `block.timestamp` at which
    ///         the epoch was reset (D-03 — config change = clean state).
    ///         A `setEpochLength` emission has `oldLength` distinct from
    ///         `newLength` in the common case; the lazy-rollover emission
    ///         is intentionally NOT raised from here (the rollover only
    ///         resets `startTime` and `netDeployed`, not `length`, and
    ///         is observable via `FillSettlementRecorded.newEpochNetDeployed`
    ///         alone — keeping `EpochReset` exclusive to owner-initiated
    ///         resets simplifies the off-chain monitor's state machine).
    event EpochReset(uint64 oldLength, uint64 newLength, uint64 timestamp);
    /// @notice Emitted by `setLossThreshold`. Threshold change does NOT
    ///         auto-clear an already-tripped breaker (D-04 / pause-precedent).
    event LossThresholdSet(uint128 oldThreshold, uint128 newThreshold);
    /// @notice Emitted by `setPriceBand` and (twice) by `setMarketBand`.
    ///         `lowerBp == upperBp` is permitted (locked-price band).
    event PriceBandSet(uint256 indexed tokenId, uint64 lowerBp, uint64 upperBp);
    /// @notice Emitted by `_applyFillSettlement` on every recorded fill —
    ///         single + batched variants both go through it. Includes the
    ///         post-write accumulator values so off-chain monitors can
    ///         reconcile without an extra RPC.
    event FillSettlementRecorded(
        bytes32 indexed orderHash,
        uint256 pmctDeployedDelta,
        uint256 realizedLossDelta,
        uint128 newEpochNetDeployed,
        uint128 newRealizedLoss
    );
    /// @notice Emitted exactly ONCE per trip cycle by `_applyFillSettlement`
    ///         when `realizedLoss >= threshold` AND the breaker was previously
    ///         false (`threshold != 0` is required — `threshold == 0` disables
    ///         the auto-trip).
    event LossBreakerTripped(uint128 realizedLoss, uint128 threshold);
    /// @notice Emitted by `resetLossBreaker`. Records the `block.timestamp`
    ///         and the cumulative realized loss observed BEFORE the reset
    ///         (so the monitor can replay the trip-cycle ledger).
    event LossBreakerReset(uint64 timestamp, uint128 realizedLossBefore);

    /// @notice Restricts a call to the active trading key while the vault is not paused.
    /// @dev    INTENTIONALLY UNUSED in Phase 1 — the gate is defined now so the
    ///         access-control scaffold is complete; later phases (CTF, CLOB,
    ///         guardrails) attach real trading entrypoints to it. Applying it to
    ///         any function in this phase would be a requirement violation.
    ///
    ///         The revoked-state check is FIRST so it is reachable: if it ran
    ///         after the `msg.sender != tradingKey` check, a revoked role
    ///         (`tradingKey == address(0)`) could only reach `TradingKeyRevoked`
    ///         when `msg.sender == address(0)`, which no EVM transaction can
    ///         produce. Ordering it first makes a revoked-key caller surface the
    ///         purpose-built `TradingKeyRevoked` error and fails cheaper.
    // solhint-disable-next-line no-unused-vars
    modifier onlyTradingKey() {
        if (tradingKey == address(0)) revert TradingKeyRevoked();
        if (msg.sender != tradingKey) revert NotTradingKey();
        if (paused) revert TradingPaused();
        _;
    }

    /// @notice Deploys the vault with an owner (withdrawal key) and a trading key.
    /// @param  owner_      The withdrawal-key owner. Must be non-zero — `Ownable`
    ///                     reverts `OwnableInvalidOwner` on a zero address.
    /// @param  tradingKey_ The initial trading key. May be `address(0)` —
    ///                     revoked-from-deploy is a legitimate state.
    constructor(address owner_, address tradingKey_) Ownable(owner_) {
        tradingKey = tradingKey_;
    }

    /// @notice Rotates the trading key to a new address (owner only).
    /// @dev    `newKey` may be `address(0)`, which revokes the role.
    /// @param  newKey The new trading-key address.
    function setTradingKey(address newKey) external onlyOwner {
        emit TradingKeyRotated(tradingKey, newKey);
        tradingKey = newKey;
    }

    /// @notice Revokes the trading key, disabling every trading-key action (owner only).
    /// @dev    Explicit alias for `setTradingKey(address(0))` for caller clarity.
    function revokeTradingKey() external onlyOwner {
        emit TradingKeyRotated(tradingKey, address(0));
        tradingKey = address(0);
    }

    /// @notice Emergency-pauses all trading-key actions (owner only).
    /// @dev    Does NOT affect owner withdrawal — the owner can always recover funds.
    function pause() external onlyOwner {
        paused = true;
        emit Paused(msg.sender);
    }

    /// @notice Lifts the emergency pause (owner only).
    function unpause() external onlyOwner {
        paused = false;
        emit Unpaused(msg.sender);
    }

    /// @notice Withdraws an ERC-20 token from the vault to an external address (owner only).
    /// @dev    Uses `SafeERC20.safeTransfer` to tolerate non-standard tokens such
    ///         as USDC. Not pause-gated — owner fund recovery must always succeed.
    ///         Reverts `ZeroRecipient` on a zero `to` rather than trusting the
    ///         token to reject it.
    /// @param  token  The ERC-20 token to withdraw.
    /// @param  to     The recipient of the withdrawn tokens.
    /// @param  amount The amount to withdraw.
    function withdrawERC20(IERC20 token, address to, uint256 amount) external onlyOwner nonReentrant {
        if (to == address(0)) revert ZeroRecipient();
        token.safeTransfer(to, amount);
        emit ERC20Withdrawn(address(token), to, amount);
    }

    /// @notice Withdraws an ERC-1155 token from the vault to an external address (owner only).
    /// @dev    `safeTransferFrom` invokes the recipient's `onERC1155Received`
    ///         hook — a reentrancy vector — hence `nonReentrant`. Not pause-gated.
    ///         Reverts `ZeroRecipient` on a zero `to`: `IERC1155` zero-address
    ///         behavior is token-dependent and a non-reverting token would burn
    ///         the position with no recovery path.
    /// @param  token  The ERC-1155 token to withdraw.
    /// @param  id     The token id to withdraw.
    /// @param  to     The recipient of the withdrawn tokens.
    /// @param  amount The amount to withdraw.
    function withdrawERC1155(IERC1155 token, uint256 id, address to, uint256 amount) external onlyOwner nonReentrant {
        if (to == address(0)) revert ZeroRecipient();
        token.safeTransferFrom(address(this), to, id, amount, "");
        emit ERC1155Withdrawn(address(token), to, id, amount);
    }

    /// @notice Whitelists a Polymarket market — a CTF `conditionId` and its two
    ///         complementary outcome token ids — making it tradeable (owner only).
    /// @dev    Owner-only configuration: NOT gated by the emergency `paused`
    ///         flag (pause gates trading, not owner config) and carries no
    ///         `nonReentrant` (no external call) — mirrors the `setTradingKey` /
    ///         `pause` admin precedent. The trading key is a non-owner and has
    ///         no callable path here — the structural shady-market block (T2).
    ///         The owner is trusted to verify off-chain that the token ids
    ///         correspond to the `conditionId`; on-chain derivation is Phase 3.
    ///         Rejections, in order: a zero `conditionId`, a zero outcome token
    ///         id, identical YES/NO token ids, an already-whitelisted
    ///         `conditionId`, and an outcome token id already mapped to another
    ///         market (a reverse-index collision).
    /// @param  conditionId The CTF condition id identifying the market.
    /// @param  yesTokenId  The ERC-1155 outcome token id of the YES position.
    /// @param  noTokenId   The ERC-1155 outcome token id of the NO position.
    function addMarket(bytes32 conditionId, uint256 yesTokenId, uint256 noTokenId) external onlyOwner {
        if (conditionId == bytes32(0)) revert ZeroConditionId();
        if (yesTokenId == 0 || noTokenId == 0) revert ZeroTokenId();
        if (yesTokenId == noTokenId) revert DuplicateTokenId();
        if (markets[conditionId].yesTokenId != 0) revert MarketAlreadyWhitelisted();
        if (tokenToCondition[yesTokenId] != bytes32(0) || tokenToCondition[noTokenId] != bytes32(0)) {
            revert TokenAlreadyMapped();
        }

        markets[conditionId] = Market({ yesTokenId: yesTokenId, noTokenId: noTokenId });
        tokenToCondition[yesTokenId] = conditionId;
        tokenToCondition[noTokenId] = conditionId;
        emit MarketWhitelisted(conditionId, yesTokenId, noTokenId);
    }

    /// @notice Removes a market from the whitelist; afterward neither the
    ///         `conditionId` nor either outcome token id resolves as whitelisted
    ///         (owner only).
    /// @dev    Owner-only configuration: NOT `paused`-gated, NO `nonReentrant` —
    ///         same precedent as `addMarket`. Copies the `Market` record into a
    ///         `memory` local BEFORE any `delete`: deleting `markets[conditionId]`
    ///         first would lose the token ids needed to clear the reverse index,
    ///         leaving an orphaned `tokenToCondition` entry that keeps a
    ///         de-whitelisted token resolving as whitelisted.
    ///
    ///         OPEN-ORDER OBLIGATION: de-whitelisting a market does NOT cancel
    ///         CLOB orders the trading key already placed on it. An open order
    ///         can still be matched and settled by the Polymarket operator after
    ///         removal. The owner must separately cancel any such orders — that
    ///         cancellation surface (`cancelOrder` / `incrementNonce`) is added
    ///         in Phase 4, and Phase 5 may enforce it. Phase 2 records the
    ///         obligation here; it adds no cancellation code.
    /// @param  conditionId The CTF condition id of the market to remove.
    function removeMarket(bytes32 conditionId) external onlyOwner {
        Market memory m = markets[conditionId];
        if (m.yesTokenId == 0) revert MarketNotWhitelisted();

        delete tokenToCondition[m.yesTokenId];
        delete tokenToCondition[m.noTokenId];
        delete markets[conditionId];
        emit MarketRemoved(conditionId);
    }

    /// @notice Sets or changes the Conditional Tokens Framework address the
    ///         vault splits / merges / redeems through (owner only).
    /// @dev    Owner-only configuration: NOT `paused`-gated and carries no
    ///         `nonReentrant` — owner config is never pause-gated and the only
    ///         external call is the trusted collateral token's `approve`, the
    ///         same precedent as `setTradingKey` / `addMarket`. The trading key
    ///         has no callable path here — the structural T-03-T7 block.
    ///
    ///         Allowance management: on reconfiguration the OLD CTF's USDC
    ///         allowance is zeroed FIRST (`forceApprove(oldCtf, 0)`) so no stale
    ///         max allowance is left to a decommissioned CTF; only then is the
    ///         new CTF approved. Both `forceApprove` calls are guarded on
    ///         collateral being set — a `forceApprove` against `address(0)`
    ///         collateral would revert, so the allowance grant is deferred until
    ///         both integration addresses are configured.
    /// @param  newCtf The new Conditional Tokens address. May be `address(0)`,
    ///                 which clears the integration (and zeroes the old CTF's
    ///                 allowance).
    function setConditionalTokens(address newCtf) external onlyOwner {
        address oldCtf = address(conditionalTokens);
        if (oldCtf != address(0) && address(collateral) != address(0)) {
            collateral.forceApprove(oldCtf, 0);
        }
        conditionalTokens = IConditionalTokens(newCtf);
        if (newCtf != address(0) && address(collateral) != address(0)) {
            collateral.forceApprove(newCtf, type(uint256).max);
        }
        emit ConditionalTokensSet(oldCtf, newCtf);
    }

    /// @notice Sets or changes the USDC collateral token the CTF splits into and
    ///         merges from (owner only).
    /// @dev    Owner-only configuration — NOT `paused`-gated, NO `nonReentrant`,
    ///         same precedent as `setConditionalTokens`. The trading key has no
    ///         callable path here.
    ///
    ///         The new collateral has no allowance to the CTF yet, so when a CTF
    ///         is already configured the new collateral is max-approved to it.
    ///         The grant is guarded on the CTF being set — a `forceApprove` to
    ///         an `address(0)` spender would revert, so it is deferred until
    ///         both integration addresses are configured.
    /// @param  newCollateral The new collateral token address. May be
    ///                        `address(0)`, which clears the integration.
    function setCollateral(address newCollateral) external onlyOwner {
        address oldCollateral = address(collateral);
        // Revoke OLD collateral's CTF allowance FIRST — revoke-then-grant
        // precedent (same shape `setConditionalTokens` already uses on its
        // own slot). Without this revoke, rotating from collateral A to
        // collateral B would leave the CTF holding a stale max allowance to
        // A — a Phase 1 carry-over made more visible by the V2 retrofit's
        // other setters all following the pattern correctly.
        if (oldCollateral != address(0) && address(conditionalTokens) != address(0)) {
            IERC20(oldCollateral).forceApprove(address(conditionalTokens), 0);
        }
        collateral = IERC20(newCollateral);
        if (newCollateral != address(0) && address(conditionalTokens) != address(0)) {
            IERC20(newCollateral).forceApprove(address(conditionalTokens), type(uint256).max);
        }
        emit CollateralSet(oldCollateral, newCollateral);
    }

    /// @notice Sets or changes the Polymarket CTF Exchange address the vault
    ///         routes CLOB orders through (owner only).
    /// @dev    Owner-only configuration: NOT `paused`-gated and carries no
    ///         `nonReentrant` — owner config is never pause-gated, and the
    ///         only external calls are the trusted collateral / CTF
    ///         `forceApprove` / `setApprovalForAll` calls. Mirrors the
    ///         `setConditionalTokens` precedent byte-for-byte. The trading key
    ///         has NO callable path here — the structural T-04-09 block.
    ///
    ///         Allowance management — revoke-then-grant (T-04-07 / Pitfall 6
    ///         of 04-RESEARCH): on reconfiguration the OLD Exchange's
    ///         allowances are zeroed FIRST so no stale max allowance is left
    ///         to a decommissioned Exchange that could later drain the vault
    ///         if compromised. Only then is the new Exchange granted. Both
    ///         allowance calls are guarded on the corresponding integration
    ///         (`collateral` / `conditionalTokens`) being set — calling
    ///         `forceApprove` against an `address(0)` collateral or
    ///         `setApprovalForAll` on an `address(0)` CTF would revert, so
    ///         the grant is deferred until both integration addresses are
    ///         configured.
    /// @param  newExchange The new Exchange address. May be `address(0)`,
    ///                     which clears the integration (and zeroes the old
    ///                     Exchange's allowances).
    function setExchange(address newExchange) external onlyOwner {
        // UNDER V2: the Exchange settles in PMCT (the V2 trading collateral
        // at `0xC011…2DFB`), NOT in raw USDC. The vault MUST grant PMCT
        // allowance to the Exchange. If PMCT is not yet configured, fail
        // fast with a typed error — otherwise the next reconfig would attempt
        // a `forceApprove` against `address(0)` PMCT.
        if (newExchange != address(0) && pmct == address(0)) revert PmctNotSet();

        address oldExchange = exchange;
        // Revoke OLD allowances FIRST — T-04-07 / Pitfall 6.
        if (oldExchange != address(0)) {
            if (pmct != address(0)) {
                IERC20(pmct).forceApprove(oldExchange, 0);
            }
            if (address(conditionalTokens) != address(0)) {
                IERC1155(address(conditionalTokens)).setApprovalForAll(oldExchange, false);
            }
        }
        exchange = newExchange;
        // Grant NEW allowances last — deferred when integrations are unset.
        if (newExchange != address(0)) {
            // PMCT-must-be-set was enforced at function entry — safe to grant.
            IERC20(pmct).forceApprove(newExchange, type(uint256).max);
            if (address(conditionalTokens) != address(0)) {
                IERC1155(address(conditionalTokens)).setApprovalForAll(newExchange, true);
            }
        }
        emit ExchangeSet(oldExchange, newExchange);
    }

    /// @notice Sets or changes the V2 trading-collateral (PMCT) address
    ///         (owner only).
    /// @dev    Owner-only configuration — NOT `paused`-gated, NO
    ///         `nonReentrant`. The trading key has no callable path here.
    ///
    ///         Allowance management — revoke-then-grant across EVERY wired
    ///         downstream consumer of PMCT (mirrors `setExchange` /
    ///         `setCtfAdapter` / `setCollateralOfframp` allowance discipline,
    ///         carried across the THREE downstream spenders at once). The
    ///         OLD PMCT's max allowance to each currently-wired downstream
    ///         (`exchange`, `ctfAdapter`, `collateralOfframp`) is revoked
    ///         FIRST so no stale allowance is left to a decommissioned PMCT.
    ///         Storage is then updated. If the NEW PMCT is non-zero, it is
    ///         max-approved to each currently-wired downstream so the
    ///         post-condition matches a fresh wiring sequence (`setPmct` →
    ///         `setExchange` / `setCtfAdapter` / `setCollateralOfframp`).
    ///
    ///         Clearing PMCT (`newPmct == address(0)`) is REJECTED while any
    ///         downstream that consumes PMCT is still wired — `PmctInUseByDownstream`.
    ///         This preserves the `setExchange` / `setCtfAdapter`
    ///         `pmct != address(0)` invariant in both directions: a wired
    ///         downstream cannot reach a stale state via `setPmct(0)` because
    ///         the symmetry now blocks that mis-sequence. The canonical
    ///         unwire order is: clear each downstream via its own setter
    ///         (passing `address(0)`) first, then `setPmct(address(0))`.
    /// @param  newPmct The new PMCT address. May be `address(0)` ONLY when
    ///                  every PMCT-consuming downstream (`exchange`,
    ///                  `ctfAdapter`, `collateralOfframp`) is already cleared.
    function setPmct(address newPmct) external onlyOwner {
        address oldPmct = pmct;

        // Block clearing PMCT while any downstream still consumes it.
        if (
            newPmct == address(0)
                && (exchange != address(0) || ctfAdapter != address(0) || collateralOfframp != address(0))
        ) {
            revert PmctInUseByDownstream();
        }

        // Revoke OLD PMCT's allowances to every currently-wired downstream
        // FIRST — revoke-then-grant precedent applied across the three
        // PMCT-consuming spenders simultaneously.
        if (oldPmct != address(0)) {
            if (exchange != address(0)) {
                IERC20(oldPmct).forceApprove(exchange, 0);
            }
            if (ctfAdapter != address(0)) {
                IERC20(oldPmct).forceApprove(ctfAdapter, 0);
            }
            if (collateralOfframp != address(0)) {
                IERC20(oldPmct).forceApprove(collateralOfframp, 0);
            }
        }

        pmct = newPmct;

        // Grant NEW PMCT max allowance to every currently-wired downstream
        // so the post-condition matches a fresh wiring sequence.
        if (newPmct != address(0)) {
            if (exchange != address(0)) {
                IERC20(newPmct).forceApprove(exchange, type(uint256).max);
            }
            if (ctfAdapter != address(0)) {
                IERC20(newPmct).forceApprove(ctfAdapter, type(uint256).max);
            }
            if (collateralOfframp != address(0)) {
                IERC20(newPmct).forceApprove(collateralOfframp, type(uint256).max);
            }
        }

        emit PmctSet(oldPmct, newPmct);
    }

    /// @notice Sets or changes the V2 `CollateralOnramp` address the vault
    ///         calls to wrap the underlying into PMCT (owner only).
    /// @dev    Owner-only configuration — NOT `paused`-gated, NO
    ///         `nonReentrant`. Mirrors `setExchange`'s allowance-reconfig
    ///         pattern: the OLD onramp's allowance on the underlying is
    ///         zeroed FIRST so no stale max allowance is left to a
    ///         decommissioned onramp, THEN the new onramp is max-approved.
    ///         Both `forceApprove` calls are guarded on `collateral` being
    ///         set — a `forceApprove` against `address(0)` underlying would
    ///         revert, so the grant is deferred until the underlying is
    ///         configured.
    /// @param  newOnramp The new onramp address. May be `address(0)`, which
    ///                    clears the integration (and zeroes the old onramp's
    ///                    underlying allowance).
    function setCollateralOnramp(address newOnramp) external onlyOwner {
        address oldOnramp = collateralOnramp;
        // Revoke OLD allowance FIRST — same revoke-then-grant precedent as
        // `setExchange`. Guarded on collateral being set: a forceApprove
        // against `address(0)` underlying would revert.
        if (oldOnramp != address(0) && address(collateral) != address(0)) {
            collateral.forceApprove(oldOnramp, 0);
        }
        collateralOnramp = newOnramp;
        if (newOnramp != address(0) && address(collateral) != address(0)) {
            collateral.forceApprove(newOnramp, type(uint256).max);
        }
        emit CollateralOnrampSet(oldOnramp, newOnramp);
    }

    /// @notice Sets or changes the V2 `CollateralOfframp` address the vault
    ///         calls to unwrap PMCT into the underlying (owner only).
    /// @dev    Owner-only configuration — symmetric to `setCollateralOnramp`,
    ///         but the allowance lives on PMCT (not the underlying). Both
    ///         `forceApprove` calls are guarded on `pmct` being set — a
    ///         `forceApprove` against `address(0)` PMCT would revert, so the
    ///         grant is deferred until PMCT is configured.
    /// @param  newOfframp The new offramp address. May be `address(0)`, which
    ///                     clears the integration (and zeroes the old offramp's
    ///                     PMCT allowance).
    function setCollateralOfframp(address newOfframp) external onlyOwner {
        address oldOfframp = collateralOfframp;
        if (oldOfframp != address(0) && pmct != address(0)) {
            IERC20(pmct).forceApprove(oldOfframp, 0);
        }
        collateralOfframp = newOfframp;
        if (newOfframp != address(0) && pmct != address(0)) {
            IERC20(pmct).forceApprove(newOfframp, type(uint256).max);
        }
        emit CollateralOfframpSet(oldOfframp, newOfframp);
    }

    /// @notice Sets or changes the V2 `CtfCollateralAdapter` address the
    ///         vault routes Phase 3 CTF actions (`splitPosition` /
    ///         `mergePositions` / `redeemPositions`) through under V2
    ///         (owner only).
    /// @dev    Owner-only configuration — NOT `paused`-gated, NO
    ///         `nonReentrant`. The trading key has NO callable path here
    ///         (threat T-03-T7 carried forward — the trading key cannot
    ///         redirect the CTF actions path to a malicious adapter).
    ///
    ///         Allowance management — TWO allowances are reconfigured:
    ///         (1) PMCT ERC-20 max-approval to the adapter (the adapter
    ///         pulls PMCT on `splitPosition` and `mergePositions`);
    ///         (2) CTF ERC-1155 `setApprovalForAll(adapter, true)` on the
    ///         legacy Gnosis CTF (the adapter pulls outcome tokens on
    ///         `mergePositions` and `redeemPositions`). Both follow the
    ///         revoke-then-grant precedent established by `setExchange`:
    ///         the OLD adapter's allowances are zeroed FIRST so no stale
    ///         approvals are left to a decommissioned adapter, THEN the new
    ///         adapter is granted.
    ///
    ///         PMCT must be configured first — granting an adapter allowance
    ///         over `address(0)` PMCT would revert in `forceApprove`. Mirrors
    ///         the `setExchange` PMCT gate so the missing-config root cause
    ///         is explicit. The `conditionalTokens` (legacy Gnosis CTF) side
    ///         is guarded but not required: the CTF approval is deferred when
    ///         `conditionalTokens` is unset, matching the existing
    ///         `setExchange` precedent.
    /// @param  newAdapter The new adapter address. May be `address(0)`,
    ///                     which clears the integration (and zeroes both old
    ///                     allowances).
    function setCtfAdapter(address newAdapter) external onlyOwner {
        if (newAdapter != address(0) && pmct == address(0)) revert PmctNotSet();

        address oldAdapter = ctfAdapter;
        // Revoke OLD allowances FIRST — revoke-then-grant precedent.
        if (oldAdapter != address(0)) {
            if (pmct != address(0)) {
                IERC20(pmct).forceApprove(oldAdapter, 0);
            }
            if (address(conditionalTokens) != address(0)) {
                IERC1155(address(conditionalTokens)).setApprovalForAll(oldAdapter, false);
            }
        }
        ctfAdapter = newAdapter;
        // Grant NEW allowances last — deferred when integrations are unset.
        if (newAdapter != address(0)) {
            // PMCT-must-be-set was enforced at function entry — safe to grant.
            IERC20(pmct).forceApprove(newAdapter, type(uint256).max);
            if (address(conditionalTokens) != address(0)) {
                IERC1155(address(conditionalTokens)).setApprovalForAll(newAdapter, true);
            }
        }
        emit CtfAdapterSet(oldAdapter, newAdapter);
    }

    /// @notice Wraps `amount` of the configured underlying (`collateral`)
    ///         into PMCT, depositing the PMCT back into the vault (owner only).
    /// @dev    Owner-only — wrapping decides how much of the vault's liquidity
    ///         is in trading form vs underlying form. This is a CUSTODY
    ///         decision, not a trading decision; the trading key has NO
    ///         callable path here. The structural withdrawal-key-only guarantee
    ///         is preserved: a successful `wrap` shifts the asset's form
    ///         (USDC.e -> PMCT) but the receiver is `address(this)`, so the
    ///         vault's economic value is unchanged and no value leaves.
    ///
    ///         `nonReentrant` is defence-in-depth — the V2 onramp's `wrap`
    ///         pulls `_amount` of `collateral` via `safeTransferFrom` and
    ///         then mints PMCT into the vault. A malicious onramp could
    ///         attempt a reentrant call back into the vault during the
    ///         transfer; the guard makes this structurally impossible.
    /// @param  amount The amount of underlying to wrap into PMCT. Reverts
    ///                `CollateralOnrampNotSet` / `CollateralNotSet` if the
    ///                respective integration address is zero.
    function wrapCollateral(uint256 amount) external onlyOwner nonReentrant {
        if (collateralOnramp == address(0)) revert CollateralOnrampNotSet();
        if (address(collateral) == address(0)) revert CollateralNotSet();
        ICollateralOnramp(collateralOnramp).wrap(address(collateral), address(this), amount);
        emit CollateralWrapped(amount);
    }

    /// @notice Unwraps `amount` of PMCT back into the configured underlying
    ///         (`collateral`), depositing the underlying back into the vault
    ///         (owner only).
    /// @dev    Symmetric to `wrapCollateral` — same owner-only custody-
    ///         decision rationale, same `nonReentrant` defence-in-depth. The
    ///         receiver is `address(this)`; no value leaves the vault.
    /// @param  amount The amount of PMCT to unwrap into the underlying.
    ///                Reverts `CollateralOfframpNotSet` / `CollateralNotSet` if
    ///                the respective integration address is zero.
    function unwrapCollateral(uint256 amount) external onlyOwner nonReentrant {
        if (collateralOfframp == address(0)) revert CollateralOfframpNotSet();
        if (address(collateral) == address(0)) revert CollateralNotSet();
        ICollateralOfframp(collateralOfframp).unwrap(address(collateral), address(this), amount);
        emit CollateralUnwrapped(amount);
    }

    // ============================================================
    // Phase 5.1 — owner-only setters (CLOB-03 / GRD-01..04)
    // ============================================================
    //
    // Discipline (matches `setTradingKey` / `pause` / `setExchange`
    // precedent): all `external onlyOwner`, no `nonReentrant` (none of
    // them make a non-view external call), every transition emits a
    // typed event, NatSpec on every function.

    /// @notice Sets the per-epoch PMCT deployment cap (owner only).
    /// @dev    Zero disables the cap check in `isValidSignature` step 8d.
    ///         The cap is enforced against the (possibly stale, lazy-
    ///         rolled in view) `_epochState.netDeployed`; see D-07.
    /// @param  newCap The new cap in PMCT base units.
    function setEpochCap(uint128 newCap) external onlyOwner {
        emit EpochCapSet(epochCap, newCap);
        epochCap = newCap;
    }

    /// @notice Sets the epoch length and resets the current epoch to a
    ///         clean state (owner only).
    /// @dev    Per D-03: changing epoch length is a clean-state operation
    ///         — the current epoch's accumulator is zeroed and `startTime`
    ///         resets to `block.timestamp`. Matches the `setExchange`
    ///         revoke-then-grant pattern of clean-state on config change.
    ///         A `newLength` of zero disables the epoch-cap gate (the
    ///         lazy-rollover branch in step 8d is skipped; the cap is
    ///         enforced against the lifetime accumulator until a non-zero
    ///         length is set again).
    /// @param  newLength The new epoch length in seconds (0 disables).
    function setEpochLength(uint64 newLength) external onlyOwner {
        emit EpochReset(_epochState.length, newLength, uint64(block.timestamp));
        _epochState.length = newLength;
        _epochState.startTime = uint64(block.timestamp);
        _epochState.netDeployed = 0;
    }

    /// @notice Sets the cumulative-loss circuit-breaker threshold (owner only).
    /// @dev    Per D-04: setting a new threshold does NOT auto-clear an
    ///         already-tripped breaker. The owner must explicitly call
    ///         `resetLossBreaker()` if they want both. This matches the
    ///         `pause()` / `unpause()` precedent — the toggle is
    ///         independent of the underlying config. A `newThreshold` of
    ///         zero disables the auto-trip (a tripped breaker stays tripped
    ///         until `resetLossBreaker()`).
    /// @param  newThreshold The new threshold in PMCT base units.
    function setLossThreshold(uint128 newThreshold) external onlyOwner {
        emit LossThresholdSet(_lossState.threshold, newThreshold);
        _lossState.threshold = newThreshold;
    }

    /// @notice Sets the implied-price band for a single tokenId (owner only).
    /// @dev    Validation order (cheapest first): tokenId != 0, then
    ///         `upperBp <= 10000`, then `lowerBp <= upperBp`. The contract
    ///         allows `lowerBp == upperBp` (locked-price band) and
    ///         `lowerBp == 0` (no floor). Step 8c reads the band per-order
    ///         and pass-through when `configured == false`.
    /// @param  tokenId The CTF outcome token id.
    /// @param  lowerBp The lower bound in basis points (0..upperBp).
    /// @param  upperBp The upper bound in basis points (lowerBp..10000).
    function setPriceBand(uint256 tokenId, uint64 lowerBp, uint64 upperBp) external onlyOwner {
        if (tokenId == 0) revert ZeroTokenId();
        if (upperBp > 10000) revert PriceBandInvalid(lowerBp, upperBp);
        if (lowerBp > upperBp) revert PriceBandInvalid(lowerBp, upperBp);
        _priceBands[tokenId] = PriceBand({ lowerBp: lowerBp, upperBp: upperBp, configured: true });
        emit PriceBandSet(tokenId, lowerBp, upperBp);
    }

    /// @notice Convenience wrapper that sets price bands for both the
    ///         YES and NO outcomes of a whitelisted market in one tx
    ///         (owner only).
    /// @dev    Per D-02 convenience wrapper. The market MUST be on the
    ///         whitelist — a market that disappears later via
    ///         `removeMarket` orphans its bands; harmless because step 6
    ///         (whitelist gate) rejects the order before step 8c reads the
    ///         band. Validation is inlined (rather than delegating to
    ///         `setPriceBand`) so the per-pair revert is raised before
    ///         either band is written — a half-applied write would leave
    ///         the YES band overwritten with the new value but the NO band
    ///         stale. Emits two `PriceBandSet` events in order (YES first,
    ///         NO second).
    /// @param  conditionId The CTF condition id of the whitelisted market.
    /// @param  yesLowerBp  Lower bound (bps) for the YES outcome.
    /// @param  yesUpperBp  Upper bound (bps) for the YES outcome.
    /// @param  noLowerBp   Lower bound (bps) for the NO outcome.
    /// @param  noUpperBp   Upper bound (bps) for the NO outcome.
    function setMarketBand(
        bytes32 conditionId,
        uint64 yesLowerBp,
        uint64 yesUpperBp,
        uint64 noLowerBp,
        uint64 noUpperBp
    ) external onlyOwner {
        Market memory m = markets[conditionId];
        if (m.yesTokenId == 0) revert MarketNotWhitelisted();
        // Validate BOTH pairs BEFORE writing EITHER — half-applied writes
        // would leave the YES band updated and the NO band stale.
        if (yesUpperBp > 10000 || yesLowerBp > yesUpperBp) revert PriceBandInvalid(yesLowerBp, yesUpperBp);
        if (noUpperBp > 10000 || noLowerBp > noUpperBp) revert PriceBandInvalid(noLowerBp, noUpperBp);
        _priceBands[m.yesTokenId] = PriceBand({ lowerBp: yesLowerBp, upperBp: yesUpperBp, configured: true });
        emit PriceBandSet(m.yesTokenId, yesLowerBp, yesUpperBp);
        _priceBands[m.noTokenId] = PriceBand({ lowerBp: noLowerBp, upperBp: noUpperBp, configured: true });
        emit PriceBandSet(m.noTokenId, noLowerBp, noUpperBp);
    }

    /// @notice Records a single observed fill — advances both the
    ///         per-epoch PMCT-deployed accumulator AND the cumulative
    ///         realized-loss counter atomically (owner only).
    /// @dev    Per D-01: the intended data source is an off-chain monitor
    ///         that subscribes to V2 `OrderFilled` events filtered by
    ///         `maker == address(this)`. The vault makes NO on-chain claim
    ///         about the accuracy of the supplied deltas — this is the
    ///         existing owner-integrity trust assumption (an owner lying
    ///         about realized loss to delay the breaker is strictly weaker
    ///         than direct theft via `withdrawERC20`).
    ///
    ///         Per-orderHash dedupe: the helper sets `recordedFills[h] = true`
    ///         atomically with the state advance, so any subsequent call
    ///         with the same `orderHash` reverts `FillAlreadyRecorded(h)`.
    ///
    ///         The `uint128` casts use the standard Solidity 0.8.24
    ///         checked-cast — values exceeding `type(uint128).max` revert
    ///         the entire transaction (the off-chain monitor must retry
    ///         with corrected widths; uint128 caps at ~3.4e38 PMCT base
    ///         units, ~3.4e32 PMCT — well beyond any realistic vault).
    /// @param  pmctDeployedDelta PMCT base-unit delta to add to the
    ///                            current epoch's `netDeployed` accumulator.
    /// @param  realizedLossDelta PMCT base-unit delta to add to the
    ///                            cumulative realized-loss counter.
    /// @param  orderHash         The EIP-712 hash of the filled order
    ///                            (replay-protection key).
    function recordFillSettlement(uint256 pmctDeployedDelta, uint256 realizedLossDelta, bytes32 orderHash)
        external
        onlyOwner
    {
        _applyFillSettlement(uint128(pmctDeployedDelta), uint128(realizedLossDelta), orderHash);
    }

    /// @notice Batched variant of `recordFillSettlement` — records a
    ///         sequence of observed fills in one tx (owner only).
    /// @dev    Per D-01 batched variant. Reverts `ArrayLengthMismatch` if
    ///         the three arrays differ in length. Replay protection is
    ///         per-orderHash, so a batch that repeats an `orderHash`
    ///         inside itself reverts on the second occurrence (the helper
    ///         sets `recordedFills[h] = true` before each iteration ends).
    ///         Trip detection runs after every element; `lossBreakerTripped`
    ///         persists once set within the batch.
    /// @param  pmctDeltas   Per-fill PMCT-deployed deltas.
    /// @param  lossDeltas   Per-fill realized-loss deltas.
    /// @param  orderHashes  Per-fill EIP-712 order hashes (dedupe keys).
    function recordFillSettlements(
        uint256[] calldata pmctDeltas,
        uint256[] calldata lossDeltas,
        bytes32[] calldata orderHashes
    ) external onlyOwner {
        uint256 n = pmctDeltas.length;
        if (lossDeltas.length != n || orderHashes.length != n) revert ArrayLengthMismatch();
        for (uint256 i = 0; i < n; ++i) {
            _applyFillSettlement(uint128(pmctDeltas[i]), uint128(lossDeltas[i]), orderHashes[i]);
        }
    }

    /// @notice Resets the loss-breaker — clears the realized-loss
    ///         accumulator and the tripped flag; threshold persists
    ///         (owner only).
    /// @dev    Per D-04: the owner-set threshold persists across resets.
    ///         To change the threshold the owner must additionally call
    ///         `setLossThreshold(...)`. Pattern matches `pause()` /
    ///         `unpause()` — the toggle is independent of the underlying
    ///         config. Emits `LossBreakerReset(timestamp, realizedLossBefore)`
    ///         so the off-chain monitor can replay the trip-cycle ledger.
    function resetLossBreaker() external onlyOwner {
        uint128 lossBefore = _lossState.realizedLoss;
        _lossState.realizedLoss = 0;
        lossBreakerTripped = false;
        emit LossBreakerReset(uint64(block.timestamp), lossBefore);
    }

    /// @notice Internal per-fill state advance shared by the single and
    ///         batched record entrypoints. Performs replay check → lazy
    ///         mutating epoch rollover → state advance → event emit →
    ///         trip detection (in this exact order).
    /// @dev    Lazy mutating rollover is the state-changing companion to
    ///         step 8d's view-only lazy rollover (D-07 resolution): when
    ///         the epoch boundary has passed, `startTime` resets to
    ///         `block.timestamp` and `netDeployed` resets to zero BEFORE
    ///         the new delta is added.
    ///
    ///         Solidity 0.8.x checked arithmetic: `+=` reverts on overflow,
    ///         which is the desired behavior per Pitfall 3 — uint128 caps
    ///         at ~3.4e38 (well beyond realistic vault lifetimes); an
    ///         overflow attempt reverts the call and the off-chain monitor
    ///         must retry (by which time the breaker has effectively
    ///         already crossed any reasonable threshold).
    /// @param  d Per-fill PMCT-deployed delta (already width-checked).
    /// @param  l Per-fill realized-loss delta (already width-checked).
    /// @param  h The order hash (dedupe key).
    function _applyFillSettlement(uint128 d, uint128 l, bytes32 h) internal {
        if (recordedFills[h]) revert FillAlreadyRecorded(h);
        recordedFills[h] = true;

        EpochState memory es = _epochState;
        // Lazy mutating rollover: if the epoch has expired, reset
        // `startTime` and zero the accumulator BEFORE adding the new
        // delta. The view-only counterpart of this branch lives in
        // step 8d of `isValidSignature` (D-07 — `isValidSignature`
        // cannot SSTORE).
        if (es.length != 0 && block.timestamp >= uint256(es.startTime) + uint256(es.length)) {
            es.startTime = uint64(block.timestamp);
            es.netDeployed = 0;
        }
        es.netDeployed += d; // checked; overflow reverts per Pitfall 3
        _epochState = es;

        LossState memory ls = _lossState;
        ls.realizedLoss += l; // checked; overflow reverts per Pitfall 3
        _lossState = ls;

        emit FillSettlementRecorded(h, uint256(d), uint256(l), es.netDeployed, ls.realizedLoss);

        // Trip detection: auto-flip ONCE per trip cycle. `threshold == 0`
        // disables auto-trip entirely; a subsequent `resetLossBreaker()`
        // begins a new trip cycle.
        if (ls.threshold != 0 && ls.realizedLoss >= ls.threshold && !lossBreakerTripped) {
            lossBreakerTripped = true;
            emit LossBreakerTripped(ls.realizedLoss, ls.threshold);
        }
    }

    // ============================================================
    // Phase 5.1 — external view accessors
    // ============================================================
    //
    // The packed-struct storage slots are declared `internal` because the
    // auto-generated public getters would expose them three fields at a
    // time and offer no NatSpec hook. These explicit accessors give
    // off-chain monitoring + tests a stable ABI.

    /// @notice Returns the packed epoch state.
    /// @return startTime   Unix-seconds timestamp of the current epoch start.
    /// @return length      Epoch length in seconds (0 disables the gate).
    /// @return netDeployed PMCT-denominated accumulator for the current epoch.
    function epochState() external view returns (uint64 startTime, uint64 length, uint128 netDeployed) {
        EpochState memory es = _epochState;
        return (es.startTime, es.length, es.netDeployed);
    }

    /// @notice Returns the packed loss state.
    /// @return realizedLoss Cumulative realized PMCT loss since the last reset.
    /// @return threshold    Owner-configured breaker threshold (0 disables auto-trip).
    function lossState() external view returns (uint128 realizedLoss, uint128 threshold) {
        LossState memory ls = _lossState;
        return (ls.realizedLoss, ls.threshold);
    }

    /// @notice Returns the price band for a tokenId.
    /// @return lowerBp    Lower bound in basis points (0..upperBp).
    /// @return upperBp    Upper bound in basis points (lowerBp..10000).
    /// @return configured False if no band was ever set for the tokenId
    ///                    (step 8c treats unconfigured as pass-through).
    function priceBand(uint256 tokenId) external view returns (uint64 lowerBp, uint64 upperBp, bool configured) {
        PriceBand memory band = _priceBands[tokenId];
        return (band.lowerBp, band.upperBp, band.configured);
    }

    /// @notice Splits `amount` of collateral into a complete set of binary
    ///         outcome tokens (YES + NO) for the whitelisted market
    ///         `conditionId` (trading key only).
    /// @dev    `onlyTradingKey` enforces `tradingKey != address(0)`,
    ///         `msg.sender == tradingKey`, and `!paused`; `nonReentrant` guards
    ///         the ERC-1155 mint hook the CTF fires back into this vault.
    ///         Checks-then-interactions: the whitelist read precedes the
    ///         external CTF call. Value-preservation is structural — there is no
    ///         recipient parameter; the CTF mints both outcome tokens to
    ///         `msg.sender` (this vault). The CTF pulls `amount` collateral via
    ///         the scoped allowance granted by `setConditionalTokens` /
    ///         `setCollateral`. `parentCollectionId` is `bytes32(0)` — a
    ///         top-level binary market.
    ///
    ///         A balance pre-check reverts the dedicated `InsufficientCollateral`
    ///         error when `amount` exceeds the vault's USDC balance, instead of
    ///         surfacing an opaque inner CTF `transferFrom` revert — consistent
    ///         with the contract's typed-error precedent so off-chain monitoring
    ///         can cleanly classify the failure mode.
    /// @param  conditionId The CTF condition id of the whitelisted market.
    /// @param  amount      The amount of collateral to split; reverts `ZeroAmount`
    ///                     on zero and `InsufficientCollateral` when it exceeds
    ///                     the vault's USDC balance.
    function splitPosition(bytes32 conditionId, uint256 amount) external onlyTradingKey nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (!isConditionWhitelisted(conditionId)) revert MarketNotWhitelisted();
        if (ctfAdapter == address(0)) revert AdapterNotSet();
        // V2 retrofit (Wave B): the vault holds PMCT (not raw USDC.e), and the
        // adapter pulls PMCT to perform the split. The InsufficientCollateral
        // pre-check stays — it now reads PMCT balance — so the failure mode
        // is still typed rather than an opaque inner SafeTransferLib revert.
        if (amount > IERC20(pmct).balanceOf(address(this))) revert InsufficientCollateral();
        // V2 retrofit (Wave B): route through the adapter instead of calling
        // the Gnosis CTF directly. The first two args + the partition array
        // are interface-compatibility shims (adapter uses USDCE / bytes32(0)
        // / [1,2] internally — verified at CtfCollateralAdapter.sol:61-83).
        ICtfCollateralAdapter(ctfAdapter).splitPosition(address(0), bytes32(0), conditionId, new uint256[](0), amount);
        emit PositionsSplit(conditionId, amount);
    }

    /// @notice Merges `amount` of a complete binary outcome-token set (YES + NO)
    ///         back into collateral for the whitelisted market `conditionId` —
    ///         the exact inverse of `splitPosition` (trading key only).
    /// @dev    Same gating as `splitPosition`. No allowance is consumed: the CTF
    ///         burns the vault's own ERC-1155 balances and `transfer`s
    ///         collateral back. Value-preservation is structural — no recipient
    ///         parameter; the CTF returns collateral to `msg.sender` (this
    ///         vault).
    /// @param  conditionId The CTF condition id of the whitelisted market.
    /// @param  amount      The amount of each outcome token to merge; reverts
    ///                     `ZeroAmount` on zero.
    function mergePositions(bytes32 conditionId, uint256 amount) external onlyTradingKey nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (!isConditionWhitelisted(conditionId)) revert MarketNotWhitelisted();
        if (ctfAdapter == address(0)) revert AdapterNotSet();
        // V2 retrofit (Wave B): route through the adapter. The adapter pulls
        // both outcome tokens (vault granted CTF setApprovalForAll(true) via
        // setCtfAdapter), merges on the legacy Gnosis CTF, re-wraps the
        // USDC.e proceeds into PMCT, and ships PMCT back to the vault.
        ICtfCollateralAdapter(ctfAdapter).mergePositions(address(0), bytes32(0), conditionId, new uint256[](0), amount);
        emit PositionsMerged(conditionId, amount);
    }

    /// @notice Redeems the vault's resolved outcome-token positions for the
    ///         whitelisted market `conditionId` back into collateral. Callable
    ///         by the trading key OR the owner.
    /// @dev    NOT `onlyTradingKey` — that modifier hard-rejects the owner, and
    ///         redemption must also be an owner fund-recovery action (CTFA-03).
    ///         The dual-caller gate is inline. Both the `paused` gate and the
    ///         whitelist gate constrain the TRADING-KEY path ONLY; an
    ///         owner-initiated redeem is unconstrained by either, consistent
    ///         with the Phase 1 decision that pause never locks the owner out of
    ///         fund recovery — redeem IS a recovery action. The whitelist
    ///         constrains the trading key, not the owner: if the owner
    ///         `removeMarket`s a market the vault still holds resolved positions
    ///         in, the owner must still be able to redeem them for collateral
    ///         without first re-whitelisting (IN-01).
    ///         `nonReentrant` guards the CTF's collateral transfer back into the
    ///         vault. Redeem takes no `amount`: the CTF burns the vault's ENTIRE
    ///         balance of each index set and credits the resolved payout.
    ///         Value-preservation is structural — no recipient parameter; the
    ///         CTF credits collateral to `msg.sender` (this vault). The CTF
    ///         itself reverts on an unresolved condition.
    /// @param  conditionId The CTF condition id of the whitelisted market.
    function redeemPositions(bytes32 conditionId) external nonReentrant {
        if (msg.sender != tradingKey && msg.sender != owner()) revert NotTradingKeyOrOwner();
        // The pause and whitelist gates bind the trading-key path only — owner
        // fund recovery must always succeed regardless of pause or whitelist.
        if (msg.sender == tradingKey) {
            if (paused) revert TradingPaused();
            if (!isConditionWhitelisted(conditionId)) revert MarketNotWhitelisted();
        }
        if (ctfAdapter == address(0)) revert AdapterNotSet();
        // V2 retrofit (Wave B): route through the adapter. The adapter reads
        // the vault's outcome-token balances at call time (no amount
        // argument upstream — verified at CtfCollateralAdapter.sol:117-138),
        // pulls those tokens via the CTF setApprovalForAll, redeems on the
        // legacy Gnosis CTF, re-wraps the USDC.e payout into PMCT, and ships
        // the PMCT back to the vault. Whether the vault redeems for the
        // owner or the trading key, the receiver is `address(this)` —
        // structural value-preservation is unchanged.
        ICtfCollateralAdapter(ctfAdapter).redeemPositions(address(0), bytes32(0), conditionId, new uint256[](0));
        emit PositionsRedeemed(conditionId);
    }

    /// @notice Bulk-invalidates every open Polymarket CLOB order the vault
    ///         has on the Exchange by self-pausing at V2's per-user pause
    ///         mixin (CLOB-06, V2 retarget). Callable by the TRADING KEY or
    ///         the OWNER — asymmetric with `unpauseUserOnExchange`, which
    ///         is owner-only.
    /// @dev    V2 replaced V1's `cancelOrder` / `cancelOrders` /
    ///         `incrementNonce` surface with a single per-user pause
    ///         primitive (`UserPausable.sol:27-32` in V2 source) — there is
    ///         no per-order revocation in V2. After this call the vault
    ///         enters a pending-pause state for `userPauseBlockInterval`
    ///         blocks (default 100, ~3 min on Polygon); from then on the
    ///         Exchange's `_validateOrder` (`Trading.sol:62`) rejects every
    ///         order with `UserIsPaused()`. All the vault's open orders
    ///         stop validating at once.
    ///
    ///         Asymmetric gating — INTENTIONAL. Pause is the
    ///         damage-stopping primitive: a compromised trading key can
    ///         self-pause to halt further losses. Unpause is the
    ///         damage-resuming primitive: only the withdrawal key (owner)
    ///         may bring trading back online, so a compromised trading key
    ///         that paused cannot silently undo its own pause. This is
    ///         strictly STRONGER than V1's `incrementNonce`, which let the
    ///         trading key both bulk-cancel AND silently undo the
    ///         bulk-cancel by signing a new nonce.
    ///
    ///         NOT `paused`-gated — pause-on-exchange is the load-bearing
    ///         defensive primitive during an incident; the vault's own
    ///         emergency-pause flag must not lock callers out of it.
    ///         Leaving it open while `paused` is safe because pauseUser is
    ///         metadata-only on the V2 Exchange (no token transfers, no
    ///         recipient parameter).
    ///
    ///         The Exchange enforces `msg.sender == user` (it pauses
    ///         `msg.sender`'s open orders); the vault IS the maker on every
    ///         order it produces, so the vault MUST be the caller. Routing
    ///         through this function (not the trading-key EOA calling the
    ///         Exchange directly) makes the vault the caller — Pitfall 8 /
    ///         T-04-16 guard preserved across V1→V2.
    ///
    ///         `nonReentrant` is defence-in-depth: pauseUser is a pure
    ///         storage write with no callback surface, but the guard
    ///         mirrors the Phase 3 precedent on `redeemPositions` for
    ///         consistency.
    function pauseUserOnExchange() external nonReentrant {
        if (msg.sender != tradingKey && msg.sender != owner()) revert NotTradingKeyOrOwner();
        if (exchange == address(0)) revert ExchangeNotSet();
        IExchange(exchange).pauseUser();
    }

    /// @notice Resumes the vault's ability to have orders validated at the
    ///         V2 Exchange after a prior `pauseUserOnExchange`. OWNER-ONLY.
    /// @dev    Asymmetric with `pauseUserOnExchange` (which is
    ///         trading-key-or-owner). The asymmetry is the V2 retrofit's
    ///         hardening over V1's symmetric cancel-and-uncancel pattern:
    ///         only the withdrawal key may resume trading. Source for the
    ///         upstream primitive: `UserPausable.sol:35-38`.
    ///
    ///         NOT `paused`-gated for the same reason as
    ///         `pauseUserOnExchange` — owner control over the Exchange-side
    ///         pause state must always be reachable.
    ///
    ///         `nonReentrant` is defence-in-depth (pure storage write on
    ///         the Exchange side).
    function unpauseUserOnExchange() external onlyOwner nonReentrant {
        if (exchange == address(0)) revert ExchangeNotSet();
        IExchange(exchange).unpauseUser();
    }

    /// @notice Returns whether a CTF `conditionId` is on the tradeable whitelist.
    /// @dev    Safe default: returns `false` for any `conditionId` the owner
    ///         never added — `addMarket` rejects a zero `conditionId`, so the
    ///         zero key can never be populated.
    /// @param  conditionId The CTF condition id to query.
    /// @return True if the market is whitelisted.
    function isConditionWhitelisted(bytes32 conditionId) public view returns (bool) {
        return markets[conditionId].yesTokenId != 0;
    }

    /// @notice Returns whether an outcome `tokenId` belongs to a whitelisted market.
    /// @dev    Safe default: returns `false` for any `tokenId` not on a
    ///         whitelisted market. Resolves the reverse index a CLOB trading
    ///         path uses when it holds only a `tokenId`.
    /// @param  tokenId The ERC-1155 outcome token id to query.
    /// @return True if the token id belongs to a whitelisted market.
    function isTokenWhitelisted(uint256 tokenId) public view returns (bool) {
        return tokenToCondition[tokenId] != bytes32(0);
    }

    /// @notice Resolves an outcome `tokenId` to its market's `conditionId`.
    /// @dev    Returns `bytes32(0)` for any `tokenId` not on a whitelisted
    ///         market — the reverse-index lookup later trading phases call.
    /// @param  tokenId The ERC-1155 outcome token id to resolve.
    /// @return The `conditionId` of the token's market, or zero if not whitelisted.
    function marketOf(uint256 tokenId) public view returns (bytes32) {
        return tokenToCondition[tokenId];
    }

    /// @notice EIP-1271 entrypoint. The Polymarket CTF Exchange `staticcall`s
    ///         this during `matchOrders` to verify the vault authorises a
    ///         POLY_1271 order. Returns `EIP1271_MAGIC_VALUE` (`0x1626ba7e`)
    ///         on success; returns `bytes4(0)` on every rejection path.
    ///         NEVER reverts on a structured rejection (a revert would be
    ///         caught by the Exchange's outer `SignatureCheckerLib` and
    ///         produce the same logical "invalid" result, but returning a
    ///         non-magic value is the canonical EIP-1271 contract and lets
    ///         unit tests assert which gate fired).
    /// @dev    MUST remain `external view` forever. Any SSTORE / non-view
    ///         external call inside this function reverts under staticcall
    ///         and silently rejects every order at the Exchange (Pitfall 3
    ///         of 04-RESEARCH — the compiler enforces the `view` discipline).
    ///
    ///         Nine-step flow — cheapest checks first, storage reads later:
    ///           1. decode signature blob into (Order, tradingKeySig)
    ///           2. recompute EIP-712 hash via OrderHashLib against the
    ///              configured Exchange + chainId; reject on mismatch (T-04-03)
    ///           3. maker/signer/signatureType discipline (must be vault-as-self,
    ///              POLY_1271)
    ///           4. emergency pause stops new settlements
    ///           5. trading-key authorisation — zero-check BEFORE recover
    ///              (T-04-05 / Pitfall 5: a revoked trading key (== address(0))
    ///              must reject regardless of how ECDSA.recover behaves on the
    ///              supplied sig — without the explicit `tk == address(0)`
    ///              guard a malformed sig that recovers to address(0) would
    ///              equal the revoked `tradingKey`, validating arbitrary orders)
    ///           6. market-whitelist gate on `order.tokenId` (CLOB-02)
    ///           7. (fee-rate cap) DELETED in V2 retarget — V2 Order has no
    ///              `feeRateBps` field; defence shifts to off-chain
    ///              monitoring (see 04-V2-DELTA.md §9.4). Step number
    ///              retained so steps 8 and 9 keep their positions.
    ///           8. Phase 5.1 loss guardrails (sub-steps in cheapest-first order):
    ///              8a. loss-breaker gate (CLOB-03/GRD-02 — trip set by recordFillSettlement)
    ///              8b. zero-amount guard (Pitfall 2 — prevents division-by-zero in 8c)
    ///              8c. per-tokenId price band (CLOB-03 — Side-branched per Pitfall 4)
    ///              8d. per-epoch PMCT cap (GRD-01 — lazy view-only rollover per D-07)
    ///           9. return the EIP-1271 magic value
    ///
    ///         The 9-step shape is APPEND-ONLY at step 8 — Phase 5 must not
    ///         reshape steps 1-7 or step 9 when it inserts price-band +
    ///         guardrail checks. Step 7 is intentionally a documented gap;
    ///         do NOT recycle the number for a new check.
    /// @param  hash      the 32-byte order hash the Exchange computed
    /// @param  signature the vault's blob format `abi.encode(Order, tradingKeySig)`
    /// @return `EIP1271_MAGIC_VALUE` if every gate passes; `bytes4(0)` otherwise
    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        // Step 1: decode the vault's blob format. `bytes calldata` -> memory
        // decode is lossless (Pitfall A5 / round-trip safe).
        (Order memory order, bytes memory tradingKeySig) = abi.decode(signature, (Order, bytes));

        // Step 2: recompute the EIP-712 order hash against the configured
        // Exchange (T-04-03 / Pitfall 2: NEVER pass address(this) here).
        if (OrderHashLib.hashOrder(order, exchange, block.chainid) != hash) return bytes4(0);

        // Step 3: maker / signer / signatureType discipline.
        if (order.maker != address(this)) return bytes4(0);
        if (order.signer != address(this)) return bytes4(0);
        if (order.signatureType != SignatureType.POLY_1271) return bytes4(0);

        // Step 4: emergency pause.
        if (paused) return bytes4(0);

        // Step 5: trading-key authorisation (CLOB-05). Zero-check FIRST
        // (T-04-05 / Pitfall 5) so a revoked role cannot validate via
        // malformed sigs that recover to address(0). `ECDSA.tryRecover`
        // (NOT `recover`) is used so a malformed signature returns a
        // typed `RecoverError` instead of reverting — preserves the
        // NatSpec contract that every rejection path returns `bytes4(0)`
        // (a `recover` revert would propagate out of this `view` call,
        // and although the Exchange's outer `SignatureCheckerLib`
        // catches it, the canonical EIP-1271 contract is to RETURN
        // non-magic, not to revert).
        address tk = tradingKey;
        if (tk == address(0)) return bytes4(0);
        (address recovered, ECDSA.RecoverError err,) = ECDSA.tryRecover(hash, tradingKeySig);
        if (err != ECDSA.RecoverError.NoError || recovered != tk) return bytes4(0);

        // Step 6: market whitelist (CLOB-02). Re-uses the Phase 2 reverse index.
        if (!isTokenWhitelisted(order.tokenId)) return bytes4(0);

        // Step 7: (fee cap) DELETED in V2 retarget. The V2 Order struct has
        // no `feeRateBps` field — the fee is supplied by the operator at
        // `matchOrders` time (`takerFeeAmount` / `makerFeeAmounts`) and
        // capped Exchange-globally via the admin-set `maxFeeRateBps`. The
        // on-order check the vault could perform in V1 has no V2 analogue;
        // the fee-cap defence shifts to off-chain monitoring of
        // OrderFilled events. See 04-V2-DELTA.md §9.4. Step number
        // retained so the 9-step scaffolding is visibly append-only at
        // step 8 for Phase 5.

        // === Step 8: Phase 5.1 loss guardrails (CLOB-03 / GRD-01 / GRD-02) ===

        // 8a: Circuit breaker (one SLOAD; fail fast).
        if (lossBreakerTripped) return bytes4(0);

        // 8b: Zero-amount guard. Required BEFORE 8c so the division in 8c
        //     cannot panic on a zero denominator (Pitfall 2).
        if (order.makerAmount == 0 || order.takerAmount == 0) return bytes4(0);

        // 8c: Per-tokenId price band (CLOB-03). One SLOAD per order.
        //     Opt-in: an unconfigured band is a pass-through (D-02 specifics).
        //     Side-branched per Pitfall 4 — BUY: impliedBps = maker*10000/taker;
        //     SELL: impliedBps = taker*10000/maker (the PMCT leg is the
        //     numerator in either case, so a single formula direction would
        //     silently mis-validate one side).
        PriceBand memory band = _priceBands[order.tokenId];
        if (band.configured) {
            uint256 impliedBps = order.side == Side.BUY
                ? (order.makerAmount * 10000) / order.takerAmount
                : (order.takerAmount * 10000) / order.makerAmount;
            if (impliedBps < band.lowerBp || impliedBps > band.upperBp) {
                return bytes4(0);
            }
        }

        // 8d: Per-epoch PMCT deployment cap (GRD-01). View-only enforcement
        //     against the (possibly stale) accumulator with lazy view-mode
        //     rollover per D-07 — the SSTORE happens in the next
        //     recordFillSettlement, not here (isValidSignature is view).
        //
        //     If epochCap == 0 the gate is disabled (no cap configured).
        //     If _epochState.length == 0 the lazy-rollover branch is skipped
        //     and the accumulator is treated as-is (epochs disabled but cap
        //     still enforced against the lifetime accumulator).
        if (epochCap != 0) {
            EpochState memory es = _epochState;
            uint128 effectiveNetDeployed = es.netDeployed;
            if (es.length != 0 && block.timestamp >= uint256(es.startTime) + uint256(es.length)) {
                effectiveNetDeployed = 0; // D-07: view-only rollover; no SSTORE
            }
            uint256 proposed;
            if (order.side == Side.BUY) {
                proposed = uint256(effectiveNetDeployed) + order.makerAmount;
            } else {
                // SELL nets the accumulator down. Clamp at zero.
                proposed = order.takerAmount >= effectiveNetDeployed
                    ? 0
                    : uint256(effectiveNetDeployed) - order.takerAmount;
            }
            if (proposed > epochCap) return bytes4(0);
        }

        // Step 9: every gate green.
        return EIP1271_MAGIC_VALUE;
    }
}
