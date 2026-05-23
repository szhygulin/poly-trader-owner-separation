// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { ERC1155 } from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import { ERC1155Holder } from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { ICtfCollateralAdapter } from "../../../src/interfaces/ICtfCollateralAdapter.sol";

/// @title MockCtfCollateralAdapter
/// @notice Offline stand-in for the Polymarket V2 `CtfCollateralAdapter` used
///         in vault unit + invariant tests. Records every split / merge /
///         redeem call (sender, conditionId, amount) AND performs the minimal
///         token movements the vault's balance assertions rely on.
///
///         Concretely the mock plays both the adapter and the legacy Gnosis
///         CTF role at once — on `splitPosition` it pulls PMCT from the
///         caller and mints both outcome tokens to the caller via its own
///         ERC-1155 surface (using position ids derived the same way
///         `MockConditionalTokens` derives them, so test fixtures that
///         compute position ids inline keep working). On `mergePositions` it
///         burns the caller's outcome tokens and transfers PMCT back. On
///         `redeemPositions` it burns the caller's full balance for the
///         condition and transfers the resolved PMCT payout. No actual
///         USDC.e unwrap/wrap arithmetic is modelled — the V2 wrap-unwrap
///         path is exercised by the orchestrator's Polygon-fork integration
///         suite.
///
/// @dev    Test fixture only — no access control, no pause flag. The mock IS
///         an ERC-1155 (via `ERC1155`) AND an ERC-1155 receiver (via
///         `ERC1155Holder`) so the merge path can accept incoming outcome
///         tokens from the vault via `safeBatchTransferFrom`. The vault's
///         inherited `ERC1155Holder` receiver hooks fire when the mock
///         mints outcome tokens during `splitPosition`, exercising the
///         receiver path offline.
contract MockCtfCollateralAdapter is ERC1155, ERC1155Holder, ICtfCollateralAdapter {
    /// @notice The PMCT (V2 trading collateral) token the adapter pulls from
    ///         the caller on split / merge / redeem.
    IERC20 public immutable pmct;

    /// @notice `msg.sender` of each `splitPosition` call, in arrival order.
    address[] public splitSenders;
    /// @notice The `_conditionId` passed to each `splitPosition` call.
    bytes32[] public splitConditionIds;
    /// @notice The `_amount` passed to each `splitPosition` call.
    uint256[] public splitAmounts;
    /// @notice Total number of `splitPosition` calls received.
    uint256 public splitCount;

    /// @notice `msg.sender` of each `mergePositions` call, in arrival order.
    address[] public mergeSenders;
    /// @notice The `_conditionId` passed to each `mergePositions` call.
    bytes32[] public mergeConditionIds;
    /// @notice The `_amount` passed to each `mergePositions` call.
    uint256[] public mergeAmounts;
    /// @notice Total number of `mergePositions` calls received.
    uint256 public mergeCount;

    /// @notice `msg.sender` of each `redeemPositions` call, in arrival order.
    address[] public redeemSenders;
    /// @notice The `_conditionId` passed to each `redeemPositions` call.
    bytes32[] public redeemConditionIds;
    /// @notice Total number of `redeemPositions` calls received.
    uint256 public redeemCount;

    /// @notice Per-condition payout denominator; zero means unresolved.
    mapping(bytes32 => uint256) public payoutDenominator;

    /// @dev Per-condition payout numerators, indexed by outcome slot
    ///      (0 = YES, 1 = NO for the binary partition this fixture supports).
    mapping(bytes32 => uint256[]) internal _payoutNumerators;

    constructor(IERC20 pmct_) ERC1155("") {
        pmct = pmct_;
    }

    /// @dev Deterministic position id for an (conditionId, index set) pair —
    ///      MATCHES `MockConditionalTokens._positionId` byte-for-byte so test
    ///      fixtures that derive position ids inline keep working unchanged.
    function _positionId(bytes32 conditionId, uint256 indexSet) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(conditionId, indexSet)));
    }

    /// @dev Outcome slot index of a singleton index set `1 << slot`.
    function _slotOf(uint256 indexSet) internal pure returns (uint256 slot) {
        require(indexSet != 0 && (indexSet & (indexSet - 1)) == 0, "index set not a singleton");
        while (indexSet > 1) {
            indexSet >>= 1;
            ++slot;
        }
    }

    /// @inheritdoc ICtfCollateralAdapter
    function splitPosition(
        address, /* unused — interface-compat shim */
        bytes32, /* unused */
        bytes32 _conditionId,
        uint256[] calldata, /* unused */
        uint256 _amount
    ) external {
        splitSenders.push(msg.sender);
        splitConditionIds.push(_conditionId);
        splitAmounts.push(_amount);
        splitCount += 1;

        // Pull PMCT from the caller — exercises the vault's adapter
        // allowance. Revert on a `false` return so the mock models a real
        // (revert-on-failure) token.
        require(pmct.transferFrom(msg.sender, address(this), _amount), "transferFrom failed");
        // Mint both outcome tokens to the caller (the vault). The real V2
        // adapter does this via the legacy CTF's safeBatchTransferFrom; the
        // mock collapses the indirection because the vault doesn't observe
        // the adapter vs. CTF boundary on the receiver path.
        _mint(msg.sender, _positionId(_conditionId, 1), _amount, "");
        _mint(msg.sender, _positionId(_conditionId, 2), _amount, "");
    }

    /// @inheritdoc ICtfCollateralAdapter
    function mergePositions(
        address, /* unused */
        bytes32, /* unused */
        bytes32 _conditionId,
        uint256[] calldata, /* unused */
        uint256 _amount
    ) external {
        mergeSenders.push(msg.sender);
        mergeConditionIds.push(_conditionId);
        mergeAmounts.push(_amount);
        mergeCount += 1;

        // Burn the complete set from the caller (the vault). The real
        // adapter would pull the outcome tokens via the CTF's
        // safeBatchTransferFrom; here the mock IS the CTF token's issuer so
        // it can burn directly. The vault's CTF approval to the adapter is
        // therefore not exercised by this offline mock — that wire is
        // exercised by the orchestrator's Polygon-fork integration suite.
        _burn(msg.sender, _positionId(_conditionId, 1), _amount);
        _burn(msg.sender, _positionId(_conditionId, 2), _amount);
        // Return PMCT to the caller. Revert on a `false` return.
        require(pmct.transfer(msg.sender, _amount), "transfer failed");
    }

    /// @inheritdoc ICtfCollateralAdapter
    function redeemPositions(
        address, /* unused */
        bytes32, /* unused */
        bytes32 _conditionId,
        uint256[] calldata /* unused */
    ) external {
        redeemSenders.push(msg.sender);
        redeemConditionIds.push(_conditionId);
        redeemCount += 1;

        uint256 den = payoutDenominator[_conditionId];
        require(den > 0, "result for condition not received yet"); // mirrors canonical Gnosis
        uint256 payout;
        // Binary partition only — index sets 1 (YES) and 2 (NO).
        uint256[2] memory indexSets = [uint256(1), uint256(2)];
        for (uint256 i; i < 2; ++i) {
            uint256 pid = _positionId(_conditionId, indexSets[i]);
            uint256 bal = balanceOf(msg.sender, pid);
            if (bal == 0) continue;
            uint256 slot = _slotOf(indexSets[i]);
            payout += bal * _payoutNumerators[_conditionId][slot] / den;
            _burn(msg.sender, pid, bal);
        }
        if (payout > 0) require(pmct.transfer(msg.sender, payout), "transfer failed");
    }

    /// @notice Test-only helper — puts `conditionId` into a resolved state.
    /// @dev    NOT part of `ICtfCollateralAdapter`. `den == 0` leaves the
    ///         condition unresolved so the unresolved-redeem path stays
    ///         testable. Mirrors `MockConditionalTokens.resolve` byte-for-byte.
    function resolve(bytes32 conditionId, uint256[] calldata numerators, uint256 den) external {
        _payoutNumerators[conditionId] = numerators;
        payoutDenominator[conditionId] = den;
    }

    /// @notice Read helper — number of recorded split calls.
    function splitSendersLength() external view returns (uint256) {
        return splitSenders.length;
    }

    /// @notice Read helper — number of recorded merge calls.
    function mergeSendersLength() external view returns (uint256) {
        return mergeSenders.length;
    }

    /// @notice Read helper — number of recorded redeem calls.
    function redeemSendersLength() external view returns (uint256) {
        return redeemSenders.length;
    }

    /// @dev Disambiguate ERC1155 vs ERC1155Holder.
    function supportsInterface(bytes4 interfaceId) public view override(ERC1155, ERC1155Holder) returns (bool) {
        return super.supportsInterface(interfaceId);
    }
}
