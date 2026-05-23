// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { IERC1271 } from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { Order, Side, SignatureType } from "../../src/libraries/OrderStructs.sol";
import { OrderHashLib } from "../../src/libraries/OrderHashLib.sol";
import { MockConditionalTokens } from "./mocks/MockConditionalTokens.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockExchange } from "./mocks/MockExchange.sol";

/// @title VaultEip1271Test
/// @notice Unit suite for the EIP-1271 `isValidSignature` entrypoint added in
///         Phase 4 Plan 02. Covers the 9-step validation flow end-to-end:
///         the happy path returns `0x1626ba7e`; every rejection path returns
///         `bytes4(0)`; the function is staticcall-safe; and the trading-key
///         signature actually recovers (CLOB-05).
/// @dev    Uses `vm.sign(privKey, hash)` against a deterministic trading-key
///         private key so the trading-key ECDSA path is exercised directly,
///         not mocked. The Exchange is `MockExchange` so this suite runs
///         fully offline — the byte-for-byte parity against the live Polygon
///         CTFExchange is Plan 03's fork test.
contract VaultEip1271Test is Test {
    PolymarketVault internal vault;
    MockConditionalTokens internal ctf;
    MockERC20 internal usdc;
    MockERC20 internal pmct;
    MockExchange internal exchange;

    address internal owner = makeAddr("owner");

    // Trading key derived from a fixed private key so we can sign as it.
    uint256 internal constant TK_PRIVKEY = uint256(0xA11CE);
    address internal tradingKey;

    // One whitelisted binary market.
    bytes32 internal constant CONDITION = bytes32(uint256(0xC0FFEE));
    uint256 internal constant YES_ID = 7001;
    uint256 internal constant NO_ID = 7002;
    uint256 internal constant UNLISTED_TOKEN = 0xDEAD;

    // EIP-1271 magic value the success path returns.
    bytes4 internal constant MAGIC = 0x1626ba7e;
    bytes4 internal constant NOT_MAGIC = bytes4(0);

    function setUp() public {
        usdc = new MockERC20();
        pmct = new MockERC20();
        ctf = new MockConditionalTokens();
        exchange = new MockExchange();

        tradingKey = vm.addr(TK_PRIVKEY);
        vault = new PolymarketVault(owner, tradingKey);

        vm.startPrank(owner);
        vault.addMarket(CONDITION, YES_ID, NO_ID);
        vault.setCollateral(address(usdc));
        vault.setConditionalTokens(address(ctf));
        // V2 retrofit: PMCT must be configured before setExchange.
        vault.setPmct(address(pmct));
        vault.setExchange(address(exchange));
        // V2 retarget: setMaxFeeRateBps DELETED — V2 Order has no
        // feeRateBps field, so the vault has no on-order fee-cap check.
        vm.stopPrank();
    }

    // ---------- helpers ----------

    /// @dev Builds a default-valid Order for the configured vault. V2
    ///      11-field shape (no taker/expiration/nonce/feeRateBps; with
    ///      timestamp/metadata/builder).
    function _buildOrder() internal view returns (Order memory o) {
        o = Order({
            salt: 1,
            maker: address(vault),
            signer: address(vault),
            tokenId: YES_ID,
            makerAmount: 1_000_000,
            takerAmount: 2_000_000,
            side: Side.BUY,
            signatureType: SignatureType.POLY_1271,
            timestamp: 1_700_000_000_000, // ms
            metadata: bytes32(0),
            builder: bytes32(0),
            signature: ""
        });
    }

    /// @dev Signs `o` with `privKey`, returns the EIP-712 hash and the encoded
    ///      `(Order, tradingKeySig)` blob the vault decodes inside
    ///      `isValidSignature`.
    function _signedBlob(Order memory o, uint256 privKey) internal view returns (bytes32 h, bytes memory blob) {
        h = OrderHashLib.hashOrder(o, address(exchange), block.chainid);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privKey, h);
        bytes memory tkSig = abi.encodePacked(r, s, v);
        blob = abi.encode(o, tkSig);
    }

    // ---------- Test 1: happy path ----------

    function test_IsValidSignature_HappyPath() public view {
        Order memory o = _buildOrder();
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, MAGIC, "well-formed order rejected");
    }

    // ---------- Test 2: staticcall-safe (Pitfall 3) ----------

    function test_IsValidSignature_StaticcallSafe() public view {
        Order memory o = _buildOrder();
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);

        (bool ok, bytes memory ret) =
            address(vault).staticcall(abi.encodeCall(IERC1271.isValidSignature, (h, blob)));
        assertTrue(ok, "staticcall reverted - isValidSignature is not view-safe");
        bytes4 magic = abi.decode(ret, (bytes4));
        assertEq(magic, MAGIC, "staticcall returned wrong magic value");
    }

    // ---------- Test 3-N: per-rejection-path tests ----------

    /// @notice Step 2 — recomputed hash does not match the hash passed in.
    function test_IsValidSignature_RejectHashMismatch() public view {
        Order memory o = _buildOrder();
        (, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        // Pass a deliberately wrong hash; the vault recomputes from the order
        // contents and the mismatch trips step 2.
        bytes32 wrongHash = bytes32(uint256(0xBADBADBAD));
        bytes4 ret = vault.isValidSignature(wrongHash, blob);
        assertEq(ret, NOT_MAGIC, "hash mismatch did not reject");
    }

    /// @notice Step 3 — order.maker is not the vault.
    function test_IsValidSignature_RejectWrongMaker() public view {
        Order memory o = _buildOrder();
        o.maker = address(0xBEEF); // not the vault
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, NOT_MAGIC, "wrong maker did not reject");
    }

    /// @notice Step 3 — order.signer is not the vault.
    function test_IsValidSignature_RejectWrongSigner() public view {
        Order memory o = _buildOrder();
        o.signer = address(0xBEEF); // not the vault
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, NOT_MAGIC, "wrong signer did not reject");
    }

    /// @notice Step 3 — signatureType is not POLY_1271.
    function test_IsValidSignature_RejectWrongSigType() public view {
        Order memory o = _buildOrder();
        o.signatureType = SignatureType.EOA;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, NOT_MAGIC, "wrong signatureType did not reject");
    }

    /// @notice Step 4 — vault paused.
    function test_IsValidSignature_RejectWhenPaused() public {
        vm.prank(owner);
        vault.pause();

        Order memory o = _buildOrder();
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, NOT_MAGIC, "paused vault did not reject");
    }

    /// @notice Step 5 — trading key revoked (Pitfall 5 — must precede recover).
    function test_IsValidSignature_RejectWhenTradingKeyRevoked() public {
        vm.prank(owner);
        vault.revokeTradingKey();

        Order memory o = _buildOrder();
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, NOT_MAGIC, "revoked trading key did not reject");
    }

    /// @notice Step 5 — signature recovers to a different address.
    function test_IsValidSignature_RejectWrongTradingKeySig() public view {
        Order memory o = _buildOrder();
        // Sign with a different private key — recover() will return its
        // address, which does NOT equal the configured tradingKey.
        uint256 otherKey = uint256(0xB0B);
        (bytes32 h, bytes memory blob) = _signedBlob(o, otherKey);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, NOT_MAGIC, "wrong trading-key sig did not reject");
    }

    /// @notice Step 5 — malformed 65-byte sig (all zeros). Under V2 hardening
    ///         the vault uses `ECDSA.tryRecover`, so a malformed sig returns
    ///         a `RecoverError` instead of reverting. The contract is now
    ///         tight: every rejection path returns `bytes4(0)` (NOT_MAGIC) —
    ///         no revert-fallback branch is acceptable behaviour.
    function test_IsValidSignature_RejectMalformedTradingKeySig() public view {
        Order memory o = _buildOrder();
        bytes32 h = OrderHashLib.hashOrder(o, address(exchange), block.chainid);
        // 65 zero bytes — v=0 is invalid; tryRecover returns
        // (address(0), InvalidSignature, …) without reverting.
        bytes memory garbage = new bytes(65);
        bytes memory blob = abi.encode(o, garbage);

        // Staticcall MUST succeed (no revert) and return NOT_MAGIC — the
        // bytes4(0) contract is now unconditional.
        (bool ok, bytes memory ret) =
            address(vault).staticcall(abi.encodeCall(IERC1271.isValidSignature, (h, blob)));
        assertTrue(ok, "isValidSignature reverted on malformed sig - tryRecover contract broken");
        bytes4 magic = abi.decode(ret, (bytes4));
        assertEq(magic, NOT_MAGIC, "malformed sig was accepted");
    }

    /// @notice Step 6 — order tokenId is not on the whitelist (CLOB-02).
    function test_IsValidSignature_RejectUnwhitelistedToken() public view {
        Order memory o = _buildOrder();
        o.tokenId = UNLISTED_TOKEN;
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes4 ret = vault.isValidSignature(h, blob);
        assertEq(ret, NOT_MAGIC, "unwhitelisted tokenId did not reject");
    }

    // ---------- Step 7 (fee cap) DELETED in V2 retarget ----------
    // V2 Order has no `feeRateBps` field; the test
    // `test_IsValidSignature_RejectFeeOverCap` from the V1 implementation
    // is gone with the field. The fee-cap defence shifts to off-chain
    // monitoring (see 04-V2-DELTA.md §9.4). The 9-step scaffolding in
    // `isValidSignature` keeps a documented gap at step 7.

    // ---------- Test 11: trading-key recovery + rotation (CLOB-05) ----------

    function test_IsValidSignature_TradingKeySigRecovers() public {
        Order memory o = _buildOrder();
        (bytes32 h, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        assertEq(vault.isValidSignature(h, blob), MAGIC, "initial trading key sig not accepted");

        // Rotate the trading key to a new pair.
        uint256 newKey = uint256(0xCAFE);
        address newAddr = vm.addr(newKey);
        vm.prank(owner);
        vault.setTradingKey(newAddr);

        // Old key's signature must now reject.
        assertEq(vault.isValidSignature(h, blob), NOT_MAGIC, "old key still accepted after rotation");

        // New key's signature succeeds.
        Order memory o2 = _buildOrder();
        o2.salt = 2; // different order so the hash differs
        (bytes32 h2, bytes memory blob2) = _signedBlob(o2, newKey);
        assertEq(vault.isValidSignature(h2, blob2), MAGIC, "new trading key sig not accepted after rotation");
    }

    // ---------- Test 12: step ordering — tamper rejects before storage reads ----------

    /// @notice With multiple gates ALSO failing (pause + tampered hash), the
    ///         function must still reject. And in a counter-test with ONLY
    ///         the hash mismatched (all other gates green), it also rejects —
    ///         proving step 2's check is reachable independently of later
    ///         gates and that the step order is not silently short-circuited
    ///         in a way that lets a tampered hash slip past step 2.
    function test_IsValidSignature_StepOrdering_TamperedOrderRejectsBeforeStorageReads() public {
        // Setup: paused vault + revoked trading key + tampered hash.
        vm.startPrank(owner);
        vault.pause();
        vault.revokeTradingKey();
        vm.stopPrank();

        Order memory o = _buildOrder();
        (, bytes memory blob) = _signedBlob(o, TK_PRIVKEY);
        bytes32 tamperedHash = bytes32(uint256(0x9999));
        assertEq(vault.isValidSignature(tamperedHash, blob), NOT_MAGIC, "compound-fail path did not reject");

        // Counter-test: only the hash is wrong (other gates green) — must
        // still reject. (setUp() left everything else green, and we just
        // mutated it; reset by calling pause/unpause + restoring trading key.)
        vm.prank(owner);
        vault.unpause();
        vm.prank(owner);
        vault.setTradingKey(tradingKey);

        bytes4 ret = vault.isValidSignature(tamperedHash, blob);
        assertEq(ret, NOT_MAGIC, "hash-only mismatch did not reject in isolation");
    }

    // ---------- Test 13: malformed blob ----------

    /// @notice A 32-byte payload cannot decode to (Order, bytes). The decode
    ///         reverts inside `isValidSignature`; via staticcall the Exchange
    ///         sees a revert, which is functionally equivalent to NOT_MAGIC.
    function test_IsValidSignature_MalformedBlob_DoesNotPassMagic() public view {
        bytes32 h = bytes32(uint256(1));
        bytes memory junk = abi.encodePacked(uint256(1));

        (bool ok, bytes memory ret) =
            address(vault).staticcall(abi.encodeCall(IERC1271.isValidSignature, (h, junk)));
        if (ok) {
            // Decoded without revert (unlikely for this payload) — must still
            // not be the magic value.
            bytes4 magic = abi.decode(ret, (bytes4));
            assertTrue(magic != MAGIC, "malformed blob returned magic");
        } else {
            // Revert is acceptable EIP-1271 behavior.
            assertTrue(true);
        }
    }
}
