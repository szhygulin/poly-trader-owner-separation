// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// OrderStructs
//
// Polymarket CTF Exchange order primitives the vault mirrors for its
// POLY_1271 `isValidSignature` validation path. Defines the `Order` struct,
// the two side / signature-type enums it embeds, and the EIP-712
// `ORDER_TYPEHASH` the Exchange uses to hash orders.
//
// Source: /tmp/poly-research/ctf-exchange/src/exchange/libraries/OrderStructs.sol
// DO NOT alter field order, types, or the typehash string — the Exchange's
// `verifyPoly1271Signature` and its `hashOrder` path rely on byte-for-byte
// equality of the type string and the struct field order. The upstream
// match-type enum and order-status struct are intentionally omitted: the
// vault never consumes them, and keeping the surface narrow makes drift
// cheaper to spot.
//
// Deviations from the upstream file are documented:
//   (1) `pragma solidity 0.8.24;` instead of `pragma solidity <0.9.0;` to
//       match the project's pinned compiler.
//   (2) SPDX header is MIT (same as upstream).
//   (3) The unused upstream match-type enum and order-status struct are
//       dropped — the vault never references them.
//
// `side` and `signatureType` are declared as `uint8` in the typehash string
// (matching upstream) — they are encoded as their underlying `uint8` value by
// `abi.encode` of the enum, zero-padded to 32 bytes. All four variants of
// `SignatureType` are kept even though only `POLY_1271` (value 3) is used by
// the vault, because the enum's numeric values become part of the typehash-
// encoded payload — removing variants would shift `POLY_1271` to a different
// number and break signature parity at the Exchange.

bytes32 constant ORDER_TYPEHASH = keccak256(
    "Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)"
);

struct Order {
    /// @notice Unique salt that gives every order its own hash even when other
    ///         fields collide.
    uint256 salt;
    /// @notice Source of funds for the order. For the vault this MUST equal
    ///         the vault's own address — the Exchange's `verifyPoly1271Signature`
    ///         requires `signer == maker` AND calls `isValidSignature` on
    ///         `maker`, so the vault is both.
    address maker;
    /// @notice Signer of the order. For POLY_1271 it MUST equal `maker`; the
    ///         trading-key authorisation lives inside the `signature` blob,
    ///         not in this field.
    address signer;
    /// @notice Address the order is filled against. The zero address marks the
    ///         order public (any taker, in practice the Polymarket operator).
    address taker;
    /// @notice CTF ERC-1155 token id traded by the order.
    ///         BUY: token id being bought (maker-asset id).
    ///         SELL: token id being sold (taker-asset id).
    uint256 tokenId;
    /// @notice Maximum amount of `maker` tokens the maker will spend.
    uint256 makerAmount;
    /// @notice Minimum amount of `taker` tokens the maker will receive.
    uint256 takerAmount;
    /// @notice Unix timestamp after which the order is expired. Zero = never.
    uint256 expiration;
    /// @notice Maker's Exchange nonce; `incrementNonce` invalidates every
    ///         currently-open order in one tx.
    uint256 nonce;
    /// @notice Fee rate, in basis points, the Exchange charges the maker on
    ///         fill proceeds. Capped on the Exchange at 1000 bps; the vault
    ///         applies its own owner-set `maxFeeRateBps` on top.
    uint256 feeRateBps;
    /// @notice Order side — BUY or SELL.
    Side side;
    /// @notice Signature scheme. Vault orders are always `POLY_1271`.
    SignatureType signatureType;
    /// @notice The order signature blob. Excluded from the EIP-712 order hash.
    ///         For POLY_1271 the vault format is `abi.encode(Order, tradingKeySig)`
    ///         — the inner Order is the decoded payload, the trailing
    ///         `tradingKeySig` is the trading key's ECDSA over the order hash.
    bytes signature;
}

enum SignatureType {
    // 0: ECDSA EIP-712 signatures signed by EOAs
    EOA,
    // 1: EIP-712 signatures signed by EOAs that own Polymarket Proxy wallets
    POLY_PROXY,
    // 2: EIP-712 signatures signed by EOAs that own Polymarket Gnosis safes
    POLY_GNOSIS_SAFE,
    // 3: EIP-1271 signatures signed by smart contracts — used by smart-contract
    //    wallets and by this vault.
    POLY_1271
}

enum Side {
    // 0: buy
    BUY,
    // 1: sell
    SELL
}
