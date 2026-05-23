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
/// @notice Locks the four EIP-712 primitives Plan 02 / Plan 03 depend on:
///         - `ORDER_TYPEHASH` matches its literal type string.
///         - `EIP712_DOMAIN_TYPEHASH` matches its literal type string.
///         - `NAME_HASH` / `VERSION_HASH` match
///           `keccak256(bytes("Polymarket CTF Exchange"))` / `keccak256(bytes("1"))`.
///         - `hashOrder` is self-consistent with the inline manual
///           recomputation for a fixed `Order` vector — a regression in
///           either the domain hash, the struct field-encoding order, or
///           the `\x19\x01` digest prefix is caught offline.
///         The byte-for-byte parity assertion against the live
///         `CTFExchange.hashOrder` is Plan 03's Polygon-fork test; this
///         offline harness exists to fail FAST on type-string drift.
contract OrderHashLibTest is Test {
    OrderHashLibExposed internal exposed;

    // Canonical Polygon mainnet CTFExchange address (cloned source:
    // broadcast/ExchangeDeployment.s.sol/137/deployExchange-latest.json).
    // Used here only as a fixed verifying-contract address — the test does
    // not touch Polygon state.
    address internal constant POLYGON_CTF_EXCHANGE = 0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E;
    uint256 internal constant POLYGON_CHAIN_ID = 137;

    function setUp() public {
        exposed = new OrderHashLibExposed();
    }

    /// @notice Re-derive ORDER_TYPEHASH from its literal type string at
    ///         runtime and assert equality with the constant declared in
    ///         OrderStructs.sol. Locks the type string byte-for-byte: any
    ///         single-character drift (spacing, `uint8` → `uint256`, missing
    ///         comma) trips this immediately.
    function test_OrderTypehash_LiteralStringMatches() public view {
        bytes32 derived = keccak256(
            bytes(
                "Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)"
            )
        );
        assertEq(exposed.orderTypehash(), derived, "ORDER_TYPEHASH literal string drift");
    }

    /// @notice Re-derive EIP712_DOMAIN_TYPEHASH from its literal string and
    ///         assert equality. Also pins the canonical hex value documented
    ///         in 04-RESEARCH (Pattern 1).
    function test_Eip712DomainTypehash_LiteralStringMatches() public view {
        bytes32 derived = keccak256(
            bytes("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")
        );
        assertEq(exposed.eip712DomainTypehash(), derived, "EIP712 domain typehash literal string drift");
        // Canonical value cross-checked against the cloned Polygon mainnet
        // CTFExchange constructor bytecode (PUSH immediate).
        assertEq(
            exposed.eip712DomainTypehash(),
            bytes32(0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f),
            "EIP712 domain typehash diverges from canonical"
        );
    }

    /// @notice NAME_HASH must equal keccak256(bytes("Polymarket CTF Exchange"));
    ///         VERSION_HASH must equal keccak256(bytes("1")).
    function test_NameAndVersionHashes_Match() public view {
        assertEq(exposed.nameHash(), keccak256(bytes("Polymarket CTF Exchange")), "NAME_HASH drift");
        assertEq(exposed.versionHash(), keccak256(bytes("1")), "VERSION_HASH drift");
    }

    /// @notice Build a fixed `Order` and assert that
    ///         `OrderHashLib.hashOrder(order, exchange, chainId)` matches an
    ///         inline manual recomputation following the same recipe. Catches
    ///         regressions in either the four-field domain hash or the
    ///         struct-hash field ordering without needing a Polygon fork.
    function test_HashOrder_SelfConsistency_StaticVector() public view {
        Order memory order = Order({
            salt: 12345,
            maker: address(0xCAFE),
            signer: address(0xCAFE),
            taker: address(0),
            tokenId: 0xabcdef,
            makerAmount: 1_000_000,
            takerAmount: 2_000_000,
            expiration: 0,
            nonce: 0,
            feeRateBps: 100,
            side: Side.BUY,
            signatureType: SignatureType.POLY_1271,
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
                keccak256(bytes("1")),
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
        bytes32 expectedDigest = keccak256(abi.encodePacked("\x19\x01", expectedDomain, expectedStruct));

        bytes32 actual = exposed.hashOrder(order, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);

        assertEq(exposed.domainSeparator(POLYGON_CHAIN_ID, POLYGON_CTF_EXCHANGE), expectedDomain, "domain mismatch");
        assertEq(exposed.structHash(order), expectedStruct, "struct hash mismatch");
        assertEq(actual, expectedDigest, "hashOrder digest mismatch");
    }
}
