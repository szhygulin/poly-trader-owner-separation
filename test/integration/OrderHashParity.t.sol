// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { OrderHashLib } from "../../src/libraries/OrderHashLib.sol";
import { Order, Side, SignatureType } from "../../src/libraries/OrderStructs.sol";
import { IExchange } from "../../src/interfaces/IExchange.sol";

/// @title OrderHashParityTest
/// @notice FORK TEST — DO NOT RUN IN SUBAGENT CONTEXT.
///         Subagents have no Polygon RPC; this file lives under
///         `test/integration/` so the default `forge test` profile
///         (`no_match_path = "test/integration/**"` in `foundry.toml`) skips
///         it. The orchestrator runs the integration suite with
///         `FOUNDRY_PROFILE=integration forge test --fork-url $POLYGON_RPC_URL`
///         after this plan ships.
///
///         Closes ROADMAP Phase 4 success criterion 1: byte-for-byte parity
///         between the vault's offline `OrderHashLib.hashOrder` and the live
///         Polygon mainnet CTFExchange's `hashOrder` — the single
///         highest-confidence check against the Pitfall 1 silent
///         hash-shift class of bug. A one-character drift in the EIP-712
///         type string, a `uint256` substituted for `uint8`, or a wrong
///         domain `name`/`version` would all rejected an order from every
///         POLY_1271 maker at the Exchange — this parity assertion catches
///         all three.
/// @dev    Two assertions: a static deterministic fixture (cross-comparable
///         with Plan 01's `OrderHashLib::test_HashOrder_SelfConsistency_StaticVector`
///         offline check) and a fuzz harness that drives random orders
///         through both sides and asserts equality. The fuzz harness is the
///         load-bearing guarantee — the static fixture is the
///         human-readable smoke test.
contract OrderHashParityTest is Test {
    /// @notice Verified Polygon mainnet CTFExchange address. Source:
    ///         `/tmp/poly-research/ctf-exchange/broadcast/ExchangeDeployment.s.sol/137/deployExchange-latest.json`
    ///         — `contractName: "CTFExchange"`, `contractAddress` field.
    address constant POLYGON_CTF_EXCHANGE = 0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E;

    /// @notice Polygon mainnet chain id — pinned so a misconfigured RPC
    ///         (e.g. Mumbai testnet) trips the `require` in `setUp` instead
    ///         of silently producing the wrong domain hash.
    uint256 constant POLYGON_CHAIN_ID = 137;

    function setUp() public {
        // Fork Polygon mainnet — orchestrator supplies POLYGON_RPC_URL.
        vm.createSelectFork(vm.envString("POLYGON_RPC_URL"));
        require(block.chainid == POLYGON_CHAIN_ID, "wrong chain - POLYGON_RPC_URL must point at Polygon mainnet (137)");
    }

    /// @notice Static-fixture parity: a deterministic, human-readable Order
    ///         whose hash MUST match across the offline library and the
    ///         live Exchange. Cross-comparable with Plan 01's offline
    ///         self-consistency vector (same field values) so a divergence
    ///         localises to either the library OR the live Exchange, not
    ///         the test fixture.
    function test_HashParity_StaticFixture() public view {
        Order memory o = Order({
            salt: 12345,
            maker: address(0xCAFE),
            signer: address(0xCAFE),
            taker: address(0),
            tokenId: 0xabcdef,
            makerAmount: 1_000_000, // 1 USDC at 6 decimals
            takerAmount: 2_000_000,
            expiration: 0, // never
            nonce: 0,
            feeRateBps: 100,
            side: Side.BUY,
            signatureType: SignatureType.POLY_1271,
            signature: "" // excluded from the hash by the typehash
         });
        bytes32 local = OrderHashLib.hashOrder(o, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        bytes32 live = IExchange(POLYGON_CTF_EXCHANGE).hashOrder(o);
        assertEq(local, live, "EIP-712 order hash parity broken (static fixture)");
    }

    /// @notice Fuzz-driven parity: random Orders through both sides; the
    ///         load-bearing assertion that the library matches the live
    ///         Exchange across the full input space. POLY_1271 is pinned
    ///         on the signatureType (taker is also pinned to zero — for
    ///         POLY_1271 the Exchange's `_validateTaker` requires
    ///         `taker == 0 || taker == operator`, and only the zero case
    ///         is universally hash-valid; this fuzz harness asserts only
    ///         hash parity, not Exchange-side acceptance). `signer` is
    ///         pinned to `maker` to mirror the POLY_1271 invariant
    ///         (`signer == maker` per
    ///         `/tmp/poly-research/ctf-exchange/src/exchange/mixins/Signatures.sol`).
    function testFuzz_HashParity(
        uint256 salt,
        address maker,
        uint256 tokenId,
        uint256 makerAmount,
        uint256 takerAmount,
        uint256 expiration,
        uint256 nonce,
        uint16 feeRateBps,
        uint8 sideRaw
    ) public view {
        Side side = sideRaw % 2 == 0 ? Side.BUY : Side.SELL;
        Order memory o = Order({
            salt: salt,
            maker: maker,
            signer: maker,
            taker: address(0),
            tokenId: tokenId,
            makerAmount: makerAmount,
            takerAmount: takerAmount,
            expiration: expiration,
            nonce: nonce,
            feeRateBps: feeRateBps,
            side: side,
            signatureType: SignatureType.POLY_1271,
            signature: ""
        });
        bytes32 local = OrderHashLib.hashOrder(o, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        bytes32 live = IExchange(POLYGON_CTF_EXCHANGE).hashOrder(o);
        assertEq(local, live, "EIP-712 order hash parity broken (fuzz)");
    }
}
