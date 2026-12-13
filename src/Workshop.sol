// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IPartnership} from "./interfaces/ISocietas.sol";
import {SouspliLetter} from "./lib/SouspliLetter.sol";

/// @title Workshop
/// @notice The physical side of the society: what it owns, who holds it, what it produces and
///         what it costs to run.
///
///         Equipment is bought by decision and held by a custodian who posts a bond. Other
///         members attest, by signed Souspli letter, that it is there and working. Each period
///         the operator declares the output in the society's own unit (hours, bottles, loaves);
///         units are allotted by share and can be used, passed on, or released for sale. A fee
///         per unit feeds the operating fund, from which expenses are paid by decision.
/// @dev    The chain cannot see the equipment. A unit is a claim the operator honours off chain,
///         and an attestation is a member's word.
contract Workshop is AccessControlUpgradeable, PausableUpgradeable, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    enum AssetState {
        None,
        Ordered, // capital released to the buyer
        Received, // the buyer has filed a receipt; nobody holds a bond yet
        Held // in a bonded custodian's hands
    }

    enum Condition {
        Ok,
        Missing,
        Broken
    }

    struct Asset {
        bytes32 description; // hash of the Souspli letter describing it
        bytes32 receipt; // hash of the buyer's receipt letter
        uint256 cost;
        address buyer;
        address custodian;
        address pending; // named by decision, has not yet posted the bond
        address previous; // last custodian, whose bond is still held
        uint64 lastOkEpoch;
        AssetState state;
        bool flagged; // a quorum attested it missing or broken
        bool buyerLocked;
    }

    struct Tally {
        uint32 ok;
        uint32 bad;
        mapping(address => bool) voiced;
    }

    struct Period {
        uint256 assetId;
        uint256 units;
        uint256 unitFee;
        uint256 salePrice;
        uint64 snapshot; // block whose share balances decide the allotment
        uint64 claimBy;
        bool swept;
        uint256 claimed;
        uint256 released; // units released for sale, sold or not
        uint256 sold;
        uint256 accPerReleased; // net sale money per released unit, scaled by 1e18
        bytes32 letter;
    }

    struct Expense {
        address claimant;
        uint256 amount;
        bytes32 receipt;
        bool paid;
    }

    struct AttestLetter {
        bytes envelope;
        bytes32 prog;
        Condition condition;
    }

    struct Init {
        address admin; // the timelock
        address pauser; // the Safe
        address usdt;
        address partnership;
        address assemblyAddr;
        uint16 bondBps;
        uint32 attestPeriod;
        uint16 attestQuorum;
        uint32 claimWindow;
        bytes32[] programs; // allowed works-attest program hashes
    }

    /// @custom:storage-location erc7201:societas.storage.Workshop
    struct WorkshopStorage {
        IERC20 usdt;
        IPartnership partnership;
        address assemblyAddr;
        address operator;
        uint16 bondBps;
        uint16 attestQuorum;
        uint32 attestPeriod;
        uint32 claimWindow;
        uint256 operatingFund;
        uint256 bondsHeld;
        uint256 unsettledSales;
        uint256 totalCredit;
        mapping(address => uint256) credit;
        mapping(bytes32 => bool) program;
        uint256 assetCount;
        mapping(uint256 => Asset) assets;
        mapping(uint256 => mapping(address => uint256)) bondOf;
        mapping(uint256 => mapping(uint256 => Tally)) tallies; // asset => epoch
        uint256 periodCount;
        mapping(uint256 => Period) periods;
        mapping(uint256 => mapping(address => bool)) allotted;
        mapping(uint256 => mapping(address => uint256)) units; // fee due on use
        mapping(uint256 => mapping(address => uint256)) prepaid; // bought, fee already paid
        mapping(uint256 => mapping(address => uint256)) releasedOf;
        mapping(uint256 => mapping(address => uint256)) accPaid;
        Expense[] expenses;
        uint64 resumedAt; // last unpause
        uint64 epochAnchorTime; // epochs are counted from here, so that changing the period does not renumber them
        uint64 epochAnchorNumber;
        mapping(uint256 => mapping(address => bool)) marked; // a past custodian who handed over under a flag or a missed check
    }

    // keccak256(abi.encode(uint256(keccak256("societas.storage.Workshop")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_SLOT = 0xe26e6d9e6922c37f6218497e371a6a988c83d8f2322811a36304b0220234e300;
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    uint256 private constant ACC = 1e18;

    event OperatorSet(address indexed operator);
    event Purchased(uint256 indexed assetId, address indexed buyer, uint256 amount, bytes32 description);
    event PurchaseRecorded(uint256 indexed assetId, bytes32 receipt);
    event CustodyNamed(uint256 indexed assetId, address indexed to);
    event CustodyAccepted(uint256 indexed assetId, address indexed custodian, uint256 bond);
    event Attested(uint256 indexed assetId, uint256 indexed epoch, address indexed author, Condition c, bytes32 letter);
    event AssetConfirmed(uint256 indexed assetId, uint256 epoch);
    event AssetFlagged(uint256 indexed assetId, uint256 epoch);
    event BondSettled(uint256 indexed assetId, address indexed holder, uint256 slashed, uint256 returned);
    event OutputDeclared(
        uint256 indexed period,
        uint256 indexed assetId,
        uint256 units,
        uint256 unitFee,
        uint256 salePrice,
        bytes32 letter
    );
    event UnitsAllotted(uint256 indexed period, address indexed member, uint256 units);
    event UnitsUsed(uint256 indexed period, address indexed who, uint256 units, bool prepaid);
    event UnitsTransferred(uint256 indexed period, address indexed from, address indexed to, uint256 units);
    event UnitsReleased(uint256 indexed period, address indexed from, uint256 units);
    event UnitsBought(uint256 indexed period, address indexed buyer, uint256 units, uint256 paid);
    event SaleSettled(uint256 indexed period, address indexed to, uint256 amount);
    event ExpenseClaimed(uint256 indexed id, address indexed claimant, uint256 amount, bytes32 receipt);
    event ExpensePaid(uint256 indexed id, address indexed claimant, uint256 amount);
    event FundToppedUp(uint256 amount);
    event Collected(address indexed who, uint256 amount);
    event ParamsSet(uint16 bondBps, uint32 attestPeriod, uint16 attestQuorum, uint32 claimWindow);
    event ProgramSet(bytes32 indexed prog, bool allowed);

    error NotAssembly();
    error NotPartnership();
    error NotOperator();
    error NotMember();
    error NotEntitled(address who);
    error AlreadyAttested(address who);
    error WrongLetter();
    error UnknownProgram();
    error WrongState();
    error BadParams();
    error InArrears();
    error TooEarly();
    error FundShort();

    modifier onlyAssembly() {
        if (msg.sender != _s().assemblyAddr) revert NotAssembly();
        _;
    }

    function _s() private pure returns (WorkshopStorage storage $) {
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
            init.admin == address(0) || init.usdt == address(0) || init.partnership == address(0)
                || init.assemblyAddr == address(0)
        ) revert BadParams();
        __AccessControl_init();
        __Pausable_init();
        __ReentrancyGuard_init();
        _grantRole(DEFAULT_ADMIN_ROLE, init.admin);
        _grantRole(PAUSER_ROLE, init.pauser);
        WorkshopStorage storage $ = _s();
        $.usdt = IERC20(init.usdt);
        $.partnership = IPartnership(init.partnership);
        $.assemblyAddr = init.assemblyAddr;
        _setParams(init.bondBps, init.attestPeriod, init.attestQuorum, init.claimWindow);
        for (uint256 i; i < init.programs.length; ++i) {
            $.program[init.programs[i]] = true;
            emit ProgramSet(init.programs[i], true);
        }
    }

    // ── Buying and holding equipment ─────────────────────────────────────────

    function setOperator(address operator_) external onlyAssembly {
        _s().operator = operator_;
        emit OperatorSet(operator_);
    }

    /// @notice Release capital to a member to buy a described asset. The buyer's shares are locked
    ///         until other members attest that the asset exists.
    function purchase(address buyer, uint256 amount, bytes32 description) external onlyAssembly returns (uint256 id) {
        WorkshopStorage storage $ = _s();
        if (!$.partnership.isActive(buyer)) revert NotMember();
        id = ++$.assetCount;
        Asset storage a = $.assets[id];
        a.description = description;
        a.cost = amount;
        a.buyer = buyer;
        a.state = AssetState.Ordered;
        a.buyerLocked = true;
        $.partnership.releaseCapital(buyer, amount);
        $.partnership.setShareLock(buyer, true);
        emit Purchased(id, buyer, amount, description);
    }

    function recordPurchase(uint256 id, bytes32 receipt) external {
        Asset storage a = _s().assets[id];
        if (msg.sender != a.buyer || a.state != AssetState.Ordered) revert WrongState();
        a.receipt = receipt;
        a.state = AssetState.Received;
        emit PurchaseRecorded(id, receipt);
    }

    /// @notice Name the member who is to hold the asset. It takes effect when they post the bond.
    function moveCustody(uint256 id, address to) external onlyAssembly {
        WorkshopStorage storage $ = _s();
        Asset storage a = $.assets[id];
        if (a.state != AssetState.Received && a.state != AssetState.Held) revert WrongState();
        if (!$.partnership.isActive(to) || to == a.custodian) revert NotMember();
        a.pending = to;
        emit CustodyNamed(id, to);
    }

    /// @notice Take custody by posting the bond. The last custodian's bond is returned once
    ///         members attest the asset is in good order in the new hands.
    function acceptCustody(uint256 id) external nonReentrant whenNotPaused {
        WorkshopStorage storage $ = _s();
        Asset storage a = $.assets[id];
        if (msg.sender != a.pending) revert WrongState();
        uint256 bond = (a.cost * $.bondBps) / 10_000;
        _pull($, msg.sender, bond);
        $.bondOf[id][msg.sender] += bond;
        $.bondsHeld += bond;
        // The grounds for a slash stay with the custodian they arose under.
        if (a.custodian != address(0) && (a.flagged || overdue(id))) $.marked[id][a.custodian] = true;
        a.previous = a.custodian;
        a.custodian = msg.sender;
        a.pending = address(0);
        a.state = AssetState.Held;
        a.flagged = false;
        a.lastOkEpoch = uint64(epoch());
        emit CustodyAccepted(id, msg.sender, bond);
    }

    /// @notice Count members' signed attestations of an asset's condition for the current epoch.
    ///         Anyone may relay them. The custodian, and a buyer whose purchase is unconfirmed,
    ///         cannot attest.
    function submitAttestations(uint256 id, AttestLetter[] calldata letters) external {
        WorkshopStorage storage $ = _s();
        Asset storage a = $.assets[id];
        if (a.state != AssetState.Received && a.state != AssetState.Held) revert WrongState();
        uint256 e = epoch();
        Tally storage t = $.tallies[id][e];

        for (uint256 i; i < letters.length; ++i) {
            AttestLetter calldata l = letters[i];
            if (!$.program[l.prog]) revert UnknownProgram();
            SouspliLetter.Envelope memory env = SouspliLetter.verify(l.envelope);
            bytes32 man = SouspliLetter.attestManifestHash(
                l.prog,
                block.chainid,
                address($.partnership),
                id,
                e,
                l.condition == Condition.Ok ? "ok" : l.condition == Condition.Missing ? "missing" : "broken"
            );
            if (env.man != man) revert WrongLetter();
            address who = env.author;
            if (!$.partnership.isActive(who) || who == a.custodian || (a.buyerLocked && who == a.buyer)) {
                revert NotEntitled(who);
            }
            if (t.voiced[who]) revert AlreadyAttested(who);
            t.voiced[who] = true;
            if (l.condition == Condition.Ok) t.ok += 1;
            else t.bad += 1;
            emit Attested(id, e, who, l.condition, env.id);
        }

        if (t.ok >= $.attestQuorum) {
            a.lastOkEpoch = uint64(e);
            if (a.buyerLocked) {
                a.buyerLocked = false;
                $.partnership.setShareLock(a.buyer, false);
            }
            address prev = a.previous;
            if (prev != address(0) && !$.marked[id][prev]) {
                a.previous = address(0);
                uint256 bond = $.bondOf[id][prev];
                $.bondOf[id][prev] = 0;
                $.bondsHeld -= bond;
                _credit($, prev, bond);
                emit BondSettled(id, prev, 0, bond);
            }
            emit AssetConfirmed(id, e);
        }
        if (t.bad >= $.attestQuorum && !a.flagged) {
            a.flagged = true;
            emit AssetFlagged(id, e);
        }
    }

    /// @notice Slash part of a bond into the society's capital, and return the rest if the holder
    ///         no longer has custody or the society is wound up. Slashing needs a flagged asset or
    ///         a missed check.
    function settleBond(uint256 id, address holder, uint256 slash) external onlyAssembly nonReentrant {
        WorkshopStorage storage $ = _s();
        Asset storage a = $.assets[id];
        uint256 bond = $.bondOf[id][holder];
        if (slash > bond) revert BadParams();
        bool holds = holder == a.custodian;
        if (slash != 0 && !(holds ? a.flagged || overdue(id) : $.marked[id][holder])) revert WrongState();
        uint256 back;
        if (!holds || $.partnership.woundUp()) {
            back = bond - slash;
            if (holder == a.previous) a.previous = address(0);
        }
        // The decision settles the matter: the flag or the mark is spent.
        if (holds) a.flagged = false;
        else $.marked[id][holder] = false;
        $.bondOf[id][holder] = bond - slash - back;
        $.bondsHeld -= slash + back;
        if (back != 0) _credit($, holder, back);
        if (slash != 0) {
            $.usdt.safeTransfer(address($.partnership), slash);
            $.partnership.addCapital(slash);
        }
        emit BondSettled(id, holder, slash, back);
    }

    // ── Periods and units ────────────────────────────────────────────────────

    /// @notice Declare what an asset produced this period, in the society's own unit.
    /// @param unitFee   what using one unit costs, paid into the operating fund
    /// @param salePrice what an outsider pays for one released unit; it includes the fee
    function declareOutput(uint256 assetId, uint256 units_, uint256 unitFee, uint256 salePrice, bytes32 letter)
        external
        whenNotPaused
        returns (uint256 id)
    {
        WorkshopStorage storage $ = _s();
        if (msg.sender != $.operator) revert NotOperator();
        if ($.assets[assetId].state != AssetState.Held || $.partnership.woundUp()) revert WrongState();
        if (units_ == 0 || salePrice < unitFee || $.partnership.pastTotalShares(block.number - 1) == 0) {
            revert BadParams();
        }
        id = ++$.periodCount;
        Period storage p = $.periods[id];
        p.assetId = assetId;
        p.units = units_;
        p.unitFee = unitFee;
        p.salePrice = salePrice;
        p.snapshot = uint64(block.number - 1);
        p.claimBy = uint64(block.timestamp) + $.claimWindow;
        p.letter = letter;
        emit OutputDeclared(id, assetId, units_, unitFee, salePrice, letter);
    }

    /// @notice Take the caller's allotment of a period: units × shares / total shares.
    function claimUnits(uint256 period) external whenNotPaused returns (uint256 n) {
        WorkshopStorage storage $ = _s();
        Period storage p = $.periods[period];
        if (p.units == 0 || p.swept || $.allotted[period][msg.sender]) revert WrongState();
        if (!$.partnership.isActive(msg.sender)) revert NotMember();
        if ($.partnership.inArrears(msg.sender)) revert InArrears();
        $.allotted[period][msg.sender] = true;
        n = (p.units * $.partnership.pastShares(msg.sender, p.snapshot)) / $.partnership.pastTotalShares(p.snapshot);
        p.claimed += n;
        $.units[period][msg.sender] += n;
        emit UnitsAllotted(period, msg.sender, n);
    }

    /// @notice After the claim window, put unclaimed units up for sale on the society's account.
    /// @dev    Not while paused, and not until a full claim window after a pause is lifted.
    function sweep(uint256 period) external whenNotPaused {
        WorkshopStorage storage $ = _s();
        Period storage p = $.periods[period];
        if (p.units == 0 || p.swept) revert WrongState();
        if (block.timestamp <= p.claimBy || block.timestamp <= uint256($.resumedAt) + $.claimWindow) revert TooEarly();
        p.swept = true;
        uint256 n = p.units - p.claimed;
        if (n != 0) _release($, p, period, address(this), n);
    }

    /// @notice Use allotted units. The fee is paid now; the operator honours the event.
    function use(uint256 period, uint256 n) external nonReentrant whenNotPaused {
        WorkshopStorage storage $ = _s();
        $.units[period][msg.sender] -= n;
        uint256 fee = n * $.periods[period].unitFee;
        _pull($, msg.sender, fee);
        $.operatingFund += fee;
        emit UnitsUsed(period, msg.sender, n, false);
    }

    /// @notice Use units that were bought; their fee is already paid.
    function redeem(uint256 period, uint256 n) external whenNotPaused {
        _s().prepaid[period][msg.sender] -= n;
        emit UnitsUsed(period, msg.sender, n, true);
    }

    function transferUnits(uint256 period, address to, uint256 n) external whenNotPaused {
        WorkshopStorage storage $ = _s();
        if (to == address(0)) revert BadParams();
        $.units[period][msg.sender] -= n;
        $.units[period][to] += n;
        emit UnitsTransferred(period, msg.sender, to, n);
    }

    /// @notice Put allotted units up for sale. Sale money is shared among those who released
    ///         units to this period, in proportion to units released.
    function release(uint256 period, uint256 n) external whenNotPaused {
        WorkshopStorage storage $ = _s();
        if (n == 0) revert BadParams();
        $.units[period][msg.sender] -= n;
        _release($, $.periods[period], period, msg.sender, n);
    }

    /// @notice Buy released units at the sale price. Anyone may.
    function buy(uint256 period, uint256 n) external nonReentrant whenNotPaused {
        WorkshopStorage storage $ = _s();
        Period storage p = $.periods[period];
        if (n == 0 || n > p.released - p.sold) revert BadParams();
        uint256 cost = n * p.salePrice;
        _pull($, msg.sender, cost);
        uint256 fee = n * p.unitFee;
        $.operatingFund += fee;
        p.accPerReleased += ((cost - fee) * ACC) / p.released;
        $.unsettledSales += cost - fee;
        p.sold += n;
        $.prepaid[period][msg.sender] += n;
        emit UnitsBought(period, msg.sender, n, cost);
    }

    /// @notice Move a releaser's share of a period's sale money to their credit. For the
    ///         society's own released units (`who` is this contract) it is split by share.
    function settleSale(uint256 period, address who) external nonReentrant {
        WorkshopStorage storage $ = _s();
        uint256 amount = _settleSale($, $.periods[period], period, who);
        if (who == address(this) && amount != 0) {
            $.totalCredit -= amount;
            $.credit[who] -= amount;
            $.usdt.safeTransfer(address($.partnership), amount);
            $.partnership.distribute(amount);
        }
    }

    // ── Running costs ────────────────────────────────────────────────────────

    /// @notice Claim an expense against the operating fund. It is paid by decision.
    function claimExpense(uint256 amount, bytes32 receipt) external returns (uint256 id) {
        WorkshopStorage storage $ = _s();
        if (!$.partnership.isActive(msg.sender)) revert NotMember();
        if (amount == 0) revert BadParams();
        $.expenses.push(Expense(msg.sender, amount, receipt, false));
        id = $.expenses.length; // numbered from 1, like assets and periods
        emit ExpenseClaimed(id, msg.sender, amount, receipt);
    }

    function payExpense(uint256 id) external onlyAssembly {
        WorkshopStorage storage $ = _s();
        Expense storage x = $.expenses[id - 1];
        if (x.paid) revert WrongState();
        if (x.amount > $.operatingFund) revert FundShort();
        x.paid = true;
        $.operatingFund -= x.amount;
        _credit($, x.claimant, x.amount);
        emit ExpensePaid(id, x.claimant, x.amount);
    }

    /// @dev The Partnership has already transferred `amount` (assessments).
    function topUp(uint256 amount) external {
        WorkshopStorage storage $ = _s();
        if (msg.sender != address($.partnership)) revert NotPartnership();
        $.operatingFund += amount;
        emit FundToppedUp(amount);
    }

    /// @notice Once the society is wound up, split what is left of the operating fund by share.
    function closeOut() external nonReentrant {
        WorkshopStorage storage $ = _s();
        if (!$.partnership.woundUp()) revert WrongState();
        uint256 amount = $.operatingFund;
        $.operatingFund = 0;
        $.usdt.safeTransfer(address($.partnership), amount);
        $.partnership.distribute(amount);
    }

    function collect() external nonReentrant returns (uint256 amount) {
        WorkshopStorage storage $ = _s();
        amount = $.credit[msg.sender];
        $.credit[msg.sender] = 0;
        $.totalCredit -= amount;
        if (amount != 0) $.usdt.safeTransfer(msg.sender, amount);
        emit Collected(msg.sender, amount);
    }

    // ── Admin ────────────────────────────────────────────────────────────────

    function setParams(uint16 bondBps_, uint32 attestPeriod_, uint16 attestQuorum_, uint32 claimWindow_)
        external
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        _setParams(bondBps_, attestPeriod_, attestQuorum_, claimWindow_);
    }

    function setProgram(bytes32 prog, bool allowed) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _s().program[prog] = allowed;
        emit ProgramSet(prog, allowed);
    }

    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _s().resumedAt = uint64(block.timestamp);
        _unpause();
    }

    // ── Views ────────────────────────────────────────────────────────────────

    /// @notice The attestation epoch now: a letter must name it.
    function epoch() public view returns (uint256) {
        WorkshopStorage storage $ = _s();
        return $.epochAnchorNumber + (block.timestamp - $.epochAnchorTime) / $.attestPeriod;
    }

    /// @notice True when a held asset has gone a whole epoch without a quorum of "ok".
    function overdue(uint256 id) public view returns (bool) {
        Asset storage a = _s().assets[id];
        return a.state == AssetState.Held && epoch() > uint256(a.lastOkEpoch) + 1;
    }

    function asset(uint256 id) external view returns (Asset memory) {
        return _s().assets[id];
    }

    function bondOf(uint256 id, address holder) external view returns (uint256) {
        return _s().bondOf[id][holder];
    }

    function tally(uint256 id, uint256 e) external view returns (uint32 ok, uint32 bad) {
        Tally storage t = _s().tallies[id][e];
        return (t.ok, t.bad);
    }

    function period(uint256 id) external view returns (Period memory) {
        return _s().periods[id];
    }

    /// @return allotted units with the fee still due, bought units, units released for sale
    function unitsOf(uint256 id, address who) external view returns (uint256, uint256, uint256) {
        WorkshopStorage storage $ = _s();
        return ($.units[id][who], $.prepaid[id][who], $.releasedOf[id][who]);
    }

    function expense(uint256 id) external view returns (Expense memory) {
        return _s().expenses[id - 1];
    }

    function creditOf(address who) external view returns (uint256) {
        return _s().credit[who];
    }

    function counts() external view returns (uint256 assets, uint256 periods, uint256 expenses) {
        WorkshopStorage storage $ = _s();
        return ($.assetCount, $.periodCount, $.expenses.length);
    }

    /// @notice The buckets that add up to the USDT this contract holds (less rounding dust).
    function totals()
        external
        view
        returns (uint256 operatingFund, uint256 bondsHeld, uint256 unsettledSales, uint256 totalCredit)
    {
        WorkshopStorage storage $ = _s();
        return ($.operatingFund, $.bondsHeld, $.unsettledSales, $.totalCredit);
    }

    function isProgram(bytes32 prog) external view returns (bool) {
        return _s().program[prog];
    }

    function config()
        external
        view
        returns (
            address usdt,
            address partnership,
            address assemblyAddr,
            address operator,
            uint16 bondBps,
            uint32 attestPeriod,
            uint16 attestQuorum,
            uint32 claimWindow
        )
    {
        WorkshopStorage storage $ = _s();
        return (
            address($.usdt),
            address($.partnership),
            $.assemblyAddr,
            $.operator,
            $.bondBps,
            $.attestPeriod,
            $.attestQuorum,
            $.claimWindow
        );
    }

    /// @notice The manifest hash an attestation letter must carry right now.
    function expectedManifest(uint256 id, bytes32 prog, Condition c) external view returns (bytes32) {
        return SouspliLetter.attestManifestHash(
            prog,
            block.chainid,
            address(_s().partnership),
            id,
            epoch(),
            c == Condition.Ok ? "ok" : c == Condition.Missing ? "missing" : "broken"
        );
    }

    // ── Internals ────────────────────────────────────────────────────────────

    function _pull(WorkshopStorage storage $, address from, uint256 amount) private {
        uint256 before = $.usdt.balanceOf(address(this));
        $.usdt.safeTransferFrom(from, address(this), amount);
        if ($.usdt.balanceOf(address(this)) - before != amount) revert BadParams();
    }

    function _credit(WorkshopStorage storage $, address who, uint256 amount) private {
        $.credit[who] += amount;
        $.totalCredit += amount;
    }

    function _release(WorkshopStorage storage $, Period storage p, uint256 id, address who, uint256 n) private {
        _settleSale($, p, id, who);
        $.releasedOf[id][who] += n;
        p.released += n;
        emit UnitsReleased(id, who, n);
    }

    function _settleSale(WorkshopStorage storage $, Period storage p, uint256 id, address who)
        private
        returns (uint256 amount)
    {
        uint256 acc = p.accPerReleased;
        amount = ($.releasedOf[id][who] * (acc - $.accPaid[id][who])) / ACC;
        $.accPaid[id][who] = acc;
        if (amount != 0) {
            $.unsettledSales -= amount;
            _credit($, who, amount);
            emit SaleSettled(id, who, amount);
        }
    }

    function _setParams(uint16 bondBps_, uint32 attestPeriod_, uint16 attestQuorum_, uint32 claimWindow_) private {
        if (bondBps_ > 10_000 || attestQuorum_ == 0 || attestQuorum_ > 10) revert BadParams();
        if (attestPeriod_ < 10 minutes || attestPeriod_ > 366 days) revert BadParams();
        if (claimWindow_ < 5 minutes || claimWindow_ > 90 days) revert BadParams();
        WorkshopStorage storage $ = _s();
        if ($.attestPeriod != 0 && $.attestPeriod != attestPeriod_) {
            // Keep the current epoch's number and start it afresh at the new length.
            $.epochAnchorNumber = uint64(epoch());
            $.epochAnchorTime = uint64(block.timestamp);
        }
        $.bondBps = bondBps_;
        $.attestPeriod = attestPeriod_;
        $.attestQuorum = attestQuorum_;
        $.claimWindow = claimWindow_;
        emit ParamsSet(bondBps_, attestPeriod_, attestQuorum_, claimWindow_);
    }
}
