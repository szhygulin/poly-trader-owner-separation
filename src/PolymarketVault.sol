// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { ERC1155Holder } from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC1155 } from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";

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
}
