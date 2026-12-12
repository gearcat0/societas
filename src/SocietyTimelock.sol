// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

/// @title SocietyTimelock
/// @notice The delay in front of every administrative action. The admin Safe proposes and
///         executes; the assembly may cancel, which is how the members veto an action.
/// @dev    No account holds the timelock's admin role: its roles can only change through itself.
contract SocietyTimelock is TimelockController {
    constructor(uint256 minDelay, address[] memory proposers, address[] memory executors, address canceller)
        TimelockController(minDelay, proposers, executors, address(0))
    {
        _grantRole(CANCELLER_ROLE, canceller);
    }
}
