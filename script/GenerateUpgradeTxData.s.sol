// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

/// @title GenerateUpgradeTxData
/// @notice Prints the two transactions the admin Safe sends to the timelock to upgrade a proxy:
///         schedule now, execute after the delay. Nothing is broadcast.
///         Environment: TARGET = partnership | workshop | assembly, NEW_IMPLEMENTATION = address, SALT (optional).
contract GenerateUpgradeTxData is Script {
    function run() external view {
        string memory json = vm.readFile(string.concat("deployments/societas-", vm.toString(block.chainid), ".json"));
        string memory target = vm.envString("TARGET");
        address proxy = vm.parseJsonAddress(json, string.concat(".", target));
        address proxyAdmin = vm.parseJsonAddress(json, string.concat(".", target, "ProxyAdmin"));
        address timelock = vm.parseJsonAddress(json, ".timelock");
        address implementation = vm.envAddress("NEW_IMPLEMENTATION");
        bytes32 salt = vm.envOr("SALT", bytes32(0));
        require(implementation.code.length != 0, "new implementation has no code");

        bytes memory upgrade =
            abi.encodeCall(ProxyAdmin.upgradeAndCall, (ITransparentUpgradeableProxy(proxy), implementation, ""));
        uint256 delay = TimelockController(payable(timelock)).getMinDelay();

        console.log("Send both from the admin Safe", vm.parseJsonAddress(json, ".safe"));
        console.log("to the timelock", timelock);
        console.log("1. schedule (now):");
        console.logBytes(abi.encodeCall(TimelockController.schedule, (proxyAdmin, 0, upgrade, bytes32(0), salt, delay)));
        console.log("2. execute (after the delay, seconds):", delay);
        console.logBytes(abi.encodeCall(TimelockController.execute, (proxyAdmin, 0, upgrade, bytes32(0), salt)));
        console.log("Operation id, which members can veto through the assembly:");
        console.logBytes32(
            TimelockController(payable(timelock)).hashOperation(proxyAdmin, 0, upgrade, bytes32(0), salt)
        );
    }
}
