// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { OrderHashLib } from "../../src/libraries/OrderHashLib.sol";
import { Order, ORDER_TYPEHASH, Side, SignatureType } from "../../src/libraries/OrderStructs.sol";

/// @notice Thin wrapper that exposes OrderHashLib's `internal` constants and
///         helpers as external-pure functions so tests can compare them
///         against locally-recomputed values. Keeps the library itself free
///         of test-only entrypoints.
contract OrderHashLibExposed {
    function orderTypehash() external pure returns (bytes32) {
        return ORDER_TYPEHASH;
    }

    function eip712DomainTypehash() external pure returns (bytes32) {
        return OrderHashLib.EIP712_DOMAIN_TYPEHASH;
    }

    function nameHash() external pure returns (bytes32) {
        return OrderHashLib.NAME_HASH;
    }

    function versionHash() external pure returns (bytes32) {
        return OrderHashLib.VERSION_HASH;
    }

    function domainSeparator(uint256 chainId, address exchange) external pure returns (bytes32) {
        return OrderHashLib._domainSeparator(chainId, exchange);
    }

    function structHash(Order memory order) external pure returns (bytes32) {
        return OrderHashLib._structHash(order);
    }

    function hashOrder(Order memory order, address exchange, uint256 chainId) external pure returns (bytes32) {
        return OrderHashLib.hashOrder(order, exchange, chainId);
    }
}

