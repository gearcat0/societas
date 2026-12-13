// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {Assembly} from "../../src/Assembly.sol";
import {Partnership} from "../../src/Partnership.sol";
import {Workshop} from "../../src/Workshop.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";

/// @notice One test per finding of the December 2026 review. Each failed before its fix.
contract ReviewTest is Base {
    function _four() internal {
        _admit(alice);
        _admit(bob);
        _admit(carol);
        _admit(dave);
    }

    function _fundFour() internal {
        _openRound(3000e6);
        _subscribe(alice, 5);
        _subscribe(bob, 5);
        _subscribe(carol, 10);
        _subscribe(dave, 10);
    }

    function _later(uint256 secs) internal {
        vm.warp(vm.getBlockTimestamp() + secs);
    }

    // SOC-H-01
    function test_decisionOpenedBeforeSharesCannotBeUsedOnceSharesExist() public {
        _four();
        bytes32 stale = _propose(Assembly.Kind.Purchase, abi.encode(alice, 3000e6, keccak256("nothing")));
        _fundFour();
        _voiceReverts(abi.encodeWithSelector(Assembly.StaleSnapshot.selector), stale, alice, Assembly.Stance.For);
        (, uint256 capital,,,) = partnership.totals();
        assertEq(capital, 3000e6);
    }

    // SOC-H-01, COM-L-02
    function test_decisionExpires() public {
        _four();
        _fundFour();
        bytes32 id = _propose(Assembly.Kind.Purchase, abi.encode(alice, 3000e6, keccak256("nothing")));
        _voice(id, alice, Assembly.Stance.For);
        _later(assembly_.DECISION_LIFE() + 1);
        _voiceReverts(abi.encodeWithSelector(Assembly.Expired.selector), id, bob, Assembly.Stance.For);
    }

    function test_passedDecisionExpires() public {
        _four();
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(erin, bytes("")));
        _voice(id, alice, Assembly.Stance.For);
        _voice(id, bob, Assembly.Stance.For);
        _later(assembly_.DECISION_LIFE() + 1);
        vm.expectRevert(Assembly.Expired.selector);
        assembly_.execute(id);
    }

    // SOC-M-01
    function test_noSweepWhilePaused_norUntilAClaimWindowAfter() public {
        uint256 id = _running();
        uint256 period = _declare(id, 60, 1e6, 3e6);
        vm.prank(safe);
        workshop.pause();
        _later(CLAIM_WINDOW + 1);
        vm.expectRevert(PausableUpgradeable.EnforcedPause.selector);
        workshop.sweep(period);
        vm.prank(address(timelock));
        workshop.unpause();
        vm.expectRevert(Workshop.TooEarly.selector);
        workshop.sweep(period);
        vm.prank(alice);
        assertEq(workshop.claimUnits(period), 30);
        _later(CLAIM_WINDOW + 1);
        workshop.sweep(period);
        assertEq(workshop.period(period).released, 30);
    }

    // SOC-M-02
    function test_changingTheAttestPeriodKeepsTheEpoch() public {
        uint256 id = _running();
        uint256 e = workshop.epoch();
        vm.prank(address(timelock));
        workshop.setParams(1000, 1 days, 2, CLAIM_WINDOW);
        assertEq(workshop.epoch(), e);
        assertFalse(workshop.overdue(id));
        _later(1 days);
        assertEq(workshop.epoch(), e + 1);
        vm.prank(address(timelock));
        workshop.setParams(1000, 300 days, 2, CLAIM_WINDOW);
        assertEq(workshop.epoch(), e + 1);
        _later(2 * 300 days);
        assertTrue(workshop.overdue(id));
    }

    function testFuzz_attestPeriodChangeNeverMovesTheEpoch(uint32 a, uint32 b, uint32 wait) public {
        a = uint32(bound(a, 10 minutes, 366 days));
        b = uint32(bound(b, 10 minutes, 366 days));
        _later(bound(wait, 0, 3 * 366 days));
        vm.startPrank(address(timelock));
        workshop.setParams(1000, a, 2, CLAIM_WINDOW);
        uint256 e = workshop.epoch();
        _later(bound(wait, 0, a - 1));
        assertEq(workshop.epoch(), e);
        workshop.setParams(1000, b, 2, CLAIM_WINDOW);
        assertEq(workshop.epoch(), e);
        vm.stopPrank();
    }

    // SOC-M-03, SOC-L-03, SOC-L-04
    function test_flagFollowsTheCustodianItAroseUnder() public {
        uint256 id = _running();
        _later(ATTEST_PERIOD);
        _attest(id, alice, Workshop.Condition.Broken);
        _attest(id, carol, Workshop.Condition.Broken);
        _decide(Assembly.Kind.MoveCustody, abi.encode(id, carol));
        vm.prank(carol);
        workshop.acceptCustody(id);
        assertFalse(workshop.asset(id).flagged);

        // good checks under Carol do not hand Bob's bond back
        _later(ATTEST_PERIOD);
        _attest(id, alice, Workshop.Condition.Ok);
        _attest(id, bob, Workshop.Condition.Ok);
        assertEq(workshop.bondOf(id, bob), 200e6);

        // Carol cannot be slashed for Bob's flag
        vm.prank(address(assembly_));
        vm.expectRevert(Workshop.WrongState.selector);
        workshop.settleBond(id, carol, 1);

        // Bob can
        vm.prank(address(assembly_));
        workshop.settleBond(id, bob, 150e6);
        assertEq(workshop.bondOf(id, bob), 0);
        assertEq(workshop.creditOf(bob), 50e6);
        _assertBooks();
    }

    function test_cleanHandoverStillReturnsTheBond_andIsNotSlashable() public {
        uint256 id = _running();
        _decide(Assembly.Kind.MoveCustody, abi.encode(id, carol));
        vm.prank(carol);
        workshop.acceptCustody(id);
        // the successor then misses checks: that is not Bob's fault
        _later(3 * uint256(ATTEST_PERIOD));
        assertTrue(workshop.overdue(id));
        vm.prank(address(assembly_));
        vm.expectRevert(Workshop.WrongState.selector);
        workshop.settleBond(id, bob, 1);
        _attest(id, alice, Workshop.Condition.Ok);
        _attest(id, bob, Workshop.Condition.Ok);
        assertEq(workshop.creditOf(bob), 200e6);
    }

    function test_aDecisionClearsTheFlag() public {
        uint256 id = _running();
        _later(ATTEST_PERIOD);
        _attest(id, alice, Workshop.Condition.Broken);
        _attest(id, carol, Workshop.Condition.Broken);
        vm.prank(address(assembly_));
        workshop.settleBond(id, bob, 0);
        assertFalse(workshop.asset(id).flagged);
        vm.prank(address(assembly_));
        vm.expectRevert(Workshop.WrongState.selector);
        workshop.settleBond(id, bob, 1);
    }

    // SOC-L-01
    function test_buyerStaysLockedUntilEveryPurchaseIsConfirmed() public {
        _founded();
        _decide(Assembly.Kind.Purchase, abi.encode(bob, 1000e6, keccak256("a")));
        _decide(Assembly.Kind.Purchase, abi.encode(bob, 1000e6, keccak256("b")));
        vm.startPrank(bob);
        workshop.recordPurchase(1, keccak256("r"));
        workshop.recordPurchase(2, keccak256("r"));
        vm.stopPrank();
        _attest(1, alice, Workshop.Condition.Ok);
        _attest(1, carol, Workshop.Condition.Ok);
        assertTrue(partnership.shareLocked(bob));
        _attest(2, alice, Workshop.Condition.Ok);
        _attest(2, carol, Workshop.Condition.Ok);
        assertFalse(partnership.shareLocked(bob));
    }

    // SOC-L-02
    function test_forfeitTakesOnlyWhatIsPastGrace() public {
        _founded();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(1e6), uint64(vm.getBlockTimestamp() + 1 days)));
        _decide(Assembly.Kind.Assess, abi.encode(uint256(50e6), uint64(vm.getBlockTimestamp() + 300 days)));
        _later(1 days + FORFEIT_GRACE + 1);
        partnership.forfeit(carol); // owes 5 on the first, 250 on the second, which is not yet due
        assertEq(partnership.sharesOf(carol), 4);
        assertEq(partnership.outstanding(carol), 250e6);
        vm.expectRevert(Partnership.TooEarly.selector);
        partnership.forfeit(carol);
    }

    // SOC-L-05
    function test_slashAfterWindUpIsDistributed() public {
        uint256 id = _running();
        _later(3 * uint256(ATTEST_PERIOD));
        _decide(Assembly.Kind.WindUp, "");
        vm.prank(address(assembly_));
        workshop.settleBond(id, bob, 200e6);
        (, uint256 capital,,,) = partnership.totals();
        assertEq(capital, 0);
        _assertBooks();
    }

    // SOC-L-06
    function testFuzz_vetoRulesStayWithinBounds(uint32 window, uint16 bps, uint16 min) public {
        bool ok = window >= 5 minutes && window <= 30 days && bps != 0 && bps <= 5000 && min != 0 && min <= 10;
        vm.prank(address(timelock));
        if (!ok) vm.expectRevert(Assembly.BadParams.selector);
        assembly_.setVetoRules(window, bps, min);
    }

    function testFuzz_workshopParamsStayWithinBounds(uint16 bond, uint32 period, uint16 quorum, uint32 window) public {
        bool ok = bond <= 10_000 && quorum != 0 && quorum <= 10 && period >= 10 minutes && period <= 366 days
            && window >= 5 minutes && window <= 90 days;
        vm.prank(address(timelock));
        if (!ok) vm.expectRevert(Workshop.BadParams.selector);
        workshop.setParams(bond, period, quorum, window);
    }

    function testFuzz_forfeitGraceStaysWithinBounds(uint64 grace) public {
        bool ok = grace >= 1 days && grace <= 365 days;
        vm.prank(address(timelock));
        if (!ok) vm.expectRevert(Partnership.BadParams.selector);
        partnership.setParams(10, grace);
    }

    // SOC-L-07
    function test_aNewMemberStartsPastOldAssessments() public {
        _founded();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(1e6), uint64(vm.getBlockTimestamp() + 1 days)));
        _decide(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        assertEq(partnership.outstanding(dave), 0);
        assertFalse(partnership.inArrears(dave));
    }
}
