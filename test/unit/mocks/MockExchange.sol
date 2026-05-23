// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Order } from "../../../src/libraries/OrderStructs.sol";
import { OrderHashLib } from "../../../src/libraries/OrderHashLib.sol";

/// @title MockExchange
/// @notice Call-recording stand-in for the Polymarket CTF Exchange used in
///         offline unit tests. Records `msg.sender` of every cancel /
///         increment-nonce call so vault unit tests can assert the vault
///         itself is the caller (CLOB-06 msg.sender discipline — Pitfall 8 in
///         04-RESEARCH).
/// @dev    Test fixture only — no access control, no settlement, no signature
///         validation, no `matchOrders`. The full match / settle flow lives in
///         the orchestrator-run Polygon-fork integration suite (Plan 03). This
///         mock exposes a `hashOrder` so unit tests can compute the same
///         EIP-712 hash the vault sees and feed it into
///         `vault.isValidSignature` without standing up a real Exchange.
contract MockExchange {
    /// @notice `msg.sender` of every `cancelOrder` call AND every per-element
    ///         entry of every `cancelOrders` batch — flattened so a unit test
    ///         can assert "the vault is always the maker-caller" with one
    ///         array read.
    address[] public cancelOrderSenders;

    /// @notice Length of every `cancelOrders` batch the mock received, pushed
    ///         once per `cancelOrders` call.
    uint256[] public cancelOrdersBatchSizes;

    /// @notice `msg.sender` of every `incrementNonce` call.
    address[] public incrementNonceSenders;

    /// @notice Number of `cancelOrder` calls received.
    uint256 public cancelOrderCount;

    /// @notice Number of `cancelOrders` (batch) calls received.
    uint256 public cancelOrdersCount;

    /// @notice Number of `incrementNonce` calls received.
    uint256 public incrementNonceCount;

    /// @notice Records the caller of `cancelOrder`. The real Exchange enforces
    ///         `msg.sender == order.maker`; the mock records the sender so a
    ///         vault unit test can assert the vault was the caller.
    function cancelOrder(Order memory /* order */ ) external {
        cancelOrderSenders.push(msg.sender);
        cancelOrderCount += 1;
    }

    /// @notice Records the caller of `cancelOrders` once per batch element and
    ///         the batch size once per call.
    function cancelOrders(Order[] memory orders) external {
        for (uint256 i; i < orders.length; ++i) {
            cancelOrderSenders.push(msg.sender);
        }
        cancelOrdersBatchSizes.push(orders.length);
        cancelOrdersCount += 1;
    }

    /// @notice Records the caller of `incrementNonce`.
    function incrementNonce() external {
        incrementNonceSenders.push(msg.sender);
        incrementNonceCount += 1;
    }

    /// @notice Computes the EIP-712 order hash for `order` using this mock's
    ///         address as the verifying contract — the same recipe the vault's
    ///         `isValidSignature` step 2 applies. Lets unit tests synthesise
    ///         the exact hash the Exchange would pass into
    ///         `vault.isValidSignature` without forking Polygon.
    function hashOrder(Order memory order) external view returns (bytes32) {
        return OrderHashLib.hashOrder(order, address(this), block.chainid);
    }

    /// @notice Number of recorded `cancelOrderSenders` entries (read helper).
    function cancelOrderSendersLength() external view returns (uint256) {
        return cancelOrderSenders.length;
    }
}
