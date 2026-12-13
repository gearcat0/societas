// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

/// @notice What the Assembly and the Workshop need from the Partnership.
interface IPartnership {
    function isActive(address who) external view returns (bool);
    function sharesOf(address who) external view returns (uint256);
    function totalShares() external view returns (uint256);
    function pastShares(address who, uint256 blockNumber) external view returns (uint256);
    function pastTotalShares(uint256 blockNumber) external view returns (uint256);
    function inArrears(address who) external view returns (bool);
    function woundUp() external view returns (bool);

    // Assembly
    function admit(address who, bytes calldata proof) external;
    function expel(address who) external;
    function openRound(uint256 target, uint256 sharePrice, uint64 deadline, bytes32 purposeLetter) external;
    function assess(uint256 perShare, uint64 dueBy) external;
    function windUp() external;

    // Workshop
    function releaseCapital(address to, uint256 amount) external;
    function setShareLock(address who, bool locked) external;
    function addCapital(uint256 amount) external;
    function distribute(uint256 amount) external;
}

/// @notice What the Assembly and the Partnership need from the Workshop.
interface IWorkshop {
    function setOperator(address operator) external;
    function purchase(address buyer, uint256 amount, bytes32 descriptionLetter) external returns (uint256 assetId);
    function payExpense(uint256 expenseId) external;
    function moveCustody(uint256 assetId, address to) external;
    function settleBond(uint256 assetId, address holder, uint256 slash) external;
    function topUp(uint256 amount) external;
}

/// @notice Optional eligibility check at admission (for example a passport rule). Returns a
///         nullifier: one value per person, which the Partnership refuses to see twice.
interface IEligibilityVerifier {
    function check(address member, bytes calldata proof) external returns (bytes32 nullifier);
}

interface ITimelock {
    function cancel(bytes32 id) external;
}
