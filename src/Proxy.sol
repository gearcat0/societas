// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

// Pulled in so the proxy and its admin are compiled and available to scripts and tests.
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
