// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";

/// @title SouspliLetter
/// @notice Verifies the envelope of a Souspli letter (format spec §5, §6) on chain and rebuilds the
///         manifest hash of a `societas-voice` or `works-attest` letter, so that a signed letter can be
///         counted as a vote or as an attestation.
/// @dev    Envelope = canonical CBOR map {1:v, 2:author{1:s,2:k,3:e?,4:ek?}, 3:man, 4:created,
///         5:path?, 6:seq?, 7:prev?, 8:{1:sig}}.
///         signing_input = "thing-envelope-v1:" || base64url_nopad(sha256(envelope without key 8)),
///         signed with EIP-191 personal_sign. The author key is a 20-byte address.
///         Unlike Souspli itself, a contract author is accepted here through ERC-1271.
library SouspliLetter {
    error BadEnvelope();
    error BadSignature();

    struct Envelope {
        address author;
        bytes32 man; // sha256 of the manifest
        uint64 created; // the author's claim, not a fact
        bytes32 id; // sha256 of the whole envelope: the letter's identity
    }

    bytes10 private constant SCHEME = "eth-eip191";

    /// @notice Parse an envelope strictly and check its signature. Reverts unless both hold.
    function verify(bytes calldata env) internal view returns (Envelope memory e) {
        uint256 p;
        uint8 major;
        uint64 n;
        uint64 v;

        (major, n, p) = _head(env, 0);
        if (major != 5 || n < 5 || n > 8) revert BadEnvelope();

        // 1: v == 1
        if (env[p] != 0x01 || env[p + 1] != 0x01) revert BadEnvelope();
        p += 2;

        // 2: author
        if (env[p] != 0x02) revert BadEnvelope();
        uint64 an;
        (major, an, p) = _head(env, p + 1);
        if (major != 5 || (an != 2 && an != 4)) revert BadEnvelope();
        // 1: scheme, text(10) "eth-eip191"
        if (env[p] != 0x01 || env[p + 1] != 0x6a || bytes10(env[p + 2:p + 12]) != SCHEME) revert BadEnvelope();
        p += 12;
        // 2: key, bytes(20)
        if (env[p] != 0x02 || env[p + 1] != 0x54) revert BadEnvelope();
        e.author = address(bytes20(env[p + 2:p + 22]));
        p += 22;
        if (an == 4) {
            if (env[p] != 0x03) revert BadEnvelope();
            p = _skip(env, p + 1, 3);
            if (env[p] != 0x04) revert BadEnvelope();
            p = _skip(env, p + 1, 2);
        }

        // 3: man, bytes(32)
        if (env[p] != 0x03 || env[p + 1] != 0x58 || env[p + 2] != 0x20) revert BadEnvelope();
        e.man = bytes32(env[p + 3:p + 35]);
        p += 35;

        // 4: created
        if (env[p] != 0x04) revert BadEnvelope();
        (major, v, p) = _head(env, p + 1);
        if (major != 0) revert BadEnvelope();
        e.created = v;

        // 5: path (text), 6: seq (uint), 7: prev (bytes) — optional, in order
        uint8 last = 4;
        uint64 seen = 5; // keys 1-4 and 8
        while (env[p] != 0x08) {
            uint8 key = uint8(env[p]);
            if (key <= last || key > 7) revert BadEnvelope();
            last = key;
            ++seen;
            p = _skip(env, p + 1, key == 5 ? 3 : key == 6 ? 0 : 2);
        }
        if (seen != n) revert BadEnvelope();

        // 8: {1: sig}
        uint256 sigStart = p;
        if (env[p + 1] != 0xa1 || env[p + 2] != 0x01) revert BadEnvelope();
        uint64 sl;
        (major, sl, p) = _head(env, p + 3);
        if (major != 2 || p + sl != env.length) revert BadEnvelope();
        bytes memory sig = env[p:];

        // The signed payload is the same map without its last entry.
        bytes32 payloadHash = sha256(abi.encodePacked(bytes1(uint8(0xa0 + n - 1)), env[1:sigStart]));
        bytes32 digest =
            keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n61thing-envelope-v1:", base64url(payloadHash)));

        // Souspli accepts v in {0,1} as well as {27,28}.
        if (sig.length == 65 && uint8(sig[64]) < 27) sig[64] = bytes1(uint8(sig[64]) + 27);
        if (!SignatureChecker.isValidSignatureNow(e.author, digest, sig)) revert BadSignature();

        e.id = sha256(env);
    }

    /// @notice sha256 of the canonical manifest of a `societas-voice` letter with these args and no
    ///         attachments: {1:1, 2:prog, 3:"societas-voice", 4:{chain, stance, society, subject}}.
    /// @dev    Keys are in canonical order (bytewise on their encoded form). `society` is 40 and
    ///         `subject` 64 lowercase hex characters without prefix.
    function voiceManifestHash(bytes32 prog, uint256 chainId, address society, bytes32 subject, string memory stance)
        internal
        pure
        returns (bytes32)
    {
        bytes memory s = bytes(stance);
        require(s.length < 24);
        return sha256(
            bytes.concat(
                abi.encodePacked(hex"a40101025820", prog, hex"036e", "societas-voice", hex"04a4"),
                abi.encodePacked(hex"65", "chain", _uint(chainId)),
                abi.encodePacked(hex"66", "stance", bytes1(uint8(0x60 + s.length)), s),
                abi.encodePacked(hex"67", "society", hex"7828", _hex(abi.encodePacked(society))),
                abi.encodePacked(hex"67", "subject", hex"7840", _hex(abi.encodePacked(subject)))
            )
        );
    }

    /// @notice sha256 of the canonical manifest of a `works-attest` letter with these args and no
    ///         attachments: {1:1, 2:prog, 3:"works-attest", 4:{asset, chain, state, period, society}}.
    /// @dev    `asset` and `period` are integers; `state` is "ok", "missing" or "broken".
    function attestManifestHash(
        bytes32 prog,
        uint256 chainId,
        address society,
        uint256 asset,
        uint256 period,
        string memory state
    ) internal pure returns (bytes32) {
        bytes memory s = bytes(state);
        require(s.length < 24);
        return sha256(
            bytes.concat(
                abi.encodePacked(hex"a40101025820", prog, hex"036c", "works-attest", hex"04a5"),
                abi.encodePacked(hex"65", "asset", _uint(asset)),
                abi.encodePacked(hex"65", "chain", _uint(chainId)),
                abi.encodePacked(hex"65", "state", bytes1(uint8(0x60 + s.length)), s),
                abi.encodePacked(hex"66", "period", _uint(period)),
                abi.encodePacked(hex"67", "society", hex"7828", _hex(abi.encodePacked(society)))
            )
        );
    }

    /// @notice base64url without padding of 32 bytes: 43 characters.
    function base64url(bytes32 d) internal pure returns (bytes memory out) {
        bytes memory t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
        uint256 v = uint256(d);
        out = new bytes(43);
        for (uint256 i; i < 42; ++i) {
            out[i] = t[(v >> (250 - 6 * i)) & 63];
        }
        out[42] = t[(v & 0xf) << 2];
    }

    // ── canonical CBOR helpers ───────────────────────────────────────────────

    /// @dev Read one CBOR head, rejecting anything but the shortest encoding.
    function _head(bytes calldata b, uint256 p) private pure returns (uint8 major, uint64 val, uint256 np) {
        uint8 ib = uint8(b[p]);
        major = ib >> 5;
        uint8 ai = ib & 0x1f;
        if (ai < 24) return (major, ai, p + 1);
        if (ai == 24) {
            val = uint8(b[p + 1]);
            if (val < 24) revert BadEnvelope();
            return (major, val, p + 2);
        }
        if (ai == 25) {
            val = uint16(bytes2(b[p + 1:p + 3]));
            if (val <= type(uint8).max) revert BadEnvelope();
            return (major, val, p + 3);
        }
        if (ai == 26) {
            val = uint32(bytes4(b[p + 1:p + 5]));
            if (val <= type(uint16).max) revert BadEnvelope();
            return (major, val, p + 5);
        }
        if (ai == 27) {
            val = uint64(bytes8(b[p + 1:p + 9]));
            if (val <= type(uint32).max) revert BadEnvelope();
            return (major, val, p + 9);
        }
        revert BadEnvelope();
    }

    /// @dev Skip one item that must be of the given major type (0 uint, 2 bytes, 3 text).
    function _skip(bytes calldata b, uint256 p, uint8 want) private pure returns (uint256 np) {
        (uint8 major, uint64 val, uint256 q) = _head(b, p);
        if (major != want) revert BadEnvelope();
        np = want == 0 ? q : q + val;
        if (np > b.length) revert BadEnvelope();
    }

    function _uint(uint256 v) private pure returns (bytes memory) {
        if (v < 24) return abi.encodePacked(uint8(v));
        if (v <= type(uint8).max) return abi.encodePacked(hex"18", uint8(v));
        if (v <= type(uint16).max) return abi.encodePacked(hex"19", uint16(v));
        if (v <= type(uint32).max) return abi.encodePacked(hex"1a", uint32(v));
        require(v <= type(uint64).max);
        return abi.encodePacked(hex"1b", uint64(v));
    }

    function _hex(bytes memory b) private pure returns (bytes memory out) {
        bytes16 t = "0123456789abcdef";
        out = new bytes(b.length * 2);
        for (uint256 i; i < b.length; ++i) {
            out[2 * i] = t[uint8(b[i]) >> 4];
            out[2 * i + 1] = t[uint8(b[i]) & 0xf];
        }
    }
}
