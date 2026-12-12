// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {Assembly} from "../../src/Assembly.sol";
import {SouspliLetter} from "../../src/lib/SouspliLetter.sol";
import {Mock1271Wallet} from "../mocks/Mock1271Wallet.sol";
import {Letters} from "../utils/Letters.sol";

contract AssemblyTest is Base {
    function _state(bytes32 id) internal view returns (Assembly.State) {
        return assembly_.decision(id).state;
    }

    // ── before there are shares: the committee ───────────────────────────────

    function test_committee_twoLettersPass_thenWaitOutTheVetoWindow() public {
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        _voice(id, alice, Assembly.Stance.For);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Open));
        _voice(id, carol, Assembly.Stance.For);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Passed));

        vm.expectRevert(Assembly.TooEarly.selector);
        assembly_.execute(id);
        skip(VETO_WINDOW);
        assembly_.execute(id);
        assertTrue(partnership.isActive(dave));
        assertEq(uint8(_state(id)), uint8(Assembly.State.Executed));
    }

    function test_committee_strangersCannotVote() public {
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        _voiceReverts(abi.encodeWithSelector(Assembly.NotEntitled.selector, erin), id, erin, Assembly.Stance.For);
    }

    function test_withoutShares_nobodyCanVeto() public {
        _admit(alice);
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        _voiceReverts(abi.encodeWithSelector(Assembly.NotEntitled.selector, alice), id, alice, Assembly.Stance.Veto);
    }

    // ── with shares: weight ──────────────────────────────────────────────────

    function test_majorityOfShares_executesAtOnce() public {
        _founded(); // alice 15, bob 10, carol 5
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        _voice(id, alice, Assembly.Stance.For);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Open), "half is not more than half");
        _voice(id, carol, Assembly.Stance.For);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Executed));
        assertTrue(partnership.isActive(dave));
        Assembly.Decision memory d = assembly_.decision(id);
        assertEq(d.sharesFor, 20);
    }

    function test_veto_needsBothSharesAndHeads() public {
        _founded();
        _admit(dave);
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(erin, bytes("")));
        _voice(id, alice, Assembly.Stance.Veto); // half the shares, but one head
        assertEq(uint8(_state(id)), uint8(Assembly.State.Open));
        _voice(id, carol, Assembly.Stance.Veto);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Vetoed));
    }

    function test_veto_blocksACommitteeDecision() public {
        _founded();
        vm.prank(alice);
        partnership.transferShares(carol, 10); // alice 5, bob 10, carol 15
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        _voice(id, alice, Assembly.Stance.For);
        _voice(id, bob, Assembly.Stance.For); // 15 of 30: committee passes it, no majority
        assertEq(uint8(_state(id)), uint8(Assembly.State.Passed));

        // Carol alone holds half the shares but is one head; the veto needs two.
        _voice(id, carol, Assembly.Stance.Veto);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Passed));
        skip(VETO_WINDOW);
        assembly_.execute(id);
        assertTrue(partnership.isActive(dave));
    }

    function test_veto_twoHoldersWithAFifthOfTheSharesBlock_andExecutionIsRefused() public {
        _founded();
        _admit(dave);
        _admit(erin);
        vm.startPrank(alice);
        partnership.transferShares(dave, 3);
        partnership.transferShares(erin, 3); // alice 9, bob 10, carol 5, dave 3, erin 3
        vm.stopPrank();
        bytes32 id = _propose(Assembly.Kind.Expel, abi.encode(carol));
        _voice(id, alice, Assembly.Stance.For);
        _voice(id, bob, Assembly.Stance.For); // 19 of 30 is a majority: use a smaller pair instead
        assertEq(uint8(_state(id)), uint8(Assembly.State.Executed));

        id = _propose(Assembly.Kind.Expel, abi.encode(dave));
        _voice(id, alice, Assembly.Stance.For);
        _voice(id, carol, Assembly.Stance.For); // carol is expelled: only her committee seat counts
        assertEq(uint8(_state(id)), uint8(Assembly.State.Passed));
        _voice(id, dave, Assembly.Stance.Veto);
        _voice(id, erin, Assembly.Stance.Veto); // 6 of 30 shares, two heads
        assertEq(uint8(_state(id)), uint8(Assembly.State.Vetoed));
        skip(VETO_WINDOW);
        vm.expectRevert(Assembly.WrongState.selector);
        assembly_.execute(id);
        assertTrue(partnership.isActive(dave));
    }

    function test_majority_overridesAVeto() public {
        _founded();
        _admit(dave);
        vm.prank(alice);
        partnership.transferShares(dave, 4); // alice 11, bob 10, carol 5, dave 4
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(erin, bytes("")));
        _voice(id, carol, Assembly.Stance.Veto);
        _voice(id, dave, Assembly.Stance.Veto); // 9 of 30
        assertEq(uint8(_state(id)), uint8(Assembly.State.Vetoed));
        _voice(id, alice, Assembly.Stance.For);
        _voice(id, bob, Assembly.Stance.For); // 21 of 30
        assertEq(uint8(_state(id)), uint8(Assembly.State.Executed));
    }

    function test_weight_isTakenBeforeTheDecisionOpened_soMovedSharesDoNotVoteTwice() public {
        _founded();
        _admit(dave);
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(erin, bytes("")));
        _voice(id, alice, Assembly.Stance.For); // 15
        vm.prank(alice);
        partnership.transferShares(dave, 15);
        // Dave now holds Alice's shares, but held none when the decision opened.
        _voiceReverts(abi.encodeWithSelector(Assembly.NotEntitled.selector, dave), id, dave, Assembly.Stance.For);
        assertEq(assembly_.decision(id).sharesFor, 15);
    }

    function test_oneLetterPerAuthorPerDecision() public {
        _founded();
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        _voice(id, alice, Assembly.Stance.For);
        _voiceReverts(abi.encodeWithSelector(Assembly.AlreadyVoiced.selector, alice), id, alice, Assembly.Stance.For);
        _voiceReverts(abi.encodeWithSelector(Assembly.AlreadyVoiced.selector, alice), id, alice, Assembly.Stance.Veto);
    }

    function test_letterForAnotherDecisionIsRefused() public {
        _founded();
        bytes32 a = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        bytes32 b = _propose(Assembly.Kind.Admit, abi.encode(erin, bytes("")));
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(alice, a, Assembly.Stance.For);
        vm.expectRevert(Assembly.WrongLetter.selector);
        assembly_.submitLetters(b, letters);
    }

    function test_vetoLetterCannotBeRelabelledAsSupport() public {
        _founded();
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(alice, id, Assembly.Stance.Veto);
        letters[0].stance = Assembly.Stance.For;
        vm.expectRevert(Assembly.WrongLetter.selector);
        assembly_.submitLetters(id, letters);
    }

    function test_unknownProgramIsRefused() public {
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(alice, id, Assembly.Stance.For);
        letters[0].prog = keccak256("another program");
        vm.expectRevert(Assembly.UnknownProgram.selector);
        assembly_.submitLetters(id, letters);
    }

    function test_forgedSignatureIsRefused() public {
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(dave, bytes("")));
        bytes32 man = assembly_.expectedManifest(id, voiceProg, Assembly.Stance.For);
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = Assembly.Letter({
            envelope: Letters.envelope(keyOf[erin], alice, man), prog: voiceProg, stance: Assembly.Stance.For
        });
        vm.expectRevert(SouspliLetter.BadSignature.selector);
        assembly_.submitLetters(id, letters);
    }

    function test_contractWalletCanVote() public {
        _admit(alice);
        _admit(bob);
        Mock1271Wallet wallet = new Mock1271Wallet(dave);
        _decide(Assembly.Kind.Admit, abi.encode(address(wallet), bytes("")));
        _openRound(1000e6);
        usdt.mint(address(wallet), 1000e6);
        vm.startPrank(address(wallet));
        usdt.approve(address(partnership), 1000e6);
        partnership.subscribe(10);
        vm.stopPrank();

        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(erin, bytes("")));
        bytes32 man = assembly_.expectedManifest(id, voiceProg, Assembly.Stance.For);
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = Assembly.Letter({
            envelope: Letters.envelope(keyOf[dave], address(wallet), man), prog: voiceProg, stance: Assembly.Stance.For
        });
        assembly_.submitLetters(id, letters); // the wallet holds every share
        assertTrue(partnership.isActive(erin));
    }

    function test_setCommittee_onlyByShareholders() public {
        address[] memory next = new address[](2);
        (next[0], next[1]) = (dave, erin);
        bytes32 id = _propose(Assembly.Kind.SetCommittee, abi.encode(next, uint32(1)));
        _voice(id, alice, Assembly.Stance.For);
        _voice(id, bob, Assembly.Stance.For);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Open), "the committee cannot reseat itself");

        _founded();
        id = _propose(Assembly.Kind.SetCommittee, abi.encode(next, uint32(1)));
        _voice(id, alice, Assembly.Stance.For);
        _voice(id, bob, Assembly.Stance.For);
        (address[] memory members, uint32 threshold) = assembly_.committee();
        assertEq(members.length, 2);
        assertEq(members[0], dave);
        assertEq(threshold, 1);
    }

    function test_cancelTimelockOperation_byVetoLetters() public {
        _founded();
        bytes memory call = abi.encodeWithSignature("setParams(uint32,uint64)", uint32(1), uint64(0));
        vm.prank(safe);
        timelock.schedule(address(partnership), 0, call, bytes32(0), bytes32(0), TIMELOCK_DELAY);
        bytes32 op = timelock.hashOperation(address(partnership), 0, call, bytes32(0), bytes32(0));
        assertTrue(timelock.isOperationPending(op));

        bytes32 id = _propose(Assembly.Kind.CancelTimelockOp, abi.encode(op));
        _voice(id, bob, Assembly.Stance.Veto);
        assertTrue(timelock.isOperationPending(op));
        _voice(id, carol, Assembly.Stance.Veto); // 15 of 30 shares, two heads
        assertFalse(timelock.isOperationPending(op));
    }

    function test_decisionCannotBeProposedTwice_orExecutedTwice() public {
        bytes memory payload = abi.encode(dave, bytes(""));
        vm.roll(vm.getBlockNumber() + 1);
        bytes32 id = assembly_.propose(Assembly.Kind.Admit, payload, bytes32(uint256(77)));
        vm.expectRevert(Assembly.WrongState.selector);
        assembly_.propose(Assembly.Kind.Admit, payload, bytes32(uint256(77)));
        _voice(id, alice, Assembly.Stance.For);
        _voice(id, bob, Assembly.Stance.For);
        skip(VETO_WINDOW);
        assembly_.execute(id);
        vm.expectRevert(Assembly.WrongState.selector);
        assembly_.execute(id);
    }

    function test_admin_onlyTheTimelock() public {
        vm.expectRevert();
        assembly_.setProgram(bytes32(uint256(1)), true);
        vm.prank(address(timelock));
        assembly_.setProgram(bytes32(uint256(1)), true);
        assertTrue(assembly_.isProgram(bytes32(uint256(1))));
    }
}
