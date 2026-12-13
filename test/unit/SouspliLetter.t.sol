// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {SouspliLetter} from "../../src/lib/SouspliLetter.sol";
import {Mock1271Wallet} from "../mocks/Mock1271Wallet.sol";
import {Letters} from "../utils/Letters.sol";

contract LetterHarness {
    function verify(bytes calldata env) external view returns (SouspliLetter.Envelope memory) {
        return SouspliLetter.verify(env);
    }

    function manifestHash(bytes32 prog, uint256 chain, address society, bytes32 subject, string memory stance)
        external
        pure
        returns (bytes32)
    {
        return SouspliLetter.voiceManifestHash(prog, chain, society, subject, stance);
    }

    function attestHash(
        bytes32 prog,
        uint256 chain,
        address society,
        uint256 asset,
        uint256 period,
        string memory state
    ) external pure returns (bytes32) {
        return SouspliLetter.attestManifestHash(prog, chain, society, asset, period, state);
    }

    function b64(bytes32 d) external pure returns (string memory) {
        return string(SouspliLetter.base64url(d));
    }
}

/// @notice The fixtures were produced and admitted by Souspli's own format library
///         (souspli/gen-fixtures.sh). The Solidity verifier has to agree with it byte for byte.
contract SouspliLetterTest is Test {
    LetterHarness internal h = new LetterHarness();
    string internal json;
    address internal society;
    bytes32 internal subject;
    uint256 internal chain;

    function setUp() public {
        json = vm.readFile("test/fixtures/letters.json");
        society = vm.parseJsonAddress(json, ".society");
        subject = vm.parseJsonBytes32(json, ".subject");
        chain = vm.parseJsonUint(json, ".chain");
    }

    function _check(string memory name, bool attest) internal view {
        bytes memory env = vm.parseJsonBytes(json, string.concat(".", name, ".envelope"));
        SouspliLetter.Envelope memory e = h.verify(env);
        assertEq(e.author, vm.parseJsonAddress(json, string.concat(".", name, ".author")), "author");
        assertEq(e.id, vm.parseJsonBytes32(json, string.concat(".", name, ".id")), "id");
        assertEq(e.created, 1_800_000_000, "created");
        bytes32 progHash = vm.parseJsonBytes32(json, string.concat(".", name, ".prog"));
        string memory word = vm.parseJsonString(json, string.concat(".", name, ".word"));
        if (attest) {
            uint256 asset = vm.parseJsonUint(json, ".asset");
            uint256 period = vm.parseJsonUint(json, ".period");
            assertEq(e.man, h.attestHash(progHash, chain, society, asset, period, word), "manifest");
        } else {
            assertEq(e.man, h.manifestHash(progHash, chain, society, subject, word), "manifest");
        }
    }

    function _check(string memory name) internal view {
        _check(name, false);
    }

    function test_attestLetter_ok() public view {
        _check("attestOk", true);
    }

    function test_attestLetter_missingWithEncryptionKey() public view {
        _check("attestMissing", true);
    }

    function test_attestLetter_broken() public view {
        _check("attestBroken", true);
    }

    function test_attestManifestDependsOnEveryArg() public view {
        bytes32 p = vm.parseJsonBytes32(json, ".attestOk.prog");
        bytes32 base = h.attestHash(p, chain, society, 7, 694444, "ok");
        assertTrue(base != h.attestHash(p, chain + 1, society, 7, 694444, "ok"));
        assertTrue(base != h.attestHash(p, chain, address(1), 7, 694444, "ok"));
        assertTrue(base != h.attestHash(p, chain, society, 8, 694444, "ok"));
        assertTrue(base != h.attestHash(p, chain, society, 7, 694445, "ok"));
        assertTrue(base != h.attestHash(p, chain, society, 7, 694444, "broken"));
    }

    function test_attestProgramHashMatchesFile() public view {
        assertEq(sha256(vm.readFileBinary("souspli/works-attest.html")), vm.parseJsonBytes32(json, ".attestOk.prog"));
    }

    function test_souspliLetter_plain() public view {
        _check("plain");
    }

    function test_souspliLetter_withEncryptionKey() public view {
        _check("enc");
    }

    function test_souspliLetter_withPathAndSeq() public view {
        _check("chained");
    }

    function test_souspliConformanceVector() public view {
        SouspliLetter.Envelope memory e = h.verify(vm.parseJsonBytes(json, ".conformance.envelope"));
        assertEq(e.author, vm.parseJsonAddress(json, ".conformance.author"));
    }

    function test_programHashMatchesFile() public view {
        assertEq(sha256(vm.readFileBinary("souspli/societas-voice.html")), vm.parseJsonBytes32(json, ".plain.prog"));
    }

    function test_manifestDependsOnEveryArg() public view {
        bytes32 p = vm.parseJsonBytes32(json, ".plain.prog");
        bytes32 base = h.manifestHash(p, chain, society, subject, "for");
        assertTrue(base != h.manifestHash(p, chain + 1, society, subject, "for"));
        assertTrue(base != h.manifestHash(p, chain, address(1), subject, "for"));
        assertTrue(base != h.manifestHash(p, chain, society, bytes32(uint256(1)), "for"));
        assertTrue(base != h.manifestHash(p, chain, society, subject, "veto"));
        assertTrue(base != h.manifestHash(bytes32(0), chain, society, subject, "for"));
    }

    function test_base64url() public view {
        assertEq(h.b64(bytes32(0)), "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA");
        assertEq(h.b64(bytes32(type(uint256).max)), "__________________________________________8");
        // sha256("") in base64url
        assertEq(h.b64(sha256("")), "47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU");
    }

    function testFuzz_tamperedEnvelopeNeverVerifiesAsAuthor(uint256 at, uint8 flip) public {
        bytes memory env = vm.parseJsonBytes(json, ".plain.envelope");
        address author = vm.parseJsonAddress(json, ".plain.author");
        bytes32 man = h.verify(env).man;
        at = bound(at, 0, env.length - 1);
        flip = uint8(bound(flip, 1, 255));
        uint8 was = uint8(env[at]);
        env[at] = bytes1(uint8(env[at]) ^ flip);
        // Souspli takes the recovery byte as 0/1 or 27/28, so that one change leaves the same letter.
        if (at == env.length - 1 && uint256(uint8(env[at])) + 27 == was) return;
        try h.verify(env) returns (SouspliLetter.Envelope memory e) {
            // The only acceptable survivor would be a letter that says the same thing by the same author.
            assertTrue(e.author != author || e.man != man, "tampered letter accepted");
            assertTrue(e.author != author, "forged as the author");
        } catch {}
    }

    function test_rejectsTrailingBytesAndTruncation() public {
        bytes memory env = vm.parseJsonBytes(json, ".plain.envelope");
        vm.expectRevert();
        h.verify(abi.encodePacked(env, hex"00"));
        bytes memory cut = new bytes(env.length - 1);
        for (uint256 i; i < cut.length; ++i) {
            cut[i] = env[i];
        }
        vm.expectRevert();
        h.verify(cut);
    }

    function test_rejectsOtherScheme() public {
        // Souspli's nostr-schnorr vector: valid there, not a vote here.
        vm.expectRevert();
        h.verify(
            hex"a5010102a2016d6e6f7374722d7363686e6f72720258204d4b6cd1361032ca9bd2aeb9d900aa4d45d9ead80ac9423374c451a7254d0766035820101e4b39e645030ebfb4bbe66b19839b5248b6c8ac3eae49b34d990527683af1041a6553f10008a101584064275f6b2ac664b9ac055c5f506a370433b051a256db06f1b66ee2584034e7d2cc2123950a61c505a34d2db379ff81721afdc68e59fd26b5297853172cf92687"
        );
    }

    function test_testBuilderAgreesWithVerifier() public {
        (address who, uint256 key) = makeAddrAndKey("someone");
        SouspliLetter.Envelope memory e = h.verify(Letters.envelope(key, who, keccak256("m")));
        assertEq(e.author, who);
        assertEq(e.man, keccak256("m"));
    }

    function test_contractWalletAuthor() public {
        (address owner, uint256 key) = makeAddrAndKey("owner");
        Mock1271Wallet wallet = new Mock1271Wallet(owner);
        SouspliLetter.Envelope memory e = h.verify(Letters.envelope(key, address(wallet), keccak256("m")));
        assertEq(e.author, address(wallet));

        (, uint256 other) = makeAddrAndKey("other");
        bytes memory forged = Letters.envelope(other, address(wallet), keccak256("m"));
        vm.expectRevert(SouspliLetter.BadSignature.selector);
        h.verify(forged);
    }
}
