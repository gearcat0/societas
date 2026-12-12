// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {Partnership} from "../../src/Partnership.sol";
import {Workshop} from "../../src/Workshop.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

contract PartnershipV2 is Partnership {
    function version() external pure returns (uint256) {
        return 2;
    }
}

contract UpgradeTest is Base {
    ProxyAdmin internal proxyAdmin;

    function setUp() public override {
        super.setUp();
        _founded();
        proxyAdmin = ProxyAdmin(address(uint160(uint256(vm.load(address(partnership), ERC1967Utils.ADMIN_SLOT)))));
    }

    function test_proxyAdminIsOwnedByTimelock_andNobodyAdministersTheTimelock() public view {
        assertEq(proxyAdmin.owner(), address(timelock));
        assertFalse(timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), safe));
        assertFalse(timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), address(this)));
        assertTrue(timelock.hasRole(timelock.PROPOSER_ROLE(), safe));
        assertTrue(timelock.hasRole(timelock.EXECUTOR_ROLE(), safe));
        assertTrue(timelock.hasRole(timelock.CANCELLER_ROLE(), address(assembly_)));
        assertFalse(partnership.hasRole(partnership.DEFAULT_ADMIN_ROLE(), safe));
        assertTrue(partnership.hasRole(partnership.DEFAULT_ADMIN_ROLE(), address(timelock)));
        assertTrue(workshop.hasRole(workshop.DEFAULT_ADMIN_ROLE(), address(timelock)));
        assertTrue(assembly_.hasRole(assembly_.DEFAULT_ADMIN_ROLE(), address(timelock)));
        assertTrue(partnership.hasRole(partnership.PAUSER_ROLE(), safe));
        assertTrue(workshop.hasRole(workshop.PAUSER_ROLE(), safe));
    }

    function test_upgrade_onlyThroughTimelockAfterDelay_stateSurvives() public {
        address v2 = address(new PartnershipV2());
        bytes memory call =
            abi.encodeCall(ProxyAdmin.upgradeAndCall, (ITransparentUpgradeableProxy(address(partnership)), v2, ""));

        vm.prank(safe);
        vm.expectRevert();
        proxyAdmin.upgradeAndCall(ITransparentUpgradeableProxy(address(partnership)), v2, "");

        vm.startPrank(safe);
        timelock.schedule(address(proxyAdmin), 0, call, bytes32(0), bytes32(0), TIMELOCK_DELAY);
        vm.expectRevert();
        timelock.execute(address(proxyAdmin), 0, call, bytes32(0), bytes32(0));
        skip(TIMELOCK_DELAY);
        timelock.execute(address(proxyAdmin), 0, call, bytes32(0), bytes32(0));
        vm.stopPrank();

        assertEq(PartnershipV2(address(partnership)).version(), 2);
        assertEq(partnership.totalShares(), 30);
        assertEq(partnership.sharesOf(alice), 15);
    }

    function test_implementationCannotBeInitialized() public {
        Partnership impl = new Partnership();
        Partnership.Init memory init;
        vm.expectRevert();
        impl.initialize(init);
        Workshop wimpl = new Workshop();
        Workshop.Init memory winit;
        vm.expectRevert();
        wimpl.initialize(winit);
    }
}
