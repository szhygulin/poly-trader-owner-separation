// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Order } from "../libraries/OrderStructs.sol";

/// @title IExchange
/// @notice Thin typed interface to the Polymarket CTF Exchange V2
///         (`0xE111180000d2663C0091e4f400237545B87B996B` on Polygon mainnet,
///         Quantstamp + Cantina audited March 2026 —
///         https://github.com/Polymarket/ctf-exchange-v2). The vault calls
///         the per-user pause primitive and reads `hashOrder` for parity
///         assertion in the Polygon-fork integration test. The Exchange's
///         `matchOrders` / settlement / preapproval paths are intentionally
///         omitted — the vault is a passive callee for those (via
///         `isValidSignature`), never a caller.
/// @dev    Signatures mirror the cloned V2 reference implementation byte-for-
///         byte:
///         - `pauseUser` / `unpauseUser` from
///           `ctf-exchange-v2/src/exchange/mixins/UserPausable.sol:27-38`
///         - `hashOrder` from
///           `ctf-exchange-v2/src/exchange/mixins/Hashing.sol:22-24`
///           (selector `0x3d861a4d` on V2)
///         V1 had `cancelOrder` / `cancelOrders` / `incrementNonce` — those
///         selectors do NOT exist on V2 and would revert as unknown
///         functions. V2's only maker-callable defensive primitive is the
///         per-user pause (global self-pause with a block-interval delay;
///         no per-order revocation). See
///         `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md`
///         §7 for the full delta.
interface IExchange {
    /// @dev Sets a block-delayed pause on `msg.sender` so all open orders
    ///      with the caller as maker stop validating at the Exchange's
    ///      `_validateOrder` gate (`Trading.sol:62`). Permissionless — any
    ///      caller may pause themselves. Effective after
    ///      `userPauseBlockInterval` blocks (default 100, ~3 min on
    ///      Polygon at 2s blocks). The pause is global across all the
    ///      caller's open orders; there is NO per-order revocation in V2.
    ///      Source: UserPausable.sol:27-32.
    function pauseUser() external;

    /// @dev Clears the per-user pause on `msg.sender`. Permissionless —
    ///      any caller may self-unpause. Source: UserPausable.sol:35-38.
    function unpauseUser() external;

    /// @dev Returns the Exchange-side EIP-712 hash of `order`. The fork
    ///      parity test asserts this equals
    ///      `OrderHashLib.hashOrder(order, address(this), block.chainid)`.
    ///      Source: Hashing.sol:22-24. Selector `0x3d861a4d` on V2 (V1's
    ///      `0xe50e4f97` selector is NOT in the V2 dispatcher).
    function hashOrder(Order memory order) external view returns (bytes32);

    /// @dev Off-chain monitoring helper. Returns true if `user`'s pause
    ///      block has been reached (`block.number >= userPausedBlockAt[user]`).
    ///      The vault does not consume this; included for completeness so
    ///      off-chain tooling that imports `IExchange` does not need a
    ///      second interface. Source: UserPausable.sol:21-24.
    function isUserPaused(address user) external view returns (bool);

    /// @dev Off-chain monitoring helper. Returns the block at which the
    ///      `user`'s pause becomes effective (0 if not paused). Source:
    ///      UserPausable.sol:17.
    function userPausedBlockAt(address user) external view returns (uint256);
}
