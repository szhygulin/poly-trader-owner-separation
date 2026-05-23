// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Order } from "../libraries/OrderStructs.sol";

/// @title IExchange
/// @notice Thin typed interface to the Polymarket CTF Exchange
///         (https://github.com/Polymarket/ctf-exchange). The vault calls
///         cancellation and reads the live `hashOrder` for parity assertion
///         in the Plan 03 Polygon-fork test. The Exchange's `matchOrders` /
///         settlement paths are intentionally omitted — the vault is a passive
///         callee for those (via `isValidSignature`), never a caller.
/// @dev    Signatures mirror the cloned reference implementation byte-for-byte:
///         - `cancelOrder` / `cancelOrders` from `ctf-exchange/src/exchange/mixins/Trading.sol`
///         - `incrementNonce` from `ctf-exchange/src/exchange/mixins/NonceManager.sol`
///         - `hashOrder` from `ctf-exchange/src/exchange/mixins/Hashing.sol`
///         Parameter location is `memory` because the upstream signatures
///         use memory — Solidity implicitly copies caller-side arguments at
///         the external-call boundary, so callers may pass arrays sitting in
///         caller memory or any other location without an explicit conversion.
interface IExchange {
    /// @dev Cancels a single open order. The Exchange enforces
    ///      `msg.sender == order.maker`; the vault IS the maker on every
    ///      order it produces, so the call must originate from the vault.
    ///      Source: Trading.sol line 37.
    function cancelOrder(Order memory order) external;

    /// @dev Cancels a batch of open orders, all owned by `msg.sender`.
    ///      Same maker-only constraint as `cancelOrder`.
    ///      Source: Trading.sol line 43.
    function cancelOrders(Order[] memory orders) external;

    /// @dev Increments `nonces[msg.sender]` by one, bulk-invalidating every
    ///      open order of the calling maker (the vault).
    ///      Source: NonceManager.sol line 9.
    function incrementNonce() external;

    /// @dev Returns the Exchange-side EIP-712 hash of `order`. The Plan 03
    ///      fork parity test asserts this equals
    ///      `OrderHashLib.hashOrder(order, address(this), block.chainid)`.
    ///      Source: Hashing.sol line 19.
    function hashOrder(Order memory order) external view returns (bytes32);
}
