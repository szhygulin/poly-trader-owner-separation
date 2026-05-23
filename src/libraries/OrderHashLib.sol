// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Order, ORDER_TYPEHASH } from "./OrderStructs.sol";

/// @title OrderHashLib
/// @notice Pure library that replicates the Polymarket CTF Exchange's
///         EIP-712 order hash. Returns the 32-byte digest the Exchange's
///         `hashOrder` produces for the same `Order`, parameterised by the
///         Exchange address (verifying contract) and `chainId`.
/// @dev    The library has NO storage, is not deployable on its own, and
///         never references the calling contract's own address. This is the
///         Pitfall 2 guard: the verifying contract in the EIP-712 domain
///         MUST be the Exchange's address, never the vault's. Callers pass
///         the configured Exchange address and `block.chainid` explicitly.
///
///         Domain typehash, name hash, and version hash are declared as
///         `keccak256(bytes("..."))` expressions rather than precomputed hex
///         literals — the compiler folds them at compile time, so a typo in
///         the source string changes the source string itself, not the
///         constant's value (it cannot silently desync).
///
///         The struct-hash field ordering matches
///         /tmp/poly-research/ctf-exchange/src/exchange/mixins/Hashing.sol
///         lines 22-37 exactly.
library OrderHashLib {
    /// @dev keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")
    ///      Equals 0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f.
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    /// @dev keccak256(bytes("Polymarket CTF Exchange")) — verified against the
    ///      cloned `CTFExchange.sol` ctor: `Hashing("Polymarket CTF Exchange", "1")`.
    bytes32 internal constant NAME_HASH = keccak256(bytes("Polymarket CTF Exchange"));

    /// @dev keccak256(bytes("1")) — Exchange's EIP-712 domain version.
    bytes32 internal constant VERSION_HASH = keccak256(bytes("1"));

    /// @notice Computes the EIP-712 four-field domain separator the Exchange
    ///         uses on `chainId` at address `exchange`.
    /// @param  chainId  the chain id the Exchange is deployed on (e.g. 137
    ///                  for Polygon mainnet)
    /// @param  exchange the verifying-contract address — MUST be the
    ///                  Polymarket CTF Exchange, NEVER the vault.
    function _domainSeparator(uint256 chainId, address exchange) internal pure returns (bytes32) {
        return keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, chainId, exchange));
    }

    /// @notice Computes the EIP-712 struct hash for `order`. Field ordering
    ///         mirrors the upstream `Hashing.sol::hashOrder` line-for-line.
    ///         `signature` is intentionally excluded — it is not part of the
    ///         typehash and is set after hashing.
    /// @dev    `order.side` and `order.signatureType` are enums; `abi.encode`
    ///         emits the underlying `uint8` zero-padded to 32 bytes, matching
    ///         the `uint8 side,uint8 signatureType` declarations in the
    ///         typehash string.
    function _structHash(Order memory order) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                ORDER_TYPEHASH,
                order.salt,
                order.maker,
                order.signer,
                order.taker,
                order.tokenId,
                order.makerAmount,
                order.takerAmount,
                order.expiration,
                order.nonce,
                order.feeRateBps,
                order.side,
                order.signatureType
            )
        );
    }

    /// @notice Computes the Polymarket CTF Exchange EIP-712 order hash for
    ///         `order`. The `exchange` argument MUST be the configured CTF
    ///         Exchange address. Passing the calling vault's own address
    ///         produces a domain-separator the Exchange will not match,
    ///         silently rejecting every order (Pitfall 2 of 04-RESEARCH).
    /// @param  order    the order to hash (the `signature` field is unused)
    /// @param  exchange the configured CTF Exchange address (verifying contract)
    /// @param  chainId  the chain id; vault callers pass `block.chainid`
    function hashOrder(Order memory order, address exchange, uint256 chainId) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", _domainSeparator(chainId, exchange), _structHash(order)));
    }
}
