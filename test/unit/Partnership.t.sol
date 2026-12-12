// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {Partnership} from "../../src/Partnership.sol";
import {Assembly} from "../../src/Assembly.sol";

contract PartnershipTest is Base {
    function test_admission_isByDecisionOnly() public {
        vm.expectRevert(Partnership.NotAssembly.selector);
        partnership.admit(alice, "");
        _admit(alice);
        assertTrue(partnership.isActive(alice));
        (,,,, uint32 count,,) = partnership.config();
        assertEq(count, 1);
    }

    function test_round_met_issuesSharesAndCapital() public {
        _founded();
        assertEq(partnership.sharesOf(alice), 15);
        assertEq(partnership.sharesOf(bob), 10);
        assertEq(partnership.sharesOf(carol), 5);
        assertEq(partnership.totalShares(), 30);
        (uint256 escrow, uint256 capital,,, uint256 par) = partnership.totals();
        assertEq(escrow, 0);
        assertEq(capital, 3000e6);
        assertEq(par, PRICE);
        (,,,, Partnership.RoundState state,) = partnership.round(1);
        assertEq(uint8(state), uint8(Partnership.RoundState.Funded));
        _assertBooks();
    }

    function test_round_noSharesUntilTargetMet() public {
        _admit(alice);
        _admit(bob);
        _openRound(3000e6);
        _subscribe(alice, 15);
        assertEq(partnership.sharesOf(alice), 0);
        (uint256 escrow, uint256 capital,,,) = partnership.totals();
        assertEq(escrow, 1500e6);
        assertEq(capital, 0);
        _assertBooks();
    }

    function test_round_cannotOversubscribe() public {
        _admit(alice);
        _openRound(3000e6);
        vm.prank(alice);
        vm.expectRevert(Partnership.BadParams.selector);
        partnership.subscribe(31);
    }

    function test_round_onlyMembersSubscribe() public {
        _admit(alice);
        _openRound(3000e6);
        _fund(dave, 1000e6);
        vm.prank(dave);
        vm.expectRevert(Partnership.NotMember.selector);
        partnership.subscribe(1);
    }

    function test_round_missed_isRefunded() public {
        _admit(alice);
        _admit(bob);
        _openRound(3000e6);
        _subscribe(alice, 15);
        _subscribe(bob, 5);
        uint256 before = usdt.balanceOf(alice);

        vm.prank(alice);
        vm.expectRevert(Partnership.WrongState.selector);
        partnership.refund(1);

        skip(31 days);
        vm.prank(alice);
        partnership.refund(1);
        assertEq(usdt.balanceOf(alice), before + 1500e6);
        vm.prank(alice);
        vm.expectRevert(Partnership.NothingDue.selector);
        partnership.refund(1);
        vm.prank(bob);
        partnership.refund(1);
        assertEq(partnership.totalShares(), 0);
        assertEq(usdt.balanceOf(address(partnership)), 0);
        _assertBooks();
    }

    function test_round_aSecondRoundAddsShares() public {
        _founded();
        _openRound(1000e6);
        _subscribe(carol, 10);
        assertEq(partnership.sharesOf(carol), 15);
        assertEq(partnership.totalShares(), 40);
        _assertBooks();
    }

    function test_shares_transferOnlyBetweenMembers() public {
        _founded();
        vm.prank(alice);
        vm.expectRevert(Partnership.NotMember.selector);
        partnership.transferShares(dave, 1);

        vm.prank(alice);
        partnership.transferShares(carol, 5);
        assertEq(partnership.sharesOf(alice), 10);
        assertEq(partnership.sharesOf(carol), 10);
        assertEq(partnership.totalShares(), 30);
    }

    function test_shares_pastBalancesAreKept() public {
        _founded();
        uint256 before = vm.getBlockNumber();
        vm.roll(before + 5);
        vm.prank(alice);
        partnership.transferShares(carol, 5);
        assertEq(partnership.pastShares(alice, before), 15);
        assertEq(partnership.pastShares(carol, before), 5);
        assertEq(partnership.pastShares(alice, before + 5), 10);
        assertEq(partnership.pastTotalShares(before), 30);
    }

    function test_proceeds_areSplitByShare() public {
        _founded();
        _fund(dave, 300e6);
        vm.prank(dave);
        partnership.payIn(300e6, keyOfMemo());
        assertEq(partnership.creditOf(alice), 150e6);
        assertEq(partnership.creditOf(bob), 100e6);
        assertEq(partnership.creditOf(carol), 50e6);

        uint256 before = usdt.balanceOf(carol);
        vm.prank(carol);
        partnership.collect();
        assertEq(usdt.balanceOf(carol), before + 50e6);
        _assertBooks();
    }

    function test_proceeds_followSharesHeldWhenTheyArrive() public {
        _founded();
        _fund(dave, 600e6);
        vm.prank(dave);
        partnership.payIn(300e6, keyOfMemo());
        vm.prank(alice);
        partnership.transferShares(carol, 10); // alice 5, carol 15
        vm.prank(dave);
        partnership.payIn(300e6, keyOfMemo());
        assertEq(partnership.creditOf(alice), 150e6 + 50e6);
        assertEq(partnership.creditOf(carol), 50e6 + 150e6);
        _assertBooks();
    }

    function test_proceeds_beforeAnySharesBecomeCapital() public {
        _fund(dave, 100e6);
        vm.prank(dave);
        partnership.payIn(100e6, keyOfMemo());
        (, uint256 capital,,,) = partnership.totals();
        assertEq(capital, 100e6);
    }

    function test_assessment_isOwedByShareAndFeedsTheOperatingFund() public {
        _founded();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(2e6), uint64(block.timestamp + 7 days)));
        assertEq(partnership.outstanding(alice), 30e6);
        assertEq(partnership.outstanding(bob), 20e6);
        assertEq(partnership.outstanding(carol), 10e6);
        assertFalse(partnership.inArrears(alice));

        vm.prank(alice);
        partnership.payAssessments();
        assertEq(partnership.outstanding(alice), 0);
        (uint256 fund,,,) = workshop.totals();
        assertEq(fund, 30e6);

        skip(8 days);
        assertTrue(partnership.inArrears(bob));
        assertFalse(partnership.inArrears(alice));
        _assertBooks();
    }

    function test_assessment_followsSharesAtTheTimeItWasLevied() public {
        _founded();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(2e6), uint64(block.timestamp + 7 days)));
        vm.prank(alice);
        partnership.payAssessments();
        vm.prank(alice);
        partnership.transferShares(carol, 5);
        assertEq(partnership.outstanding(carol), 10e6);
    }

    function test_assessment_blocksShareTransferUntilPaid() public {
        _founded();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(2e6), uint64(block.timestamp + 7 days)));
        vm.prank(alice);
        vm.expectRevert(Partnership.InArrears.selector);
        partnership.transferShares(carol, 1);
    }

    function test_assessment_isTakenOutOfProceedsOnCollect() public {
        _founded();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(2e6), uint64(block.timestamp + 7 days)));
        _fund(dave, 300e6);
        vm.prank(dave);
        partnership.payIn(300e6, keyOfMemo());

        uint256 before = usdt.balanceOf(carol);
        vm.prank(carol);
        partnership.collect(); // 50 of proceeds less 10 assessed
        assertEq(usdt.balanceOf(carol), before + 40e6);
        assertEq(partnership.outstanding(carol), 0);
        (uint256 fund,,,) = workshop.totals();
        assertEq(fund, 10e6);
        _assertBooks();
    }

    function test_assessment_collectRevertsWhenProceedsDoNotCoverIt() public {
        _founded();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(2e6), uint64(block.timestamp + 7 days)));
        vm.prank(carol);
        vm.expectRevert(Partnership.InArrears.selector);
        partnership.collect();
    }

    function test_forfeit_cancelsSharesAtParAfterTheGracePeriod() public {
        _founded();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(30e6), uint64(block.timestamp + 7 days)));
        // Carol owes 150: two shares at par 100 cover it.
        vm.expectRevert(Partnership.TooEarly.selector);
        partnership.forfeit(carol);
        skip(7 days + FORFEIT_GRACE + 1);
        partnership.forfeit(carol);
        assertEq(partnership.sharesOf(carol), 3);
        assertEq(partnership.totalShares(), 28);
        assertEq(partnership.outstanding(carol), 0);
    }

    function test_expelled_keepsSharesAndProceeds() public {
        _founded();
        _decide(Assembly.Kind.Expel, abi.encode(carol));
        assertFalse(partnership.isActive(carol));
        assertEq(partnership.sharesOf(carol), 5);
        _fund(dave, 300e6);
        vm.prank(dave);
        partnership.payIn(300e6, keyOfMemo());
        assertEq(partnership.creditOf(carol), 50e6);
    }

    function test_windUp_splitsRemainingCapitalAndStopsRounds() public {
        _founded();
        _decide(Assembly.Kind.WindUp, "");
        assertTrue(partnership.woundUp());
        assertEq(partnership.creditOf(alice), 1500e6);
        assertEq(partnership.creditOf(bob), 1000e6);
        assertEq(partnership.creditOf(carol), 500e6);

        bytes32 id = _propose(
            Assembly.Kind.OpenRound, abi.encode(uint256(1000e6), PRICE, uint64(block.timestamp + 1 days), bytes32(0))
        );
        _voice(id, alice, Assembly.Stance.For);
        _voiceReverts(abi.encodeWithSelector(Partnership.WrongState.selector), id, bob, Assembly.Stance.For);
        _assertBooks();
    }

    function test_pause_bySafe_unpauseOnlyByTimelock() public {
        _admit(alice);
        _openRound(3000e6);
        vm.prank(safe);
        partnership.pause();
        vm.prank(alice);
        vm.expectRevert();
        partnership.subscribe(1);
        vm.prank(safe);
        vm.expectRevert();
        partnership.unpause();
        vm.prank(address(timelock));
        partnership.unpause();
        _subscribe(alice, 1);
    }

    function keyOfMemo() internal pure returns (bytes32) {
        return keccak256("memo letter");
    }
}
