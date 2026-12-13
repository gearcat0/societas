// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";

import {IPartnership, IWorkshop, ITimelock} from "./interfaces/ISocietas.sol";
import {SouspliLetter} from "./lib/SouspliLetter.sol";

/// @title Assembly
/// @notice The society's decision-making, where signed Souspli letters are the votes.
///         A committee decides; the shareholders can veto; a majority of shares can decide
///         anything directly, including who sits on the committee.
/// @dev    A vote is a `societas-voice` letter whose args name this chain, the society (the
///         Partnership's address), the decision (`subject`) and a stance. Anyone may relay
///         letters, so voters need no gas.
///
///         Committee path: `threshold` committee letters "for" pass a decision; it can be executed
///         once the veto window has run. Vetoes carrying enough shares, from enough members,
///         block it before execution.
///         Shareholders' path: letters "for" carrying more than half of the shares execute a
///         decision at once, vetoed or not.
///         Shares are weighed as they stood in the block before the decision was opened, so
///         shares moved afterwards cannot vote twice.
contract Assembly is AccessControlUpgradeable {
    enum Kind {
        Admit, // payload: abi.encode(address member, bytes proof)
        Expel, // payload: abi.encode(address member)
        SetCommittee, // payload: abi.encode(address[] committee, uint32 threshold); shareholders only
        SetOperator, // payload: abi.encode(address operator)
        OpenRound, // payload: abi.encode(uint256 target, uint256 sharePrice, uint64 deadline, bytes32 purposeLetter)
        Purchase, // payload: abi.encode(address buyer, uint256 amount, bytes32 descriptionLetter)
        ApproveExpense, // payload: abi.encode(uint256 expenseId)
        Assess, // payload: abi.encode(uint256 perShare, uint64 dueBy)
        MoveCustody, // payload: abi.encode(uint256 assetId, address to)
        SettleBond, // payload: abi.encode(uint256 assetId, address holder, uint256 slash)
        WindUp, // payload: empty
        CancelTimelockOp // payload: abi.encode(bytes32 operationId); passes on veto letters alone
    }

    enum State {
        None,
        Open,
        Passed, // by the committee; waiting out the veto window
        Vetoed, // the committee path is closed; only a majority of members can carry it
        Executed
    }

    enum Stance {
        For,
        Veto
    }

    struct Decision {
        Kind kind;
        State state;
        uint48 passedAt;
        uint48 snapshot; // block whose share balances weigh the letters
        uint32 committeeFor;
        uint32 vetoHeads;
        uint48 deadline; // letters and execution stop here
        uint256 sharesFor;
        uint256 sharesVeto;
        bytes payload;
    }

    struct Letter {
        bytes envelope; // the letter's envelope.cbor
        bytes32 prog; // sha256 of the societas-voice program the letter was written with
        Stance stance;
    }

    /// @custom:storage-location erc7201:societas.storage.Assembly
    struct AssemblyStorage {
        IPartnership partnership;
        IWorkshop workshop;
        ITimelock timelock;
        uint32 threshold;
        uint32 vetoWindow;
        uint16 vetoBps; // part of all shares whose veto blocks
        uint16 vetoMin; // and never from fewer members than this
        address[] committee;
        mapping(address => bool) isCommittee;
        mapping(bytes32 => bool) program; // allowed societas-voice program hashes
        mapping(bytes32 => Decision) decisions;
        mapping(bytes32 => mapping(address => bool)) voiced;
    }

    struct Init {
        address admin; // the timelock
        address timelock;
        address partnership;
        address workshop;
        address[] committee;
        uint32 threshold;
        uint32 vetoWindow;
        uint16 vetoBps;
        uint16 vetoMin;
        bytes32[] programs;
    }

    // keccak256(abi.encode(uint256(keccak256("societas.storage.Assembly")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_SLOT = 0xce948c56701988142b9b324f5d60a8cdf728978c916e9bca21bbbac0de48f900;

    /// @notice How long a decision stays open to letters and to execution.
    uint48 public constant DECISION_LIFE = 30 days;

    event Proposed(bytes32 indexed id, Kind kind, bytes payload, address indexed by);
    event LetterCounted(bytes32 indexed id, address indexed author, Stance stance, bytes32 letter);
    event Passed(bytes32 indexed id, uint256 executableAt);
    event Vetoed(bytes32 indexed id);
    event Executed(bytes32 indexed id);
    event CommitteeSet(address[] committee, uint32 threshold);
    event ProgramSet(bytes32 indexed prog, bool allowed);
    event VetoRulesSet(uint32 vetoWindow, uint16 vetoBps, uint16 vetoMin);

    error WrongState();
    error NotEntitled(address author);
    error AlreadyVoiced(address author);
    error WrongLetter();
    error UnknownProgram();
    error TooEarly();
    error BadParams();
    error Expired();
    error StaleSnapshot();

    function _s() private pure returns (AssemblyStorage storage $) {
        assembly {
            $.slot := STORAGE_SLOT
        }
    }

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(Init calldata init) external initializer {
        if (
            init.admin == address(0) || init.partnership == address(0) || init.workshop == address(0)
                || init.timelock == address(0)
        ) revert BadParams();
        __AccessControl_init();
        _grantRole(DEFAULT_ADMIN_ROLE, init.admin);
        AssemblyStorage storage $ = _s();
        $.partnership = IPartnership(init.partnership);
        $.workshop = IWorkshop(init.workshop);
        $.timelock = ITimelock(init.timelock);
        _setCommittee(init.committee, init.threshold);
        _setVetoRules(init.vetoWindow, init.vetoBps, init.vetoMin);
        for (uint256 i; i < init.programs.length; ++i) {
            $.program[init.programs[i]] = true;
            emit ProgramSet(init.programs[i], true);
        }
    }

    // ── Deciding ─────────────────────────────────────────────────────────────

    /// @notice Open a decision. Anyone may; it does nothing until letters arrive.
    /// @param salt lets the same question be put again after a veto
    function propose(Kind kind, bytes calldata payload, bytes32 salt) external returns (bytes32 id) {
        id = decisionId(kind, payload, salt);
        Decision storage d = _s().decisions[id];
        if (d.state != State.None) revert WrongState();
        d.kind = kind;
        d.state = State.Open;
        d.snapshot = uint48(block.number - 1);
        d.deadline = uint48(block.timestamp) + DECISION_LIFE;
        d.payload = payload;
        emit Proposed(id, kind, payload, msg.sender);
    }

    /// @notice Count signed letters towards a decision, and act if they settle it.
    function submitLetters(bytes32 id, Letter[] calldata letters) external {
        AssemblyStorage storage $ = _s();
        Decision storage d = $.decisions[id];
        if (d.state == State.None || d.state == State.Executed) revert WrongState();
        if (block.timestamp > d.deadline) revert Expired();

        for (uint256 i; i < letters.length; ++i) {
            Letter calldata l = letters[i];
            if (!$.program[l.prog]) revert UnknownProgram();
            SouspliLetter.Envelope memory e = SouspliLetter.verify(l.envelope);
            bytes32 man = SouspliLetter.voiceManifestHash(
                l.prog, block.chainid, address($.partnership), id, l.stance == Stance.For ? "for" : "veto"
            );
            if (e.man != man) revert WrongLetter();
            if ($.voiced[id][e.author]) revert AlreadyVoiced(e.author);
            $.voiced[id][e.author] = true;

            uint256 weight = $.partnership.isActive(e.author) ? $.partnership.pastShares(e.author, d.snapshot) : 0;
            if (l.stance == Stance.For) {
                bool onCommittee = $.isCommittee[e.author];
                if (weight == 0 && !onCommittee) revert NotEntitled(e.author);
                if (onCommittee) d.committeeFor += 1;
                d.sharesFor += weight;
            } else {
                if (weight == 0) revert NotEntitled(e.author);
                d.vetoHeads += 1;
                d.sharesVeto += weight;
            }
            emit LetterCounted(id, e.author, l.stance, e.id);
        }
        _evaluate($, d, id);
    }

    /// @notice Carry out a decision the committee passed, once the veto window has run.
    function execute(bytes32 id) external {
        AssemblyStorage storage $ = _s();
        Decision storage d = $.decisions[id];
        if (d.state != State.Passed) revert WrongState();
        if (block.timestamp > d.deadline) revert Expired();
        if (block.timestamp < d.passedAt + $.vetoWindow) revert TooEarly();
        _execute($, d, id);
    }

    function _evaluate(AssemblyStorage storage $, Decision storage d, bytes32 id) private {
        Kind kind = d.kind;
        uint256 total = $.partnership.pastTotalShares(d.snapshot);
        // A decision opened before there were shares cannot be vetoed: once shares exist it must be put again.
        if (total == 0 && $.partnership.totalShares() != 0) revert StaleSnapshot();
        bool vetoed = total != 0 && d.vetoHeads >= $.vetoMin && d.sharesVeto * 10_000 >= total * uint256($.vetoBps);

        if (kind == Kind.CancelTimelockOp) {
            if (vetoed) _execute($, d, id);
            return;
        }
        // More than half of the shares carries anything.
        if (d.sharesFor * 2 > total) {
            _execute($, d, id);
            return;
        }
        if (vetoed) {
            if (d.state != State.Vetoed) {
                d.state = State.Vetoed;
                emit Vetoed(id);
            }
            return;
        }
        if (d.state == State.Open && kind != Kind.SetCommittee && d.committeeFor >= $.threshold) {
            d.state = State.Passed;
            d.passedAt = uint48(block.timestamp);
            emit Passed(id, block.timestamp + $.vetoWindow);
        }
    }

    function _execute(AssemblyStorage storage $, Decision storage d, bytes32 id) private {
        d.state = State.Executed;
        Kind kind = d.kind;
        bytes memory p = d.payload;
        if (kind == Kind.Admit) {
            (address who, bytes memory proof) = abi.decode(p, (address, bytes));
            $.partnership.admit(who, proof);
        } else if (kind == Kind.Expel) {
            $.partnership.expel(abi.decode(p, (address)));
        } else if (kind == Kind.SetCommittee) {
            (address[] memory committee_, uint32 threshold_) = abi.decode(p, (address[], uint32));
            _setCommittee(committee_, threshold_);
        } else if (kind == Kind.SetOperator) {
            $.workshop.setOperator(abi.decode(p, (address)));
        } else if (kind == Kind.OpenRound) {
            (uint256 target, uint256 price, uint64 deadline, bytes32 letter) =
                abi.decode(p, (uint256, uint256, uint64, bytes32));
            $.partnership.openRound(target, price, deadline, letter);
        } else if (kind == Kind.Purchase) {
            (address buyer, uint256 amount, bytes32 letter) = abi.decode(p, (address, uint256, bytes32));
            $.workshop.purchase(buyer, amount, letter);
        } else if (kind == Kind.ApproveExpense) {
            $.workshop.payExpense(abi.decode(p, (uint256)));
        } else if (kind == Kind.Assess) {
            (uint256 perShare, uint64 dueBy) = abi.decode(p, (uint256, uint64));
            $.partnership.assess(perShare, dueBy);
        } else if (kind == Kind.MoveCustody) {
            (uint256 assetId, address to) = abi.decode(p, (uint256, address));
            $.workshop.moveCustody(assetId, to);
        } else if (kind == Kind.SettleBond) {
            (uint256 assetId, address holder, uint256 slash) = abi.decode(p, (uint256, address, uint256));
            $.workshop.settleBond(assetId, holder, slash);
        } else if (kind == Kind.WindUp) {
            $.partnership.windUp();
        } else {
            $.timelock.cancel(abi.decode(p, (bytes32)));
        }
        emit Executed(id);
    }

    // ── Admin (timelock) ─────────────────────────────────────────────────────

    function setProgram(bytes32 prog, bool allowed) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _s().program[prog] = allowed;
        emit ProgramSet(prog, allowed);
    }

    function setVetoRules(uint32 vetoWindow_, uint16 vetoBps_, uint16 vetoMin_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setVetoRules(vetoWindow_, vetoBps_, vetoMin_);
    }

    // ── Views ────────────────────────────────────────────────────────────────

    function decisionId(Kind kind, bytes calldata payload, bytes32 salt) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), kind, payload, salt));
    }

    function decision(bytes32 id) external view returns (Decision memory) {
        return _s().decisions[id];
    }

    function hasVoiced(bytes32 id, address author) external view returns (bool) {
        return _s().voiced[id][author];
    }

    function committee() external view returns (address[] memory members, uint32 threshold) {
        AssemblyStorage storage $ = _s();
        return ($.committee, $.threshold);
    }

    function isProgram(bytes32 prog) external view returns (bool) {
        return _s().program[prog];
    }

    function config()
        external
        view
        returns (
            address partnership,
            address workshop,
            address timelock,
            uint32 vetoWindow,
            uint16 vetoBps,
            uint16 vetoMin
        )
    {
        AssemblyStorage storage $ = _s();
        return (address($.partnership), address($.workshop), address($.timelock), $.vetoWindow, $.vetoBps, $.vetoMin);
    }

    /// @notice The manifest hash a letter must carry to count as `stance` on decision `id`.
    function expectedManifest(bytes32 id, bytes32 prog, Stance stance) external view returns (bytes32) {
        return SouspliLetter.voiceManifestHash(
            prog, block.chainid, address(_s().partnership), id, stance == Stance.For ? "for" : "veto"
        );
    }

    // ── Internals ────────────────────────────────────────────────────────────

    function _setCommittee(address[] memory committee_, uint32 threshold_) private {
        AssemblyStorage storage $ = _s();
        if (threshold_ == 0 || threshold_ > committee_.length) revert BadParams();
        for (uint256 i; i < $.committee.length; ++i) {
            $.isCommittee[$.committee[i]] = false;
        }
        for (uint256 i; i < committee_.length; ++i) {
            if (committee_[i] == address(0) || $.isCommittee[committee_[i]]) revert BadParams();
            $.isCommittee[committee_[i]] = true;
        }
        $.committee = committee_;
        $.threshold = threshold_;
        emit CommitteeSet(committee_, threshold_);
    }

    function _setVetoRules(uint32 vetoWindow_, uint16 vetoBps_, uint16 vetoMin_) private {
        // A veto must stay possible and must have time to arrive.
        if (vetoWindow_ < 5 minutes || vetoWindow_ > 30 days) revert BadParams();
        if (vetoBps_ == 0 || vetoBps_ > 5_000 || vetoMin_ == 0 || vetoMin_ > 10) revert BadParams();
        AssemblyStorage storage $ = _s();
        $.vetoWindow = vetoWindow_;
        $.vetoBps = vetoBps_;
        $.vetoMin = vetoMin_;
        emit VetoRulesSet(vetoWindow_, vetoBps_, vetoMin_);
    }
}
