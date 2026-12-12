// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {Partnership} from "../../src/Partnership.sol";
import {Workshop} from "../../src/Workshop.sol";
import {Assembly} from "../../src/Assembly.sol";

contract WorkshopTest is Base {
    // ── buying ───────────────────────────────────────────────────────────────

    function test_purchase_releasesCapitalAndLocksTheBuyersShares() public {
        _founded();
        _decide(Assembly.Kind.Purchase, abi.encode(bob, 2000e6, keccak256("the kit")));
        (, uint256 capital,,,) = partnership.totals();
        assertEq(capital, 1000e6);
        assertEq(partnership.creditOf(bob), 2000e6);
        assertTrue(partnership.shareLocked(bob));
        vm.prank(bob);
        vm.expectRevert(Partnership.Locked.selector);
        partnership.transferShares(alice, 1);
        Workshop.Asset memory a = workshop.asset(1);
        assertEq(uint8(a.state), uint8(Workshop.AssetState.Ordered));
        _assertBooks();
    }

    function test_purchase_cannotExceedCapital() public {
        _founded();
        bytes32 id = _propose(Assembly.Kind.Purchase, abi.encode(bob, 3001e6, bytes32(0)));
        _voice(id, alice, Assembly.Stance.For);
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(bob, id, Assembly.Stance.For);
        vm.expectRevert();
        assembly_.submitLetters(id, letters);
    }

    function test_purchase_buyerIsUnlockedWhenTwoOthersAttest() public {
        _founded();
        _decide(Assembly.Kind.Purchase, abi.encode(bob, 2000e6, keccak256("the kit")));
        vm.prank(bob);
        workshop.recordPurchase(1, keccak256("receipt"));

        // The buyer cannot vouch for his own purchase.
        _attestReverts(abi.encodeWithSelector(Workshop.NotEntitled.selector, bob), 1, bob, Workshop.Condition.Ok);
        _attest(1, alice, Workshop.Condition.Ok);
        assertTrue(partnership.shareLocked(bob));
        _attest(1, carol, Workshop.Condition.Ok);
        assertFalse(partnership.shareLocked(bob));
    }

    function test_recordPurchase_onlyTheBuyer() public {
        _founded();
        _decide(Assembly.Kind.Purchase, abi.encode(bob, 2000e6, keccak256("the kit")));
        vm.prank(alice);
        vm.expectRevert(Workshop.WrongState.selector);
        workshop.recordPurchase(1, keccak256("receipt"));
    }

    // ── custody ──────────────────────────────────────────────────────────────

    function test_custody_takesABondOfTenPercent() public {
        uint256 id = _running();
        Workshop.Asset memory a = workshop.asset(id);
        assertEq(a.custodian, bob);
        assertEq(uint8(a.state), uint8(Workshop.AssetState.Held));
        assertEq(workshop.bondOf(id, bob), 200e6);
        (, uint256 bonds,,) = workshop.totals();
        assertEq(bonds, 200e6);
        _assertBooks();
    }

    function test_custody_onlyTheNamedMemberCanAccept() public {
        _founded();
        uint256 id = _bought();
        _decide(Assembly.Kind.MoveCustody, abi.encode(id, bob));
        vm.prank(carol);
        vm.expectRevert(Workshop.WrongState.selector);
        workshop.acceptCustody(id);
    }

    function test_custody_move_returnsTheOldBondOnceTheAssetIsAttestedInNewHands() public {
        uint256 id = _running();
        _decide(Assembly.Kind.MoveCustody, abi.encode(id, carol));
        vm.prank(carol);
        workshop.acceptCustody(id);
        assertEq(workshop.asset(id).custodian, carol);
        assertEq(workshop.bondOf(id, bob), 200e6, "old bond still held");
        assertEq(workshop.creditOf(bob), 0);

        skip(ATTEST_PERIOD); // a fresh epoch, so Alice can attest again
        _attest(id, alice, Workshop.Condition.Ok);
        _attest(id, bob, Workshop.Condition.Ok);
        assertEq(workshop.bondOf(id, bob), 0);
        assertEq(workshop.creditOf(bob), 200e6);
        uint256 before = usdt.balanceOf(bob);
        vm.prank(bob);
        workshop.collect();
        assertEq(usdt.balanceOf(bob), before + 200e6);
        _assertBooks();
    }

    // ── attestations ─────────────────────────────────────────────────────────

    function test_attest_custodianCannotAttest() public {
        uint256 id = _running();
        skip(ATTEST_PERIOD);
        _attestReverts(abi.encodeWithSelector(Workshop.NotEntitled.selector, bob), id, bob, Workshop.Condition.Ok);
    }

    function test_attest_nonMemberCannotAttest() public {
        uint256 id = _running();
        _attestReverts(abi.encodeWithSelector(Workshop.NotEntitled.selector, dave), id, dave, Workshop.Condition.Ok);
    }

    function test_attest_oncePerMemberPerEpoch() public {
        uint256 id = _running();
        skip(ATTEST_PERIOD);
        _attest(id, alice, Workshop.Condition.Ok);
        _attestReverts(
            abi.encodeWithSelector(Workshop.AlreadyAttested.selector, alice), id, alice, Workshop.Condition.Ok
        );
    }

    function test_attest_letterForAnotherEpochIsRefused() public {
        uint256 id = _running();
        Workshop.AttestLetter[] memory letters = new Workshop.AttestLetter[](1);
        letters[0] = _attestLetter(id, alice, Workshop.Condition.Ok);
        skip(ATTEST_PERIOD);
        vm.expectRevert(Workshop.WrongLetter.selector);
        workshop.submitAttestations(id, letters);
    }

    function test_attest_letterCannotBeRelabelled() public {
        uint256 id = _running();
        skip(ATTEST_PERIOD);
        Workshop.AttestLetter[] memory letters = new Workshop.AttestLetter[](1);
        letters[0] = _attestLetter(id, alice, Workshop.Condition.Broken);
        letters[0].condition = Workshop.Condition.Ok;
        vm.expectRevert(Workshop.WrongLetter.selector);
        workshop.submitAttestations(id, letters);
    }

    function test_attest_unknownProgramIsRefused() public {
        uint256 id = _running();
        Workshop.AttestLetter[] memory letters = new Workshop.AttestLetter[](1);
        letters[0] = _attestLetter(id, alice, Workshop.Condition.Ok);
        letters[0].prog = keccak256("other program");
        vm.expectRevert(Workshop.UnknownProgram.selector);
        workshop.submitAttestations(id, letters);
    }

    function test_attest_quorumKeepsTheAssetCurrent_missingACheckMakesItOverdue() public {
        uint256 id = _running();
        assertFalse(workshop.overdue(id));
        skip(ATTEST_PERIOD);
        assertFalse(workshop.overdue(id), "one epoch of grace");
        _attest(id, alice, Workshop.Condition.Ok);
        _attest(id, carol, Workshop.Condition.Ok);
        skip(2 * ATTEST_PERIOD);
        assertTrue(workshop.overdue(id));
    }

    function test_attest_twoBadReportsFlagTheAsset() public {
        uint256 id = _running();
        skip(ATTEST_PERIOD);
        _attest(id, alice, Workshop.Condition.Missing);
        assertFalse(workshop.asset(id).flagged);
        _attest(id, carol, Workshop.Condition.Broken);
        assertTrue(workshop.asset(id).flagged);
    }

    // ── bonds ────────────────────────────────────────────────────────────────

    function test_bond_cannotBeSlashedWhileTheAssetIsInGoodStanding() public {
        uint256 id = _running();
        bytes32 d = _propose(Assembly.Kind.SettleBond, abi.encode(id, bob, uint256(100e6)));
        _voice(d, alice, Assembly.Stance.For);
        _voiceReverts(abi.encodeWithSelector(Workshop.WrongState.selector), d, carol, Assembly.Stance.For);
    }

    function test_bond_slashGoesToCapital_andCustodyMoves() public {
        uint256 id = _running();
        skip(ATTEST_PERIOD);
        _attest(id, alice, Workshop.Condition.Broken);
        _attest(id, carol, Workshop.Condition.Broken);

        (, uint256 capitalBefore,,,) = partnership.totals();
        // Alice and Carol hold 20 of 30 shares: a majority without the custodian.
        bytes32 d = _propose(Assembly.Kind.SettleBond, abi.encode(id, bob, uint256(150e6)));
        _voice(d, alice, Assembly.Stance.For);
        _voice(d, carol, Assembly.Stance.For);
        (, uint256 capitalAfter,,,) = partnership.totals();
        assertEq(capitalAfter, capitalBefore + 150e6);
        assertEq(workshop.bondOf(id, bob), 50e6, "the rest stays while he holds the asset");

        d = _propose(Assembly.Kind.MoveCustody, abi.encode(id, carol));
        _voice(d, alice, Assembly.Stance.For);
        _voice(d, carol, Assembly.Stance.For);
        vm.prank(carol);
        workshop.acceptCustody(id);
        assertFalse(workshop.asset(id).flagged);

        // Out of custody, the rest of Bob's bond can be settled by decision.
        d = _propose(Assembly.Kind.SettleBond, abi.encode(id, bob, uint256(0)));
        _voice(d, alice, Assembly.Stance.For);
        _voice(d, carol, Assembly.Stance.For);
        assertEq(workshop.bondOf(id, bob), 0);
        assertEq(workshop.creditOf(bob), 50e6);
        _assertBooks();
    }

    // ── periods and units ────────────────────────────────────────────────────

    function test_output_onlyTheOperatorDeclares() public {
        uint256 id = _running();
        vm.prank(alice);
        vm.expectRevert(Workshop.NotOperator.selector);
        workshop.declareOutput(id, 60, 1e6, 3e6, bytes32(0));
    }

    function test_output_salePriceMustCoverTheFee() public {
        uint256 id = _running();
        vm.prank(bob);
        vm.expectRevert(Workshop.BadParams.selector);
        workshop.declareOutput(id, 60, 3e6, 1e6, bytes32(0));
    }

    function test_units_areAllottedByShare() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.prank(alice);
        assertEq(workshop.claimUnits(p), 30);
        vm.prank(bob);
        assertEq(workshop.claimUnits(p), 20);
        vm.prank(carol);
        assertEq(workshop.claimUnits(p), 10);
        vm.prank(carol);
        vm.expectRevert(Workshop.WrongState.selector);
        workshop.claimUnits(p);
    }

    function test_units_allotmentUsesSharesBeforeTheDeclaration() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.prank(alice);
        partnership.transferShares(carol, 10);
        vm.prank(carol);
        assertEq(workshop.claimUnits(p), 10, "shares bought after the declaration earn nothing from it");
        vm.prank(alice);
        assertEq(workshop.claimUnits(p), 30);
    }

    function test_units_useCostsTheFeeWhichFeedsTheOperatingFund() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.startPrank(alice);
        workshop.claimUnits(p);
        uint256 before = usdt.balanceOf(alice);
        workshop.use(p, 12);
        vm.stopPrank();
        assertEq(usdt.balanceOf(alice), before - 12e6);
        (uint256 fund,,,) = workshop.totals();
        assertEq(fund, 12e6);
        (uint256 left,,) = workshop.unitsOf(p, alice);
        assertEq(left, 18);
        vm.prank(alice);
        vm.expectRevert();
        workshop.use(p, 19);
        _assertBooks();
    }

    function test_units_canBePassedOn() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.startPrank(alice);
        workshop.claimUnits(p);
        workshop.transferUnits(p, dave, 6);
        vm.stopPrank();
        _fund(dave, 100e6);
        vm.prank(dave);
        workshop.use(p, 6);
        (uint256 fund,,,) = workshop.totals();
        assertEq(fund, 6e6);
    }

    function test_units_membersInArrearsCannotClaim() public {
        uint256 id = _running();
        _decide(Assembly.Kind.Assess, abi.encode(uint256(1e6), uint64(block.timestamp + 1 days)));
        skip(2 days);
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.prank(carol);
        vm.expectRevert(Workshop.InArrears.selector);
        workshop.claimUnits(p);
        vm.startPrank(carol);
        partnership.payAssessments();
        assertEq(workshop.claimUnits(p), 10);
        vm.stopPrank();
    }

    function test_sale_moneyGoesToThoseWhoReleased_feeToTheFund() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.startPrank(alice);
        workshop.claimUnits(p);
        workshop.release(p, 10);
        vm.stopPrank();
        vm.startPrank(carol);
        workshop.claimUnits(p);
        workshop.release(p, 10);
        vm.stopPrank();

        _fund(dave, 100e6);
        vm.prank(dave);
        workshop.buy(p, 10); // pays 30: 10 to the fund, 20 shared by Alice and Carol
        (uint256 fund,, uint256 unsettled,) = workshop.totals();
        assertEq(fund, 10e6);
        assertEq(unsettled, 20e6);

        workshop.settleSale(p, alice);
        workshop.settleSale(p, carol);
        assertEq(workshop.creditOf(alice), 10e6);
        assertEq(workshop.creditOf(carol), 10e6);

        // The buyer's units are prepaid.
        (, uint256 bought,) = workshop.unitsOf(p, dave);
        assertEq(bought, 10);
        uint256 before = usdt.balanceOf(dave);
        vm.prank(dave);
        workshop.redeem(p, 10);
        assertEq(usdt.balanceOf(dave), before);
        _assertBooks();
    }

    function test_sale_cannotBuyMoreThanIsReleased() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.startPrank(alice);
        workshop.claimUnits(p);
        workshop.release(p, 5);
        vm.stopPrank();
        _fund(dave, 100e6);
        vm.prank(dave);
        vm.expectRevert(Workshop.BadParams.selector);
        workshop.buy(p, 6);
    }

    function test_sale_laterReleasersShareOnlyLaterSales() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        _fund(dave, 100e6);
        vm.startPrank(alice);
        workshop.claimUnits(p);
        workshop.release(p, 10);
        vm.stopPrank();
        vm.prank(dave);
        workshop.buy(p, 5); // 10 net, all Alice's
        vm.startPrank(carol);
        workshop.claimUnits(p);
        workshop.release(p, 10);
        vm.stopPrank();
        vm.prank(dave);
        workshop.buy(p, 5); // 10 net, shared 10:10
        workshop.settleSale(p, alice);
        workshop.settleSale(p, carol);
        assertEq(workshop.creditOf(alice), 15e6);
        assertEq(workshop.creditOf(carol), 5e6);
        _assertBooks();
    }

    function test_sweep_unclaimedUnitsAreSoldForTheSociety() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.prank(alice);
        workshop.claimUnits(p); // 30 claimed, 30 not

        vm.expectRevert(Workshop.TooEarly.selector);
        workshop.sweep(p);
        skip(CLAIM_WINDOW + 1);
        workshop.sweep(p);
        vm.prank(bob);
        vm.expectRevert(Workshop.WrongState.selector);
        workshop.claimUnits(p);

        _fund(dave, 100e6);
        vm.prank(dave);
        workshop.buy(p, 30); // 90 paid: 30 to the fund, 60 to the society
        workshop.settleSale(p, address(workshop));
        assertEq(partnership.creditOf(alice), 30e6);
        assertEq(partnership.creditOf(bob), 20e6);
        assertEq(partnership.creditOf(carol), 10e6);
        _assertBooks();
    }

    // ── running costs ────────────────────────────────────────────────────────

    function test_expense_isPaidFromTheFundByDecision() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.startPrank(alice);
        workshop.claimUnits(p);
        workshop.use(p, 30);
        vm.stopPrank();

        vm.prank(bob);
        uint256 x = workshop.claimExpense(25e6, keccak256("malt and hops"));
        _decide(Assembly.Kind.ApproveExpense, abi.encode(x));
        assertEq(workshop.creditOf(bob), 25e6);
        (uint256 fund,,,) = workshop.totals();
        assertEq(fund, 5e6);
        assertTrue(workshop.expense(x).paid);
        _assertBooks();
    }

    function test_expense_cannotBePaidTwiceOrBeyondTheFund() public {
        uint256 id = _running();
        id;
        vm.prank(bob);
        uint256 x = workshop.claimExpense(25e6, keccak256("malt and hops"));
        bytes32 d = _propose(Assembly.Kind.ApproveExpense, abi.encode(x));
        _voice(d, alice, Assembly.Stance.For);
        _voiceReverts(abi.encodeWithSelector(Workshop.FundShort.selector), d, bob, Assembly.Stance.For);
    }

    function test_expense_onlyMembersClaim() public {
        _running();
        vm.prank(dave);
        vm.expectRevert(Workshop.NotMember.selector);
        workshop.claimExpense(1e6, bytes32(0));
    }

    function test_windUp_stopsOutputAndReturnsFundAndBond() public {
        uint256 id = _running();
        uint256 p = _declare(id, 60, 1e6, 3e6);
        vm.startPrank(alice);
        workshop.claimUnits(p);
        workshop.use(p, 30);
        vm.stopPrank();

        vm.expectRevert(Workshop.WrongState.selector);
        workshop.closeOut();
        _decide(Assembly.Kind.WindUp, "");
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(bob);
        vm.expectRevert(Workshop.WrongState.selector);
        workshop.declareOutput(id, 60, 1e6, 3e6, bytes32(0));

        workshop.closeOut(); // 30 in the fund, split 15 / 10 / 5
        _decide(Assembly.Kind.SettleBond, abi.encode(id, bob, uint256(0)));
        assertEq(workshop.creditOf(bob), 200e6);
        // 1,000 of capital left after the purchase, plus the fund.
        // Splitting by share rounds down by at most a millionth of a USDT each time.
        assertApproxEqAbs(partnership.creditOf(alice), 500e6 + 15e6, 2);
        assertApproxEqAbs(partnership.creditOf(carol), 166666666 + 5e6, 2);
        _assertBooks();
    }
}
