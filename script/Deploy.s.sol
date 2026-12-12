// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

import {Partnership} from "../src/Partnership.sol";
import {Workshop} from "../src/Workshop.sol";
import {Assembly} from "../src/Assembly.sol";
import {SocietyTimelock} from "../src/SocietyTimelock.sol";
import {SafeAddresses, SepoliaAddresses, ISafe, ISafeProxyFactory, IMultiSend, ICreateCall} from "./Addresses.sol";

/// @title Deploy
/// @notice Deploys the society from a Safe. The broadcasting key only signs as an owner of the
///         Safe: every contract is created by the Safe itself (CREATE, through Safe's CreateCall
///         library), and every privileged role is fixed at construction to the timelock, the Safe
///         or the assembly. No key ever holds a role, even for one transaction.
///
///         Environment:
///           COMMITTEE        comma-separated committee addresses (required)
///           THRESHOLD        committee letters needed to pass a decision (default 2)
///           SAFE             an existing Safe to deploy from; the broadcaster must be an owner and
///                            the threshold 1. If unset, a new 1-of-1 Safe is created.
///           TIMELOCK_DELAY   seconds (default 1 day)
///           VETO_WINDOW      seconds (default 1 day)
///           ATTEST_PERIOD    seconds between equipment checks (default 30 days)
///           CLAIM_WINDOW     seconds members have to claim a period's units (default 7 days)
///           BOND_BPS         custodian's bond, in basis points of the asset's cost (default 1000)
///           USDT             overrides the Sepolia default (required on other chains)
contract Deploy is Script {
    struct Plan {
        address safe;
        address timelock;
        address partnershipImpl;
        address workshopImpl;
        address assemblyImpl;
        address partnership;
        address workshop;
        address assemblyProxy;
    }

    function run() external {
        address owner = msg.sender;
        bytes32 voiceProg = sha256(vm.readFileBinary("souspli/societas-voice.html"));
        bytes32 attestProg = sha256(vm.readFileBinary("souspli/works-attest.html"));
        address usdt = vm.envOr("USDT", block.chainid == SepoliaAddresses.CHAIN_ID ? SepoliaAddresses.USDT : address(0));
        require(usdt != address(0), "USDT not set");

        vm.startBroadcast();

        Plan memory p;
        p.safe = vm.envOr("SAFE", address(0));
        if (p.safe == address(0)) p.safe = _createSafe(owner);

        // Contracts created by the Safe get addresses from its own creation nonce, so the whole
        // set is known in advance and each can be handed the others at construction.
        uint64 n = vm.getNonce(p.safe);
        p.timelock = vm.computeCreateAddress(p.safe, n);
        p.partnershipImpl = vm.computeCreateAddress(p.safe, n + 1);
        p.workshopImpl = vm.computeCreateAddress(p.safe, n + 2);
        p.assemblyImpl = vm.computeCreateAddress(p.safe, n + 3);
        p.partnership = vm.computeCreateAddress(p.safe, n + 4);
        p.workshop = vm.computeCreateAddress(p.safe, n + 5);
        p.assemblyProxy = vm.computeCreateAddress(p.safe, n + 6);

        address[] memory safeOnly = new address[](1);
        safeOnly[0] = p.safe;

        // Four Safe transactions, to stay under the per-transaction gas cap.
        _create2(
            p.safe,
            owner,
            abi.encodePacked(
                type(SocietyTimelock).creationCode,
                abi.encode(vm.envOr("TIMELOCK_DELAY", uint256(1 days)), safeOnly, safeOnly, p.assemblyProxy)
            ),
            type(Partnership).creationCode
        );
        _create2(p.safe, owner, type(Workshop).creationCode, type(Assembly).creationCode);

        // Each proxy is created with its initialisation, so it never exists uninitialised.
        _create2(p.safe, owner, _partnershipProxy(p, usdt), _workshopProxy(p, usdt, attestProg));
        _create2(p.safe, owner, _assemblyProxy(p, voiceProg), "");

        vm.stopBroadcast();

        require(p.timelock.code.length != 0 && p.assemblyImpl.code.length != 0, "creation failed");
        require(
            p.partnership.code.length != 0 && p.workshop.code.length != 0 && p.assemblyProxy.code.length != 0,
            "proxy creation failed"
        );
        _save(p, usdt, voiceProg, attestProg);
    }

    function _partnershipProxy(Plan memory p, address usdt) internal pure returns (bytes memory) {
        Partnership.Init memory init = Partnership.Init({
            admin: p.timelock,
            pauser: p.safe,
            usdt: usdt,
            assemblyAddr: p.assemblyProxy,
            workshop: p.workshop,
            verifier: address(0),
            maxMembers: 200,
            forfeitGrace: 14 days
        });
        return abi.encodePacked(
            type(TransparentUpgradeableProxy).creationCode,
            abi.encode(p.partnershipImpl, p.timelock, abi.encodeCall(Partnership.initialize, (init)))
        );
    }

    function _workshopProxy(Plan memory p, address usdt, bytes32 attestProg) internal view returns (bytes memory) {
        bytes32[] memory programs = new bytes32[](1);
        programs[0] = attestProg;
        Workshop.Init memory init = Workshop.Init({
            admin: p.timelock,
            pauser: p.safe,
            usdt: usdt,
            partnership: p.partnership,
            assemblyAddr: p.assemblyProxy,
            bondBps: uint16(vm.envOr("BOND_BPS", uint256(1000))),
            attestPeriod: uint32(vm.envOr("ATTEST_PERIOD", uint256(30 days))),
            attestQuorum: 2,
            claimWindow: uint32(vm.envOr("CLAIM_WINDOW", uint256(7 days))),
            programs: programs
        });
        return abi.encodePacked(
            type(TransparentUpgradeableProxy).creationCode,
            abi.encode(p.workshopImpl, p.timelock, abi.encodeCall(Workshop.initialize, (init)))
        );
    }

    function _assemblyProxy(Plan memory p, bytes32 voiceProg) internal view returns (bytes memory) {
        bytes32[] memory programs = new bytes32[](1);
        programs[0] = voiceProg;
        Assembly.Init memory init = Assembly.Init({
            admin: p.timelock,
            timelock: p.timelock,
            partnership: p.partnership,
            workshop: p.workshop,
            committee: vm.envAddress("COMMITTEE", ","),
            threshold: uint32(vm.envOr("THRESHOLD", uint256(2))),
            vetoWindow: uint32(vm.envOr("VETO_WINDOW", uint256(1 days))),
            vetoBps: 2000,
            vetoMin: 2,
            programs: programs
        });
        return abi.encodePacked(
            type(TransparentUpgradeableProxy).creationCode,
            abi.encode(p.assemblyImpl, p.timelock, abi.encodeCall(Assembly.initialize, (init)))
        );
    }

    function _createSafe(address owner) internal returns (address safe) {
        address[] memory owners = new address[](1);
        owners[0] = owner;
        bytes memory setup = abi.encodeCall(
            ISafe.setup, (owners, 1, address(0), "", SafeAddresses.FALLBACK_HANDLER, address(0), 0, payable(address(0)))
        );
        safe = ISafeProxyFactory(SafeAddresses.PROXY_FACTORY)
            .createProxyWithNonce(
                SafeAddresses.SINGLETON_L2, setup, uint256(keccak256(abi.encode("societas", block.timestamp)))
            );
        console.log("Safe created", safe);
    }

    /// @dev One Safe transaction: MultiSend (delegatecall) of one or two CreateCall.performCreate
    ///      (delegatecall). Pass an empty second init code to create just one contract.
    function _create2(address safe, address owner, bytes memory initCodeA, bytes memory initCodeB) internal {
        bytes memory batch = _createTx(initCodeA);
        if (initCodeB.length != 0) batch = abi.encodePacked(batch, _createTx(initCodeB));
        // A Safe owner who sends the transaction approves it by doing so: r = owner, v = 1.
        bytes memory approval = abi.encodePacked(uint256(uint160(owner)), bytes32(0), uint8(1));
        bool ok = ISafe(safe)
            .execTransaction(
                SafeAddresses.MULTI_SEND,
                0,
                abi.encodeCall(IMultiSend.multiSend, (batch)),
                1,
                0,
                0,
                0,
                address(0),
                payable(address(0)),
                approval
            );
        require(ok, "Safe transaction failed");
    }

    function _createTx(bytes memory initCode) internal pure returns (bytes memory) {
        bytes memory data = abi.encodeCall(ICreateCall.performCreate, (0, initCode));
        return abi.encodePacked(uint8(1), SafeAddresses.CREATE_CALL, uint256(0), data.length, data);
    }

    function _save(Plan memory p, address usdt, bytes32 voiceProg, bytes32 attestProg) internal {
        string memory k = "deployment";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "safe", p.safe);
        vm.serializeAddress(k, "timelock", p.timelock);
        vm.serializeAddress(k, "partnership", p.partnership);
        vm.serializeAddress(k, "partnershipImplementation", p.partnershipImpl);
        vm.serializeAddress(k, "partnershipProxyAdmin", _admin(p.partnership));
        vm.serializeAddress(k, "workshop", p.workshop);
        vm.serializeAddress(k, "workshopImplementation", p.workshopImpl);
        vm.serializeAddress(k, "workshopProxyAdmin", _admin(p.workshop));
        vm.serializeAddress(k, "assembly", p.assemblyProxy);
        vm.serializeAddress(k, "assemblyImplementation", p.assemblyImpl);
        vm.serializeAddress(k, "assemblyProxyAdmin", _admin(p.assemblyProxy));
        vm.serializeAddress(k, "usdt", usdt);
        vm.serializeBytes32(k, "societasVoiceProgram", voiceProg);
        string memory json = vm.serializeBytes32(k, "worksAttestProgram", attestProg);
        string memory path = string.concat("deployments/societas-", vm.toString(block.chainid), ".json");
        vm.writeJson(json, path);
        console.log("Saved", path);
    }

    function _admin(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.ADMIN_SLOT))));
    }
}
