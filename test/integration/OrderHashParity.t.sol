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
///         Polygon mainnet CTF Exchange V2's `hashOrder` — the single
///         highest-confidence check against the Pitfall 1 silent
///         hash-shift class of bug. A one-character drift in the EIP-712
///         type string, a `uint256` substituted for `uint8`, a wrong
///         domain `name`/`version`, or a single field swapped in the
///         V2 11-field struct ordering would all reject every order from
///         a POLY_1271 maker at the Exchange — this parity assertion
///         catches each of them.
/// @dev    Two assertions: a static deterministic fixture (cross-comparable
///         with the offline `OrderHashLib::test_HashOrder_SelfConsistency_StaticVector`
///         check) and a fuzz harness that drives random orders through both
///         sides and asserts equality. The fuzz harness is the load-bearing
///         guarantee — the static fixture is the human-readable smoke test.
contract OrderHashParityTest is Test {
    /// @notice Verified Polygon mainnet CTF Exchange V2 address. Source:
    ///         V2 README at `/tmp/poly-research/ctf-exchange-v2/README.md`
    ///         line 18 (`CTFExchangeV2 — 0xE111180000d2663C0091e4f400237545B87B996B`).
    ///         The V1 Exchange at `0x4bFb…982E` is archived and does not
    ///         expose POLY_1271.
    address constant POLYGON_CTF_EXCHANGE = 0xE111180000d2663C0091e4f400237545B87B996B;

    /// @notice Polygon mainnet chain id — pinned so a misconfigured RPC
    ///         (e.g. Mumbai testnet) trips the `require` in `setUp` instead
    ///         of silently producing the wrong domain hash.
    uint256 constant POLYGON_CHAIN_ID = 137;

    /// @notice Expected V2 `hashOrder` output for the static fixture below.
    ///         Pre-computed on Polygon mainnet by the orchestrator via
    ///         `cast call` against V2 `hashOrder` with the same fixture
    ///         values, so a divergence between the on-chain V2 output and
    ///         the test's expectation will trip the fork test immediately.
    bytes32 internal constant V2_STATIC_FIXTURE_EXPECTED_HASH =
        0x0575b227ef94bde2dc4842fc8868fd248c3c9a23ec2ff95dc57d4d3c2f17bc40;

    function setUp() public {
        // Fork Polygon mainnet — orchestrator supplies POLYGON_RPC_URL.
        vm.createSelectFork(vm.envString("POLYGON_RPC_URL"));
        require(block.chainid == POLYGON_CHAIN_ID, "wrong chain - POLYGON_RPC_URL must point at Polygon mainnet (137)");
    }

    /// @notice Static-fixture parity: a deterministic, human-readable V2
    ///         Order whose hash MUST match across (a) the offline library,
    ///         (b) the live V2 Exchange, and (c) the pre-computed expected
    ///         hash captured at orchestrator-research time. The triple-
    ///         match localises a divergence to either the library OR the
    ///         live Exchange (each side is independently cross-checked
    ///         against the expected literal).
    function test_HashParity_StaticFixture() public view {
        Order memory o = Order({
            salt: 12345,
            maker: address(0xCAFE),
            signer: address(0xCAFE),
            tokenId: 11259375, // = 0xabcdef
            makerAmount: 1_000_000, // 1 USDC at 6 decimals
            takerAmount: 2_000_000,
            side: Side.BUY,
            signatureType: SignatureType.POLY_1271,
            timestamp: 1_700_000_000_000, // ms (V2 records timestamp in milliseconds)
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: "" // excluded from the hash by the typehash
         });
        bytes32 local = OrderHashLib.hashOrder(o, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        bytes32 live = IExchange(POLYGON_CTF_EXCHANGE).hashOrder(o);
        assertEq(local, live, "EIP-712 order hash parity broken (static fixture)");
        // Cross-check against the orchestrator-pre-computed V2 hash so a
        // divergence isolates to the offline library independent of the
        // live call.
        assertEq(local, V2_STATIC_FIXTURE_EXPECTED_HASH, "OrderHashLib diverges from expected V2 hash");
        assertEq(live, V2_STATIC_FIXTURE_EXPECTED_HASH, "Live V2 hashOrder diverges from expected");
    }

    /// @notice Fuzz-driven parity: random V2-shaped Orders through both
    ///         sides; the load-bearing assertion that the library matches
    ///         the live V2 Exchange across the full input space. POLY_1271
    ///         is pinned on `signatureType` because Signatures.sol's
    ///         `_verifyPoly1271Signature` (V2: byte-for-byte identical to
    ///         V1) requires `signer == maker`; the fuzz pins `signer = maker`
    ///         to match that invariant — this harness asserts only hash
    ///         parity, not Exchange-side acceptance.
    function testFuzz_HashParity(
        uint256 salt,
        address maker,
        uint256 tokenId,
        uint256 makerAmount,
        uint256 takerAmount,
        uint256 timestamp,
        bytes32 metadata,
        bytes32 builder,
        uint8 sideRaw
    ) public view {
        Side side = sideRaw % 2 == 0 ? Side.BUY : Side.SELL;
        Order memory o = Order({
            salt: salt,
            maker: maker,
            signer: maker,
            tokenId: tokenId,
            makerAmount: makerAmount,
            takerAmount: takerAmount,
            side: side,
            signatureType: SignatureType.POLY_1271,
            timestamp: timestamp,
            metadata: metadata,
            builder: builder,
            signature: ""
        });
        bytes32 local = OrderHashLib.hashOrder(o, POLYGON_CTF_EXCHANGE, POLYGON_CHAIN_ID);
        bytes32 live = IExchange(POLYGON_CTF_EXCHANGE).hashOrder(o);
        assertEq(local, live, "EIP-712 order hash parity broken (fuzz)");
    }
}
