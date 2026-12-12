// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";

import {Partnership} from "../../src/Partnership.sol";
import {Workshop} from "../../src/Workshop.sol";
import {Assembly} from "../../src/Assembly.sol";
import {SocietyTimelock} from "../../src/SocietyTimelock.sol";
import {MockUSDT} from "../mocks/MockUSDT.sol";
import {Letters} from "./Letters.sol";

/// @notice Deploys the whole system the way the deploy script does, with a mock USDT.
abstract contract Base is Test {
    uint256 internal constant TIMELOCK_DELAY = 1 days;
    uint32 internal constant VETO_WINDOW = 1 days;
    uint32 internal constant ATTEST_PERIOD = 30 days;
    uint32 internal constant CLAIM_WINDOW = 7 days;
    uint64 internal constant FORFEIT_GRACE = 14 days;
    uint256 internal constant PRICE = 100e6;

    MockUSDT internal usdt;
    SocietyTimelock internal timelock;
    Partnership internal partnership;
    Workshop internal workshop;
    Assembly internal assembly_;
    bytes32 internal voiceProg;
    bytes32 internal attestProg;

    address internal safe = makeAddr("safe");
    address internal alice;
    address internal bob;
    address internal carol;
    address internal dave;
    address internal erin;
    mapping(address => uint256) internal keyOf;
    uint256 internal saltCounter;

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        vm.roll(1000);
        alice = _actor("alice");
        bob = _actor("bob");
        carol = _actor("carol");
        dave = _actor("dave");
        erin = _actor("erin");

        usdt = new MockUSDT();
        voiceProg = sha256(vm.readFileBinary("souspli/societas-voice.html"));
        attestProg = sha256(vm.readFileBinary("souspli/works-attest.html"));

        Partnership partnershipImpl = new Partnership();
        Workshop workshopImpl = new Workshop();
        Assembly assemblyImpl = new Assembly();

        uint256 nonce = vm.getNonce(address(this));
        address timelockAt = vm.computeCreateAddress(address(this), nonce);
        address partnershipAt = vm.computeCreateAddress(address(this), nonce + 1);
        address workshopAt = vm.computeCreateAddress(address(this), nonce + 2);
        address assemblyAt = vm.computeCreateAddress(address(this), nonce + 3);

        address[] memory one = new address[](1);
        one[0] = safe;
        timelock = new SocietyTimelock(TIMELOCK_DELAY, one, one, assemblyAt);

        Partnership.Init memory pi = Partnership.Init({
            admin: timelockAt,
            pauser: safe,
            usdt: address(usdt),
            assemblyAddr: assemblyAt,
            workshop: workshopAt,
            verifier: address(0),
            maxMembers: 200,
            forfeitGrace: FORFEIT_GRACE
        });
        partnership = Partnership(
            address(
                new TransparentUpgradeableProxy(
                    address(partnershipImpl), timelockAt, abi.encodeCall(Partnership.initialize, (pi))
                )
            )
        );

        bytes32[] memory attestPrograms = new bytes32[](1);
        attestPrograms[0] = attestProg;
        Workshop.Init memory wi = Workshop.Init({
            admin: timelockAt,
            pauser: safe,
            usdt: address(usdt),
            partnership: partnershipAt,
            assemblyAddr: assemblyAt,
            bondBps: 1000,
            attestPeriod: ATTEST_PERIOD,
            attestQuorum: 2,
            claimWindow: CLAIM_WINDOW,
            programs: attestPrograms
        });
        workshop = Workshop(
            address(
                new TransparentUpgradeableProxy(
                    address(workshopImpl), timelockAt, abi.encodeCall(Workshop.initialize, (wi))
                )
            )
        );

        address[] memory committee = new address[](3);
        (committee[0], committee[1], committee[2]) = (alice, bob, carol);
        bytes32[] memory programs = new bytes32[](1);
        programs[0] = voiceProg;
        Assembly.Init memory ai = Assembly.Init({
            admin: timelockAt,
            timelock: timelockAt,
            partnership: partnershipAt,
            workshop: workshopAt,
            committee: committee,
            threshold: 2,
            vetoWindow: VETO_WINDOW,
            vetoBps: 2000,
            vetoMin: 2,
            programs: programs
        });
        assembly_ = Assembly(
            address(
                new TransparentUpgradeableProxy(
                    address(assemblyImpl), timelockAt, abi.encodeCall(Assembly.initialize, (ai))
                )
            )
        );
        assertEq(address(timelock), timelockAt);
        assertEq(address(partnership), partnershipAt);
        assertEq(address(workshop), workshopAt);
        assertEq(address(assembly_), assemblyAt);
    }

    function _actor(string memory name) internal returns (address a) {
        uint256 k;
        (a, k) = makeAddrAndKey(name);
        keyOf[a] = k;
    }

    // ── votes ────────────────────────────────────────────────────────────────

    function _letter(address author, bytes32 id, Assembly.Stance stance)
        internal
        view
        returns (Assembly.Letter memory)
    {
        bytes32 man = assembly_.expectedManifest(id, voiceProg, stance);
        return
            Assembly.Letter({envelope: Letters.envelope(keyOf[author], author, man), prog: voiceProg, stance: stance});
    }

    function _voice(bytes32 id, address author, Assembly.Stance stance) internal {
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(author, id, stance);
        assembly_.submitLetters(id, letters);
    }

    /// @dev expectRevert has to sit directly before the submission, after the letter is built.
    function _voiceReverts(bytes memory err, bytes32 id, address author, Assembly.Stance stance) internal {
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(author, id, stance);
        vm.expectRevert(err);
        assembly_.submitLetters(id, letters);
    }

    /// @dev Shares are weighed as of the block before the decision opens, so move on one block first.
    function _propose(Assembly.Kind kind, bytes memory payload) internal returns (bytes32) {
        vm.roll(vm.getBlockNumber() + 1);
        return assembly_.propose(kind, payload, bytes32(++saltCounter));
    }

    /// @dev Alice and Bob in favour. With shares they are a majority and it executes at once;
    ///      without, they are two of the three committee members and it waits out the veto window.
    function _decide(Assembly.Kind kind, bytes memory payload) internal returns (bytes32 id) {
        id = _propose(kind, payload);
        _voice(id, alice, Assembly.Stance.For);
        if (assembly_.decision(id).state == Assembly.State.Executed) return id;
        _voice(id, bob, Assembly.Stance.For);
        if (assembly_.decision(id).state == Assembly.State.Executed) return id;
        skip(VETO_WINDOW);
        assembly_.execute(id);
    }

    // ── members and money ────────────────────────────────────────────────────

    function _admit(address who) internal {
        _decide(Assembly.Kind.Admit, abi.encode(who, bytes("")));
        _fund(who, 100_000e6);
    }

    function _fund(address who, uint256 amount) internal {
        usdt.mint(who, amount);
        vm.startPrank(who);
        usdt.approve(address(partnership), 0);
        usdt.approve(address(partnership), type(uint256).max);
        usdt.approve(address(workshop), 0);
        usdt.approve(address(workshop), type(uint256).max);
        vm.stopPrank();
    }

    function _openRound(uint256 target) internal returns (uint256 id) {
        _decide(
            Assembly.Kind.OpenRound, abi.encode(target, PRICE, uint64(block.timestamp + 30 days), keccak256("purpose"))
        );
        return partnership.roundCount();
    }

    function _subscribe(address who, uint256 n) internal {
        vm.prank(who);
        partnership.subscribe(n);
    }

    /// @dev Alice, Bob and Carol admitted; a round of 3,000 funded with 15, 10 and 5 shares.
    function _founded() internal {
        _admit(alice);
        _admit(bob);
        _admit(carol);
        _openRound(3000e6);
        _subscribe(alice, 15);
        _subscribe(bob, 10);
        _subscribe(carol, 5);
    }

    // ── equipment ────────────────────────────────────────────────────────────

    function _attestLetter(uint256 assetId, address author, Workshop.Condition c)
        internal
        view
        returns (Workshop.AttestLetter memory)
    {
        bytes32 man = workshop.expectedManifest(assetId, attestProg, c);
        return
            Workshop.AttestLetter({
                envelope: Letters.envelope(keyOf[author], author, man), prog: attestProg, condition: c
            });
    }

    function _attest(uint256 assetId, address author, Workshop.Condition c) internal {
        Workshop.AttestLetter[] memory letters = new Workshop.AttestLetter[](1);
        letters[0] = _attestLetter(assetId, author, c);
        workshop.submitAttestations(assetId, letters);
    }

    function _attestReverts(bytes memory err, uint256 assetId, address author, Workshop.Condition c) internal {
        Workshop.AttestLetter[] memory letters = new Workshop.AttestLetter[](1);
        letters[0] = _attestLetter(assetId, author, c);
        vm.expectRevert(err);
        workshop.submitAttestations(assetId, letters);
    }

    /// @dev Bob buys a 2,000 asset, files the receipt, and Alice and Carol attest it exists.
    function _bought() internal returns (uint256 id) {
        _decide(Assembly.Kind.Purchase, abi.encode(bob, 2000e6, keccak256("the kit")));
        (id,,) = workshop.counts();
        vm.startPrank(bob);
        partnership.collect();
        workshop.recordPurchase(id, keccak256("receipt"));
        vm.stopPrank();
        _attest(id, alice, Workshop.Condition.Ok);
        _attest(id, carol, Workshop.Condition.Ok);
    }

    /// @dev The asset is bought and Bob holds it under bond and operates it.
    function _running() internal returns (uint256 id) {
        _founded();
        id = _bought();
        _decide(Assembly.Kind.MoveCustody, abi.encode(id, bob));
        vm.prank(bob);
        workshop.acceptCustody(id);
        _decide(Assembly.Kind.SetOperator, abi.encode(bob));
    }

    function _declare(uint256 assetId, uint256 units, uint256 fee, uint256 price) internal returns (uint256 period) {
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(bob);
        period = workshop.declareOutput(assetId, units, fee, price, keccak256("brew log"));
    }

    // ── the books ────────────────────────────────────────────────────────────

    /// @dev Each contract holds exactly its buckets, give or take rounding dust left in its favour.
    function _assertBooks() internal view {
        (uint256 escrow, uint256 capital, uint256 unsettled, uint256 credit,) = partnership.totals();
        uint256 owed = escrow + capital + unsettled + credit;
        uint256 held = usdt.balanceOf(address(partnership));
        assertEq(held, owed, "partnership books");

        (uint256 fund, uint256 bonds, uint256 sales, uint256 wcredit) = workshop.totals();
        owed = fund + bonds + sales + wcredit;
        held = usdt.balanceOf(address(workshop));
        assertEq(held, owed, "workshop books");
    }
}
