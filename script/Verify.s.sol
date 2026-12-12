// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {Partnership} from "../src/Partnership.sol";
import {Workshop} from "../src/Workshop.sol";
import {Assembly} from "../src/Assembly.sol";
import {SocietyTimelock} from "../src/SocietyTimelock.sol";
import {ISafe} from "./Addresses.sol";

/// @title Verify
/// @notice Checks a live deployment against deployments/societas-<chainid>.json: who controls
///         what, and that nothing is controlled by a plain key. Reverts on the first failure.
///         Set DEPLOYER to the key that broadcast the deployment to check it holds nothing.
contract Verify is Script {
    function run() external view {
        string memory json = vm.readFile(string.concat("deployments/societas-", vm.toString(block.chainid), ".json"));
        address safe = vm.parseJsonAddress(json, ".safe");
        SocietyTimelock timelock = SocietyTimelock(payable(vm.parseJsonAddress(json, ".timelock")));
        Partnership partnership = Partnership(vm.parseJsonAddress(json, ".partnership"));
        Workshop workshop = Workshop(vm.parseJsonAddress(json, ".workshop"));
        Assembly assembly_ = Assembly(vm.parseJsonAddress(json, ".assembly"));

        _check(safe.code.length != 0, "admin is a contract (Safe)");
        console.log("  Safe threshold", ISafe(safe).getThreshold(), "of", ISafe(safe).getOwners().length);

        // Proxies: implementation as recorded, admin owned by the timelock.
        _proxy(json, address(partnership), "partnership", address(timelock));
        _proxy(json, address(workshop), "workshop", address(timelock));
        _proxy(json, address(assembly_), "assembly", address(timelock));

        // Timelock: Safe proposes and executes, assembly cancels, nobody administers.
        _check(timelock.hasRole(timelock.PROPOSER_ROLE(), safe), "timelock proposer is the Safe");
        _check(timelock.hasRole(timelock.EXECUTOR_ROLE(), safe), "timelock executor is the Safe");
        _check(timelock.hasRole(timelock.CANCELLER_ROLE(), address(assembly_)), "assembly can cancel (member veto)");
        _check(!timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), safe), "Safe does not administer the timelock");
        _check(timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), address(timelock)), "timelock administers itself only");
        _check(timelock.getMinDelay() > 0, "timelock has a delay");
        console.log("  timelock delay (s)", timelock.getMinDelay());

        _partnership(json, partnership, workshop, assembly_, timelock, safe);
        _workshop(json, partnership, workshop, assembly_, timelock, safe);
        _assembly(json, partnership, workshop, assembly_, timelock);
        _deployer(partnership, workshop, assembly_, timelock);
        console.log("All checks passed.");
    }

    function _partnership(
        string memory json,
        Partnership partnership,
        Workshop workshop,
        Assembly assembly_,
        SocietyTimelock timelock,
        address safe
    ) internal view {
        _check(partnership.hasRole(partnership.DEFAULT_ADMIN_ROLE(), address(timelock)), "partnership admin: timelock");
        _check(!partnership.hasRole(partnership.DEFAULT_ADMIN_ROLE(), safe), "Safe is not partnership admin directly");
        _check(partnership.hasRole(partnership.PAUSER_ROLE(), safe), "Safe may pause the partnership");
        (address usdt, address assemblyAddr, address workshopAddr,,,,) = partnership.config();
        _check(usdt == vm.parseJsonAddress(json, ".usdt"), "partnership USDT as recorded");
        _check(assemblyAddr == address(assembly_), "partnership listens to the assembly");
        _check(workshopAddr == address(workshop), "partnership pays the recorded workshop");
        _check(!partnership.paused(), "partnership is not paused");
    }

    function _workshop(
        string memory json,
        Partnership partnership,
        Workshop workshop,
        Assembly assembly_,
        SocietyTimelock timelock,
        address safe
    ) internal view {
        _check(workshop.hasRole(workshop.DEFAULT_ADMIN_ROLE(), address(timelock)), "workshop admin is the timelock");
        _check(!workshop.hasRole(workshop.DEFAULT_ADMIN_ROLE(), safe), "Safe is not workshop admin directly");
        _check(workshop.hasRole(workshop.PAUSER_ROLE(), safe), "Safe may pause the workshop");
        (address usdt, address partnershipAddr, address assemblyAddr,, uint16 bondBps, uint32 attestPeriod,,) =
            workshop.config();
        _check(usdt == vm.parseJsonAddress(json, ".usdt"), "workshop USDT as recorded");
        _check(partnershipAddr == address(partnership), "workshop belongs to the recorded partnership");
        _check(assemblyAddr == address(assembly_), "workshop listens to the assembly");
        _check(!workshop.paused(), "workshop is not paused");
        bytes32 prog = vm.parseJsonBytes32(json, ".worksAttestProgram");
        _check(workshop.isProgram(prog), "works-attest program is allowed");
        _check(sha256(vm.readFileBinary("souspli/works-attest.html")) == prog, "it is souspli/works-attest.html");
        console.log("  custodian bond (bps of cost)", bondBps);
        console.log("  attestation period (s)", attestPeriod);
    }

    function _assembly(
        string memory json,
        Partnership partnership,
        Workshop workshop,
        Assembly assembly_,
        SocietyTimelock timelock
    ) internal view {
        _check(assembly_.hasRole(assembly_.DEFAULT_ADMIN_ROLE(), address(timelock)), "assembly admin is the timelock");
        (address p, address w, address tl, uint32 vetoWindow,,) = assembly_.config();
        _check(p == address(partnership) && w == address(workshop), "assembly points at partnership and workshop");
        _check(tl == address(timelock), "assembly points at the timelock");
        bytes32 prog = vm.parseJsonBytes32(json, ".societasVoiceProgram");
        _check(assembly_.isProgram(prog), "societas-voice program is allowed");
        _check(sha256(vm.readFileBinary("souspli/societas-voice.html")) == prog, "it is souspli/societas-voice.html");
        console.log("  veto window (s)", vetoWindow);
    }

    function _deployer(Partnership partnership, Workshop workshop, Assembly assembly_, SocietyTimelock timelock)
        internal
        view
    {
        address deployer = vm.envOr("DEPLOYER", address(0));
        if (deployer == address(0)) return;
        _check(!partnership.hasRole(partnership.DEFAULT_ADMIN_ROLE(), deployer), "deployer key: no partnership admin");
        _check(!partnership.hasRole(partnership.PAUSER_ROLE(), deployer), "deployer key: no partnership pauser");
        _check(!workshop.hasRole(workshop.DEFAULT_ADMIN_ROLE(), deployer), "deployer key: no workshop admin");
        _check(!workshop.hasRole(workshop.PAUSER_ROLE(), deployer), "deployer key: no workshop pauser");
        _check(!assembly_.hasRole(assembly_.DEFAULT_ADMIN_ROLE(), deployer), "deployer key: no assembly admin");
        _check(!timelock.hasRole(timelock.PROPOSER_ROLE(), deployer), "deployer key: no timelock proposer");
        _check(!timelock.hasRole(timelock.EXECUTOR_ROLE(), deployer), "deployer key: no timelock executor");
        _check(!timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), deployer), "deployer key: no timelock admin");
    }

    function _proxy(string memory json, address proxy, string memory name, address timelock) internal view {
        address impl = address(uint160(uint256(vm.load(proxy, ERC1967Utils.IMPLEMENTATION_SLOT))));
        address admin = address(uint160(uint256(vm.load(proxy, ERC1967Utils.ADMIN_SLOT))));
        _check(
            impl == vm.parseJsonAddress(json, string.concat(".", name, "Implementation")),
            string.concat(name, " implementation as recorded")
        );
        _check(
            admin == vm.parseJsonAddress(json, string.concat(".", name, "ProxyAdmin")),
            string.concat(name, " proxy admin as recorded")
        );
        _check(Ownable(admin).owner() == timelock, string.concat(name, " proxy admin is owned by the timelock"));
    }

    function _check(bool ok, string memory what) internal pure {
        require(ok, string.concat("FAILED: ", what));
        console.log("  ok", what);
    }
}
