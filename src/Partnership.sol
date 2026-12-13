// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Checkpoints} from "@openzeppelin/contracts/utils/structs/Checkpoints.sol";

import {IEligibilityVerifier, IWorkshop} from "./interfaces/ISocietas.sol";

/// @title Partnership
/// @notice Who owns what in a society that pools money to buy and run physical equipment.
///         Members buy fixed-price shares in funding rounds; the money raised is capital, spent
///         only by decision. Proceeds are split by share, and so are assessments when the
///         operating fund runs short.
/// @dev    Shares are an internal ledger with checkpoints, so that a vote or an allotment can be
///         weighed at an earlier block and a transfer cannot be counted twice.
contract Partnership is AccessControlUpgradeable, PausableUpgradeable, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;
    using Checkpoints for Checkpoints.Trace208;

    enum Status {
        None,
        Active,
        Expelled
    }

    enum RoundState {
        None,
        Open,
        Funded,
        Failed
    }

    struct Round {
        uint256 target; // USDT to raise, a multiple of sharePrice
        uint256 sharePrice;
        uint256 raised;
        uint64 deadline;
        RoundState state;
        bytes32 purposeLetter; // hash of the Souspli letter that says what the money is for
        address[] subscribers;
    }

    struct Assessment {
        uint256 perShare;
        uint64 dueBy;
        uint64 snapshot; // block whose share balances are assessed
    }

    struct Init {
        address admin; // the timelock
        address pauser; // the Safe
        address usdt;
        address assemblyAddr;
        address workshop;
        address verifier; // optional
        uint32 maxMembers;
        uint64 forfeitGrace;
    }

    /// @custom:storage-location erc7201:societas.storage.Partnership
    struct PartnershipStorage {
        IERC20 usdt;
        address assemblyAddr;
        address workshop;
        IEligibilityVerifier verifier;
        uint32 memberCount;
        uint32 maxMembers;
        uint64 forfeitGrace;
        bool woundUp;
        mapping(address => Status) status;
        mapping(bytes32 => bool) nullifierUsed;
        mapping(address => Checkpoints.Trace208) shares;
        Checkpoints.Trace208 totalShares;
        mapping(address => uint256) shareLock; // open purchases as buyer; was a bool, which reads as 0 or 1
        uint256 roundCount;
        mapping(uint256 => Round) rounds;
        mapping(uint256 => mapping(address => uint256)) subscribed; // shares
        uint256 parValue; // share price of the last funded round
        uint256 escrow; // subscriptions of rounds not (yet) funded
        uint256 capital;
        uint256 accPerShare; // proceeds per share, scaled by 1e18
        mapping(address => uint256) accPaid;
        uint256 unsettled; // proceeds distributed but not yet moved to credits
        mapping(address => uint256) credit;
        uint256 totalCredit;
        Assessment[] assessments;
        mapping(address => uint256) assessedThrough; // assessments this member has settled
    }

    // keccak256(abi.encode(uint256(keccak256("societas.storage.Partnership")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_SLOT = 0x00661b5a199da2abcc1cfab0c36fd57e6e3af0ecce86f0c874ef97dec58e0700;
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    uint256 private constant ACC = 1e18;

    event Admitted(address indexed member, bytes32 nullifier);
    event Expelled(address indexed member);
    event RoundOpened(uint256 indexed id, uint256 target, uint256 sharePrice, uint64 deadline, bytes32 purposeLetter);
    event Subscribed(uint256 indexed id, address indexed member, uint256 shares);
    event RoundFunded(uint256 indexed id, uint256 raised, uint256 shares);
    event Refunded(uint256 indexed id, address indexed member, uint256 amount);
    event SharesTransferred(address indexed from, address indexed to, uint256 shares);
    event SharesForfeited(address indexed member, uint256 shares, uint256 debt);
    event CapitalReleased(address indexed to, uint256 amount);
    event CapitalAdded(uint256 amount);
    event Distributed(uint256 amount, uint256 totalShares);
    event PaidIn(address indexed from, uint256 amount, bytes32 memoLetter);
    event Assessed(uint256 indexed id, uint256 perShare, uint64 dueBy);
    event AssessmentPaid(address indexed member, uint256 amount);
    event Collected(address indexed who, uint256 amount);
    event WoundUp(uint256 capitalDistributed);
    event ParamsSet(uint32 maxMembers, uint64 forfeitGrace);
    event VerifierSet(address verifier);

    error NotAssembly();
    error NotWorkshop();
    error NotMember();
    error BadParams();
    error WrongState();
    error Locked();
    error InArrears();
    error NothingDue();
    error TooEarly();
    error NullifierUsed();

    modifier onlyAssembly() {
        if (msg.sender != _s().assemblyAddr) revert NotAssembly();
        _;
    }

    modifier onlyWorkshop() {
        if (msg.sender != _s().workshop) revert NotWorkshop();
        _;
    }

    function _s() private pure returns (PartnershipStorage storage $) {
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
            init.admin == address(0) || init.usdt == address(0) || init.assemblyAddr == address(0)
                || init.workshop == address(0) || init.maxMembers == 0
        ) revert BadParams();
        __AccessControl_init();
        __Pausable_init();
        __ReentrancyGuard_init();
        _grantRole(DEFAULT_ADMIN_ROLE, init.admin);
        _grantRole(PAUSER_ROLE, init.pauser);
        PartnershipStorage storage $ = _s();
        $.usdt = IERC20(init.usdt);
        $.assemblyAddr = init.assemblyAddr;
        $.workshop = init.workshop;
        $.verifier = IEligibilityVerifier(init.verifier);
        $.maxMembers = init.maxMembers;
        $.forfeitGrace = init.forfeitGrace;
    }

    // ── Membership (by decision) ─────────────────────────────────────────────

    function admit(address who, bytes calldata proof) external onlyAssembly {
        PartnershipStorage storage $ = _s();
        if (who == address(0) || $.status[who] != Status.None || $.memberCount >= $.maxMembers) revert WrongState();
        bytes32 nullifier;
        if (address($.verifier) != address(0)) {
            nullifier = $.verifier.check(who, proof);
            if ($.nullifierUsed[nullifier]) revert NullifierUsed();
            $.nullifierUsed[nullifier] = true;
        }
        $.status[who] = Status.Active;
        $.memberCount += 1;
        $.assessedThrough[who] = $.assessments.length; // nothing before today can be owed
        emit Admitted(who, nullifier);
    }

    /// @notice An expelled member keeps their shares and proceeds but has no voice and no units.
    function expel(address who) external onlyAssembly {
        PartnershipStorage storage $ = _s();
        if ($.status[who] != Status.Active) revert WrongState();
        $.status[who] = Status.Expelled;
        $.memberCount -= 1;
        emit Expelled(who);
    }

    // ── Funding rounds ───────────────────────────────────────────────────────

    function openRound(uint256 target, uint256 sharePrice, uint64 deadline, bytes32 purposeLetter)
        external
        onlyAssembly
    {
        PartnershipStorage storage $ = _s();
        if ($.woundUp) revert WrongState();
        if (sharePrice == 0 || target == 0 || target % sharePrice != 0 || deadline <= block.timestamp) {
            revert BadParams();
        }
        Round storage prev = $.rounds[$.roundCount];
        if (prev.state == RoundState.Open) {
            if (block.timestamp <= prev.deadline) revert WrongState();
            prev.state = RoundState.Failed;
        }
        uint256 id = ++$.roundCount;
        Round storage r = $.rounds[id];
        r.target = target;
        r.sharePrice = sharePrice;
        r.deadline = deadline;
        r.state = RoundState.Open;
        r.purposeLetter = purposeLetter;
        emit RoundOpened(id, target, sharePrice, deadline, purposeLetter);
    }

    /// @notice Subscribe for `n` shares of the open round. Shares are issued when the target is met.
    function subscribe(uint256 n) external nonReentrant whenNotPaused {
        PartnershipStorage storage $ = _s();
        if ($.status[msg.sender] != Status.Active) revert NotMember();
        uint256 id = $.roundCount;
        Round storage r = $.rounds[id];
        if (r.state != RoundState.Open || block.timestamp > r.deadline) revert WrongState();
        uint256 cost = n * r.sharePrice;
        if (n == 0 || r.raised + cost > r.target) revert BadParams();
        _pull($, msg.sender, cost);
        if ($.subscribed[id][msg.sender] == 0) r.subscribers.push(msg.sender);
        $.subscribed[id][msg.sender] += n;
        r.raised += cost;
        $.escrow += cost;
        emit Subscribed(id, msg.sender, n);

        if (r.raised == r.target) {
            r.state = RoundState.Funded;
            $.escrow -= r.raised;
            $.capital += r.raised;
            $.parValue = r.sharePrice;
            uint256 len = r.subscribers.length;
            for (uint256 i; i < len; ++i) {
                address who = r.subscribers[i];
                _mint($, who, $.subscribed[id][who]);
            }
            emit RoundFunded(id, r.raised, r.raised / r.sharePrice);
        }
    }

    /// @notice Take back a subscription to a round that missed its target.
    function refund(uint256 id) external nonReentrant {
        PartnershipStorage storage $ = _s();
        Round storage r = $.rounds[id];
        if (r.state == RoundState.Open && block.timestamp > r.deadline) r.state = RoundState.Failed;
        if (r.state != RoundState.Failed) revert WrongState();
        uint256 amount = $.subscribed[id][msg.sender] * r.sharePrice;
        if (amount == 0) revert NothingDue();
        $.subscribed[id][msg.sender] = 0;
        $.escrow -= amount;
        $.usdt.safeTransfer(msg.sender, amount);
        emit Refunded(id, msg.sender, amount);
    }

    // ── Shares ───────────────────────────────────────────────────────────────

    /// @notice Move shares to another member.
    function transferShares(address to, uint256 n) external whenNotPaused {
        PartnershipStorage storage $ = _s();
        if ($.status[msg.sender] != Status.Active || $.status[to] != Status.Active) revert NotMember();
        if ($.shareLock[msg.sender] != 0) revert Locked();
        if (outstanding(msg.sender) != 0) revert InArrears();
        if (n == 0 || to == msg.sender) revert BadParams();
        _settle($, msg.sender);
        _settle($, to);
        $.shares[msg.sender].push(uint48(block.number), uint208(sharesOf(msg.sender) - n));
        $.shares[to].push(uint48(block.number), uint208(sharesOf(to) + n));
        emit SharesTransferred(msg.sender, to, n);
    }

    /// @notice Past the grace period, cancel enough of a member's shares at par to cover what they
    ///         owe in assessments. The debt is written off, not paid into the operating fund.
    function forfeit(address who) external {
        PartnershipStorage storage $ = _s();
        uint256 i = $.assessedThrough[who];
        uint256 len = $.assessments.length;
        uint256 debt;
        // Only what is past its grace period is taken; the walk stops at the first that is not.
        for (; i < len; ++i) {
            Assessment storage a = $.assessments[i];
            uint256 due = pastShares(who, a.snapshot) * a.perShare;
            if (due != 0 && block.timestamp <= a.dueBy + $.forfeitGrace) break;
            debt += due;
        }
        if (debt == 0) revert TooEarly();
        $.assessedThrough[who] = i;
        uint256 held = sharesOf(who);
        uint256 n = (debt + $.parValue - 1) / $.parValue;
        if (n > held) n = held;
        _settle($, who);
        $.shares[who].push(uint48(block.number), uint208(held - n));
        $.totalShares.push(uint48(block.number), uint208(totalShares() - n));
        emit SharesForfeited(who, n, debt);
    }

    // ── Money ────────────────────────────────────────────────────────────────

    function releaseCapital(address to, uint256 amount) external onlyWorkshop {
        PartnershipStorage storage $ = _s();
        $.capital -= amount;
        $.credit[to] += amount;
        $.totalCredit += amount;
        emit CapitalReleased(to, amount);
    }

    /// @dev The Workshop has already transferred `amount`.
    function addCapital(uint256 amount) external onlyWorkshop {
        PartnershipStorage storage $ = _s();
        if ($.woundUp) {
            _distribute($, amount); // nothing is held back once the society has ended
            return;
        }
        $.capital += amount;
        emit CapitalAdded(amount);
    }

    /// @dev The Workshop has already transferred `amount`.
    function distribute(uint256 amount) external onlyWorkshop {
        _distribute(_s(), amount);
    }

    /// @notice Pay money into the society that is not tied to units, for example the sale of an
    ///         asset. It is split by share.
    function payIn(uint256 amount, bytes32 memoLetter) external nonReentrant {
        PartnershipStorage storage $ = _s();
        _pull($, msg.sender, amount);
        _distribute($, amount);
        emit PaidIn(msg.sender, amount, memoLetter);
    }

    /// @dev Counted, so that a buyer with two purchases stays locked until both are confirmed.
    function setShareLock(address who, bool locked) external onlyWorkshop {
        PartnershipStorage storage $ = _s();
        if (locked) $.shareLock[who] += 1;
        else if ($.shareLock[who] != 0) $.shareLock[who] -= 1;
    }

    function assess(uint256 perShare, uint64 dueBy) external onlyAssembly {
        PartnershipStorage storage $ = _s();
        if (perShare == 0 || dueBy <= block.timestamp) revert BadParams();
        $.assessments.push(Assessment(perShare, dueBy, uint64(block.number - 1)));
        emit Assessed($.assessments.length - 1, perShare, dueBy);
    }

    /// @notice Pay every assessment outstanding against the caller into the operating fund.
    function payAssessments() external nonReentrant {
        PartnershipStorage storage $ = _s();
        uint256 due = outstanding(msg.sender);
        $.assessedThrough[msg.sender] = $.assessments.length;
        if (due == 0) return;
        uint256 before = $.usdt.balanceOf($.workshop);
        $.usdt.safeTransferFrom(msg.sender, $.workshop, due);
        if ($.usdt.balanceOf($.workshop) - before != due) revert BadParams();
        IWorkshop($.workshop).topUp(due);
        emit AssessmentPaid(msg.sender, due);
    }

    /// @notice Withdraw what the society owes the caller. Assessments owed are taken out first.
    function collect() external nonReentrant returns (uint256 amount) {
        PartnershipStorage storage $ = _s();
        _settle($, msg.sender);
        amount = $.credit[msg.sender];
        $.credit[msg.sender] = 0;
        $.totalCredit -= amount;
        uint256 due = outstanding(msg.sender);
        if (due != 0) {
            if (due > amount) revert InArrears();
            $.assessedThrough[msg.sender] = $.assessments.length;
            amount -= due;
            $.usdt.safeTransfer($.workshop, due);
            IWorkshop($.workshop).topUp(due);
            emit AssessmentPaid(msg.sender, due);
        }
        if (amount != 0) $.usdt.safeTransfer(msg.sender, amount);
        emit Collected(msg.sender, amount);
    }

    /// @notice End the society: no more rounds or periods; what capital is left is split by share.
    function windUp() external onlyAssembly {
        PartnershipStorage storage $ = _s();
        if ($.woundUp) revert WrongState();
        $.woundUp = true;
        Round storage r = $.rounds[$.roundCount];
        if (r.state == RoundState.Open) r.state = RoundState.Failed;
        uint256 left = $.capital;
        $.capital = 0;
        _distribute($, left);
        emit WoundUp(left);
    }

    // ── Admin ────────────────────────────────────────────────────────────────

    function setParams(uint32 maxMembers_, uint64 forfeitGrace_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (maxMembers_ == 0 || forfeitGrace_ < 1 days || forfeitGrace_ > 365 days) revert BadParams();
        PartnershipStorage storage $ = _s();
        $.maxMembers = maxMembers_;
        $.forfeitGrace = forfeitGrace_;
        emit ParamsSet(maxMembers_, forfeitGrace_);
    }

    function setVerifier(address verifier_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _s().verifier = IEligibilityVerifier(verifier_);
        emit VerifierSet(verifier_);
    }

    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    // ── Views ────────────────────────────────────────────────────────────────

    function isActive(address who) external view returns (bool) {
        return _s().status[who] == Status.Active;
    }

    function statusOf(address who) external view returns (Status) {
        return _s().status[who];
    }

    function sharesOf(address who) public view returns (uint256) {
        return _s().shares[who].latest();
    }

    function totalShares() public view returns (uint256) {
        return _s().totalShares.latest();
    }

    function pastShares(address who, uint256 blockNumber) public view returns (uint256) {
        return _s().shares[who].upperLookupRecent(uint48(blockNumber));
    }

    function pastTotalShares(uint256 blockNumber) external view returns (uint256) {
        return _s().totalShares.upperLookupRecent(uint48(blockNumber));
    }

    /// @notice Assessments this member has not settled, due or not.
    function outstanding(address who) public view returns (uint256 due) {
        PartnershipStorage storage $ = _s();
        uint256 len = $.assessments.length;
        for (uint256 i = $.assessedThrough[who]; i < len; ++i) {
            Assessment storage a = $.assessments[i];
            due += pastShares(who, a.snapshot) * a.perShare;
        }
    }

    /// @notice True when the member owes an assessment whose due date has passed.
    function inArrears(address who) external view returns (bool) {
        PartnershipStorage storage $ = _s();
        uint256 len = $.assessments.length;
        for (uint256 i = $.assessedThrough[who]; i < len; ++i) {
            Assessment storage a = $.assessments[i];
            if (block.timestamp > a.dueBy && pastShares(who, a.snapshot) != 0) return true;
        }
        return false;
    }

    /// @notice What `collect` would pay before assessments are taken out.
    function creditOf(address who) external view returns (uint256) {
        PartnershipStorage storage $ = _s();
        return $.credit[who] + (sharesOf(who) * ($.accPerShare - $.accPaid[who])) / ACC;
    }

    function woundUp() external view returns (bool) {
        return _s().woundUp;
    }

    function shareLocked(address who) external view returns (bool) {
        return _s().shareLock[who] != 0;
    }

    function roundCount() external view returns (uint256) {
        return _s().roundCount;
    }

    function round(uint256 id)
        external
        view
        returns (uint256 target, uint256 sharePrice, uint256 raised, uint64 deadline, RoundState state, bytes32 letter)
    {
        Round storage r = _s().rounds[id];
        return (r.target, r.sharePrice, r.raised, r.deadline, r.state, r.purposeLetter);
    }

    function subscribedOf(uint256 id, address who) external view returns (uint256) {
        return _s().subscribed[id][who];
    }

    function assessmentCount() external view returns (uint256) {
        return _s().assessments.length;
    }

    /// @notice The buckets that add up to the USDT this contract holds (less rounding dust).
    function totals()
        external
        view
        returns (uint256 escrow, uint256 capital, uint256 unsettled, uint256 totalCredit, uint256 parValue)
    {
        PartnershipStorage storage $ = _s();
        return ($.escrow, $.capital, $.unsettled, $.totalCredit, $.parValue);
    }

    function config()
        external
        view
        returns (
            address usdt,
            address assemblyAddr,
            address workshop,
            address verifier,
            uint32 memberCount,
            uint32 maxMembers,
            uint64 forfeitGrace
        )
    {
        PartnershipStorage storage $ = _s();
        return
            (
                address($.usdt),
                $.assemblyAddr,
                $.workshop,
                address($.verifier),
                $.memberCount,
                $.maxMembers,
                $.forfeitGrace
            );
    }

    // ── Internals ────────────────────────────────────────────────────────────

    /// @dev Tether returns nothing and may charge a fee, so check what actually arrived.
    function _pull(PartnershipStorage storage $, address from, uint256 amount) private {
        uint256 before = $.usdt.balanceOf(address(this));
        $.usdt.safeTransferFrom(from, address(this), amount);
        if ($.usdt.balanceOf(address(this)) - before != amount) revert BadParams();
    }

    function _mint(PartnershipStorage storage $, address who, uint256 n) private {
        _settle($, who);
        $.shares[who].push(uint48(block.number), uint208(sharesOf(who) + n));
        $.totalShares.push(uint48(block.number), uint208(totalShares() + n));
    }

    /// @dev Move a member's share of proceeds so far into their credit. Call before their shares change.
    function _settle(PartnershipStorage storage $, address who) private {
        uint256 acc = $.accPerShare;
        uint256 pending = (sharesOf(who) * (acc - $.accPaid[who])) / ACC;
        $.accPaid[who] = acc;
        if (pending != 0) {
            $.unsettled -= pending;
            $.credit[who] += pending;
            $.totalCredit += pending;
        }
    }

    function _distribute(PartnershipStorage storage $, uint256 amount) private {
        uint256 total = totalShares();
        if (total == 0) {
            $.capital += amount;
            emit CapitalAdded(amount);
            return;
        }
        $.accPerShare += (amount * ACC) / total;
        $.unsettled += amount;
        emit Distributed(amount, total);
    }
}
