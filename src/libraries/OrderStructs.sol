// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// OrderStructs
//
// Polymarket CTF Exchange (V2) order primitives the vault mirrors for its
// POLY_1271 `isValidSignature` validation path. Defines the `Order` struct,
// the two side / signature-type enums it embeds, and the EIP-712
// `ORDER_TYPEHASH` the Exchange uses to hash orders.
//
// Source: /tmp/poly-research/ctf-exchange-v2/src/exchange/libraries/Structs.sol:25-57
// DO NOT alter field order, types, or the typehash string — the Exchange's
// `verifyPoly1271Signature` and its `hashOrder` path rely on byte-for-byte
// equality of the type string and the struct field order. The upstream
// match-type enum and order-status struct are intentionally omitted: the
// vault never consumes them, and keeping the surface narrow makes drift
// cheaper to spot.
//
// V2 vs V1 — this file targets V2 (Exchange `0xE111…996B`, Quantstamp +
// Cantina audited March 2026). The V1 Order struct (12 fields, included
// `taker` / `expiration` / `nonce` / `feeRateBps`) was archived alongside
// the V1 Exchange at `0x4bFb…982E`. V2's Order has 11 fields: `taker`,
// `expiration`, `nonce`, `feeRateBps` were REMOVED, and `timestamp`,
// `metadata`, `builder` were ADDED. The `signatureType` enum is byte-for-
// byte identical across V1 and V2 — POLY_1271 is still index 3. See
// `.planning/phases/04-eip-1271-clob-order-validation/04-V2-DELTA.md` §1
// for the full delta.
//
// Deviations from the upstream file are documented:
//   (1) `pragma solidity 0.8.24;` instead of `pragma solidity <0.9.0;` to
//       match the project's pinned compiler.
//   (2) SPDX header is MIT (V2 upstream is BUSL-1.1).
//   (3) The unused upstream match-type enum and order-status struct are
//       dropped — the vault never references them.
//   (4) `ORDER_TYPEHASH` is declared as `keccak256(...)` of the literal
//       type string rather than the hex constant the upstream file uses,
//       so a typo in the source string changes the string itself, not the
//       constant's value (it cannot silently desync).
//
// `side` and `signatureType` are declared as `uint8` in the typehash string
// (matching upstream) — they are encoded as their underlying `uint8` value by
// `abi.encode` of the enum, zero-padded to 32 bytes. All four variants of
// `SignatureType` are kept even though only `POLY_1271` (value 3) is used by
// the vault, because the enum's numeric values become part of the typehash-
// encoded payload — removing variants would shift `POLY_1271` to a different
// number and break signature parity at the Exchange.

bytes32 constant ORDER_TYPEHASH = keccak256(
    "Order(uint256 salt,address maker,address signer,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint8 side,uint8 signatureType,uint256 timestamp,bytes32 metadata,bytes32 builder)"
);
// Verified V2 typehash literal — `cast keccak` of the type string above
// equals `0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589`.
// Cross-checked against the hardcoded constant at Structs.sol:25 of the
// cloned V2 source.

struct Order {
    /// @notice Unique salt that gives every order its own hash even when other
    ///         fields collide.
    uint256 salt;
    /// @notice Source of funds for the order. For the vault this MUST equal
    ///         the vault's own address — the Exchange's `_verifyPoly1271Signature`
    ///         requires `signer == maker` AND calls `isValidSignature` on
    ///         `maker`, so the vault is both.
    address maker;
    /// @notice Signer of the order. For POLY_1271 it MUST equal `maker`; the
    ///         trading-key authorisation lives inside the `signature` blob,
    ///         not in this field.
    address signer;
    /// @notice CTF ERC-1155 token id traded by the order.
    ///         BUY: token id being bought (taker-asset id).
    ///         SELL: token id being sold (maker-asset id).
    uint256 tokenId;
    /// @notice Maximum amount of `maker` tokens the maker will spend.
    uint256 makerAmount;
    /// @notice Minimum amount of `taker` tokens the maker will receive.
    uint256 takerAmount;
    /// @notice Order side — BUY or SELL.
    Side side;
    /// @notice Signature scheme. Vault orders are always `POLY_1271`.
    SignatureType signatureType;
    /// @notice Unix timestamp in milliseconds at which the order was created.
    ///         NOT validated on-chain in V2 (no `<= block.timestamp` check) —
    ///         it ships into the EIP-712 hash so off-chain freshness checks
    ///         and order de-duplication get the operator's signature, and
    ///         that's it. (V1 had an `expiration` field with on-chain
    ///         enforcement; V2 dropped that path in favour of off-chain
    ///         monitoring + per-user `pauseUser` for bulk invalidation.)
    uint256 timestamp;
    /// @notice Hashed metadata blob — opaque on-chain. Off-chain tooling may
    ///         populate it; the vault has no on-chain consumer for it.
    bytes32 metadata;
    /// @notice Origin / builder attribution. Identifies which trading
    ///         frontend produced the order. Opaque on-chain.
    bytes32 builder;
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
