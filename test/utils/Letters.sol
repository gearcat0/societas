// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {SouspliLetter} from "../../src/lib/SouspliLetter.sol";

/// @notice Builds minimal Souspli envelopes in tests: {v, author{s,k}, man, created, sig}.
library Letters {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function envelope(uint256 signerKey, address author, bytes32 man) internal pure returns (bytes memory) {
        bytes memory body = abi.encodePacked(
            hex"010102a2016a", "eth-eip191", hex"0254", author, hex"035820", man, hex"041a", uint32(1_800_000_000)
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, digest(abi.encodePacked(hex"a4", body)));
        return abi.encodePacked(hex"a5", body, hex"08a1015841", r, s, v);
    }

    function digest(bytes memory sigPayload) internal pure returns (bytes32) {
        return keccak256(
            abi.encodePacked(
                "\x19Ethereum Signed Message:\n61thing-envelope-v1:", SouspliLetter.base64url(sha256(sigPayload))
            )
        );
    }
}