/// @title OrderHashLibTest
/// @notice Locks the four EIP-712 primitives the V2 retrofit depends on:
///         - `ORDER_TYPEHASH` matches its V2 literal type string AND its
///           hardcoded V2 hex value
///           (`0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589`).
///         - `EIP712_DOMAIN_TYPEHASH` matches its literal type string (V2
///           reuses V1's domain typehash byte-for-byte).
///         - `NAME_HASH` / `VERSION_HASH` match
///           `keccak256(bytes("Polymarket CTF Exchange"))` /
///           `keccak256(bytes("2"))` (the version bumped V1 → V2).
///         - `hashOrder` is self-consistent with the inline manual
///           recomputation for a fixed `Order` vector — a regression in
///           either the domain hash, the V2 11-field struct ordering, or
///           the `\x19\x01` digest prefix is caught offline.
///         The byte-for-byte parity assertion against the live V2
///         `CTFExchange.hashOrder` is the Polygon-fork test
///         (`test/integration/OrderHashParity.t.sol`); this offline harness
///         exists to fail FAST on type-string drift.
contract OrderHashLibTest is Test {
    OrderHashLibExposed internal exposed;

    // Canonical Polygon mainnet CTFExchange V2 address. Source: V2 README
    // (`/tmp/poly-research/ctf-exchange-v2/README.md` line 18). Used here
    // only as a fixed verifying-contract address — the test does not touch
    // Polygon state.
    address internal constant POLYGON_CTF_EXCHANGE = 0xE111180000d2663C0091e4f400237545B87B996B;
    uint256 internal constant POLYGON_CHAIN_ID = 137;

    // V2 ORDER_TYPEHASH hardcoded literal — Structs.sol:25 of the cloned
    // V2 source. The on-chain `cast keccak` of the V2 type string equals
    // this value; the offline assertion below cross-checks the locally-
    // computed typehash matches the V2-canonical literal byte-for-byte.
    bytes32 internal constant V2_ORDER_TYPEHASH_LITERAL =
        0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589;

    function setUp() public {
        exposed = new OrderHashLibExposed();
    }

    /// @notice Re-derive ORDER_TYPEHASH from its V2 literal type string at
    ///         runtime and assert equality with the constant declared in
    ///         OrderStructs.sol. Locks the type string byte-for-byte: any
    ///         single-character drift (spacing, `uint8` → `uint256`, missing
    ///         comma) trips this immediately. Also cross-checks against the
    ///         hardcoded V2 hex literal pulled from Structs.sol:25.
    function test_OrderTypehash_LiteralStringMatches() public view {
        bytes32 derived = keccak256(
            bytes(
                "Order(uint256 salt,address maker,address signer,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint8 side,uint8 signatureType,uint256 timestamp,bytes32 metadata,bytes32 builder)"
            )
        );
        assertEq(exposed.orderTypehash(), derived, "ORDER_TYPEHASH literal string drift");
        // Hardcoded V2 typehash literal — must match the on-chain V2 source.
        assertEq(
            exposed.orderTypehash(),
            V2_ORDER_TYPEHASH_LITERAL,
            "ORDER_TYPEHASH does not match the V2 canonical literal"
        );
    }

    /// @notice Re-derive EIP712_DOMAIN_TYPEHASH from its literal string and
    ///         assert equality. Also pins the canonical hex value (V2
    ///         reuses V1's domain typehash byte-for-byte).
    function test_Eip712DomainTypehash_LiteralStringMatches() public view {
        bytes32 derived = keccak256(
            bytes("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")
        );
        assertEq(exposed.eip712DomainTypehash(), derived, "EIP712 domain typehash literal string drift");
        assertEq(
            exposed.eip712DomainTypehash(),
            bytes32(0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f),
            "EIP712 domain typehash diverges from canonical"
        );
    }

    /// @notice NAME_HASH must equal keccak256(bytes("Polymarket CTF Exchange"));
    ///         VERSION_HASH must equal keccak256(bytes("2")) under V2.
    function test_NameAndVersionHashes_Match() public view {
        assertEq(exposed.nameHash(), keccak256(bytes("Polymarket CTF Exchange")), "NAME_HASH drift");
        assertEq(exposed.versionHash(), keccak256(bytes("2")), "VERSION_HASH drift (must be V2 \"2\")");
    }

    /// @notice Build a fixed `Order` and assert that
    ///         `OrderHashLib.hashOrder(order, exchange, chainId)` matches an
    ///         inline manual recomputation following the same recipe. Catches
    ///         regressions in either the four-field domain hash or the
    ///         V2 11-field struct-hash field ordering without needing a
    ///         Polygon fork.
    function test_HashOrder_SelfConsistency_StaticVector() public view {
        Order memory order = Order({
            salt: 12345,
            maker: address(0xCAFE),
            signer: address(0xCAFE),
            tokenId: 0xabcdef,
            makerAmount: 1_000_000,
            takerAmount: 2_000_000,
            side: Side.BUY,
            signatureType: SignatureType.POLY_1271,
            timestamp: 1_700_000_000_000,
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: ""
        });

        // Inline recomputation — same recipe as OrderHashLib but inlined here
        // so a refactor that quietly changes the library's recipe (e.g.
        // reordering struct fields, swapping `abi.encode`/`abi.encodePacked`,
        // dropping the `\x19\x01` prefix) trips this test.
        bytes32 expectedDomain = keccak256(
            abi.encode(
                keccak256(bytes("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")),
                keccak256(bytes("Polymarket CTF Exchange")),
                keccak256(bytes("2")),
                POLYGON_CHAIN_ID,
                POLYGON_CTF_EXCHANGE
            )
        );
        bytes32 expectedStruct = keccak256(
            abi.encode(
                ORDER_TYPEHASH,
                order.salt,
                order.maker,
                order.signer,
                order.tokenId,
                order.makerAmount,
                order.takerAmount,
                order.side,
                order.signatureType,
                order.timestamp,
                order.metadata,
                order.builder
            )
        );
        bytes32 expectedDigest = keccak256(abi.encodePacked("\x19\x01", expectedDomain, expectedStruct));

        bytes32 actual = exposed.hashOrder(order, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);

        assertEq(exposed.domainSeparator(POLYGON_CHAIN_ID, POLYGON_CTF_EXCHANGE), expectedDomain, "domain mismatch");
        assertEq(exposed.structHash(order), expectedStruct, "struct hash mismatch");
        assertEq(actual, expectedDigest, "hashOrder digest mismatch");
    }
}
