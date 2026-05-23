// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Order } from "../../../src/libraries/OrderStructs.sol";
import { OrderHashLib } from "../../../src/libraries/OrderHashLib.sol";

/// @title MockExchange
/// @notice Call-recording stand-in for the Polymarket CTF Exchange V2 used
///         in offline unit tests. Records `msg.sender` of every
///         `pauseUser` / `unpauseUser` call so vault unit tests can assert
///         the vault itself is the caller (the Exchange's `UserPausable`
///         mixin keys on `msg.sender` — verified at
///         `ctf-exchange-v2/src/exchange/mixins/UserPausable.sol:27-38`).
/// @dev    Test fixture only — no access control, no settlement, no
///         signature validation, no `matchOrders`. The full match / settle
///         flow lives in the orchestrator-run Polygon-fork integration
///         suite. This mock exposes a `hashOrder` so unit tests can compute
///         the same EIP-712 hash the vault sees and feed it into
///         `vault.isValidSignature` without standing up a real Exchange.
///
///         V2 retarget: V1's `cancelOrder` / `cancelOrders` /
///         `incrementNonce` recorders are GONE. V2 has no per-order cancel
///         and no NonceManager. The replacement is `pauseUser` /
///         `unpauseUser`.
contract MockExchange {
    /// @notice `msg.sender` of every `pauseUser` call.
    address[] public pauseUserSenders;

    /// @notice `msg.sender` of every `unpauseUser` call.
    address[] public unpauseUserSenders;

    /// @notice Number of `pauseUser` calls received.
    uint256 public pauseUserCount;

    /// @notice Number of `unpauseUser` calls received.
    uint256 public unpauseUserCount;

    /// @notice Records the caller of `pauseUser`. The real V2 Exchange's
    ///         `UserPausable.pauseUser` keys on `msg.sender`; the mock
    ///         records the sender so a vault unit test can assert the
    ///         vault was the caller (Pitfall 8 / T-04-16 invariant
    ///         preserved across V1 → V2).
    function pauseUser() external {
        pauseUserSenders.push(msg.sender);
        pauseUserCount += 1;
    }

    /// @notice Records the caller of `unpauseUser`. Symmetric to `pauseUser`.
    function unpauseUser() external {
        unpauseUserSenders.push(msg.sender);
        unpauseUserCount += 1;
    }

    /// @notice Computes the EIP-712 order hash for `order` using this
    ///         mock's address as the verifying contract — the same recipe
    ///         the vault's `isValidSignature` step 2 applies. Lets unit
    ///         tests synthesise the exact hash the Exchange would pass into
    ///         `vault.isValidSignature` without forking Polygon.
    function hashOrder(Order memory order) external view returns (bytes32) {
        return OrderHashLib.hashOrder(order, address(this), block.chainid);
    }

    /// @notice Number of recorded `pauseUserSenders` entries (read helper).
    function pauseUserSendersLength() external view returns (uint256) {
        return pauseUserSenders.length;
    }

    /// @notice Number of recorded `unpauseUserSenders` entries (read helper).
    function unpauseUserSendersLength() external view returns (uint256) {
        return unpauseUserSenders.length;
    }
}
