// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { ERC1155 } from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IConditionalTokens } from "../../../src/interfaces/IConditionalTokens.sol";

/// @title MockConditionalTokens
/// @notice Offline stand-in for the Gnosis Conditional Tokens Framework used in
///         vault unit tests. Implements split / merge / redeem as ERC-1155
///         mint/burn paired with ERC-20 collateral transfers — no Polygon fork
///         required. Real-CTF behavior is exercised in Phase 7 fork tests.
/// @dev    Test fixture only — no access control. The mock IS an ERC-1155 so the
///         vault's inherited `ERC1155Holder` receiver hooks fire when the mock
///         mints during `splitPosition`, exercising the receiver path offline.
contract MockConditionalTokens is ERC1155, IConditionalTokens {
    /// @notice Per-condition payout denominator; zero means unresolved.
    mapping(bytes32 => uint256) public payoutDenominator;

    /// @dev Per-condition payout numerators, indexed by outcome slot.
    mapping(bytes32 => uint256[]) internal _payoutNumerators;

    constructor() ERC1155("") { }

    /// @dev Deterministic ERC-1155 position id for an (condition, index set) pair.
    function _positionId(bytes32 conditionId, uint256 indexSet) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(conditionId, indexSet)));
    }

    /// @dev Outcome slot index of a singleton index set `1 << slot`. The real
    ///      Gnosis CTF keys `payoutNumerators` by outcome slot, not by the
    ///      caller's array position, so the mock must derive the slot from the
    ///      index set bit to match real redemption math for any partition.
    ///      Reverts if the index set is not a power of two — a non-singleton
    ///      index set is unsupported by this binary-market mock.
    function _slotOf(uint256 indexSet) internal pure returns (uint256 slot) {
        require(indexSet != 0 && (indexSet & (indexSet - 1)) == 0, "index set not a singleton");
        while (indexSet > 1) {
            indexSet >>= 1;
            ++slot;
        }
    }

    /// @inheritdoc IConditionalTokens
    function splitPosition(
        IERC20 collateralToken,
        bytes32, /* parentCollectionId */
        bytes32 conditionId,
        uint256[] calldata partition,
        uint256 amount
    ) external {
        // Pull collateral from the caller — exercises the vault's scoped
        // allowance. Revert on a `false` return so the mock models a real
        // (revert-on-failure) token, not one weaker than the Gnosis CTF, which
        // uses `SafeERC20` internally. A non-reverting-on-failure regression
        // (e.g. minting outcome tokens with no collateral pulled) cannot slip
        // past this check.
        require(collateralToken.transferFrom(msg.sender, address(this), amount), "transferFrom failed");
        // Mint `amount` of each outcome position to the caller (the vault).
        for (uint256 i; i < partition.length; ++i) {
            _mint(msg.sender, _positionId(conditionId, partition[i]), amount, "");
        }
    }

    /// @inheritdoc IConditionalTokens
    function mergePositions(
        IERC20 collateralToken,
        bytes32, /* parentCollectionId */
        bytes32 conditionId,
        uint256[] calldata partition,
        uint256 amount
    ) external {
        // Burn `amount` of each outcome position from the caller.
        for (uint256 i; i < partition.length; ++i) {
            _burn(msg.sender, _positionId(conditionId, partition[i]), amount);
        }
        // Return collateral to the caller. Revert on a `false` return — see the
        // `splitPosition` rationale above.
        require(collateralToken.transfer(msg.sender, amount), "transfer failed");
    }

    /// @inheritdoc IConditionalTokens
    function redeemPositions(
        IERC20 collateralToken,
        bytes32, /* parentCollectionId */
        bytes32 conditionId,
        uint256[] calldata indexSets
    ) external {
        uint256 den = payoutDenominator[conditionId];
        require(den > 0, "result for condition not received yet"); // mirrors canonical Gnosis
        uint256 payout;
        for (uint256 i; i < indexSets.length; ++i) {
            uint256 pid = _positionId(conditionId, indexSets[i]);
            uint256 bal = balanceOf(msg.sender, pid);
            if (bal == 0) continue;
            // Key the payout numerator by the outcome slot derived from the
            // index set bit (`indexSets[i]` is `1 << slot`) — matching the real
            // Gnosis CTF for any partition, not just an array-ordered `[1,2]`.
            uint256 slot = _slotOf(indexSets[i]);
            payout += bal * _payoutNumerators[conditionId][slot] / den;
            _burn(msg.sender, pid, bal);
        }
        // Revert on a `false` return — see the `splitPosition` rationale above.
        if (payout > 0) require(collateralToken.transfer(msg.sender, payout), "transfer failed");
    }

    /// @inheritdoc IConditionalTokens
    function payoutNumerators(bytes32 conditionId, uint256 index) external view returns (uint256) {
        return _payoutNumerators[conditionId][index];
    }

    /// @notice Test-only helper — puts `conditionId` into a resolved state.
    /// @dev    NOT part of `IConditionalTokens`. `den == 0` leaves the condition
    ///         unresolved so the unresolved-redeem path stays testable.
    function resolve(bytes32 conditionId, uint256[] calldata numerators, uint256 den) external {
        _payoutNumerators[conditionId] = numerators;
        payoutDenominator[conditionId] = den;
    }
}
