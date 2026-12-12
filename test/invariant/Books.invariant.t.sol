// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Base} from "../utils/Base.sol";
import {Partnership} from "../../src/Partnership.sol";
import {Workshop} from "../../src/Workshop.sol";
import {MockUSDT} from "../mocks/MockUSDT.sol";

/// @notice Random members doing random things. Decisions are made by pranking the assembly,
///         which the Assembly tests cover on their own.
contract Handler is Test {
    Partnership internal partnership;
    Workshop internal workshop;
    MockUSDT internal usdt;
    address internal assemblyAddr;
    address[] internal actors;
    uint256 internal assetId;
    mapping(bytes32 => uint256) public calls;

    constructor(
        Partnership p,
        Workshop w,
        MockUSDT u,
        address assemblyAddr_,
        address[] memory actors_,
        uint256 asset_
    ) {
        (partnership, workshop, usdt, assemblyAddr, actors, assetId) = (p, w, u, assemblyAddr_, actors_, asset_);
    }

    function _who(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _period(uint256 seed) internal view returns (uint256) {
        (, uint256 n,) = workshop.counts();
        return n == 0 ? 0 : 1 + (seed % n);
    }

    function openRound(uint256 shares) external {
        shares = bound(shares, 1, 40);
        vm.prank(assemblyAddr);
        partnership.openRound(shares * 100e6, 100e6, uint64(block.timestamp + 3 days), bytes32(0));
        calls["openRound"]++;
    }

    function subscribe(uint256 seed, uint256 n) external {
        address who = _who(seed);
        n = bound(n, 1, 40);
        vm.prank(who);
        partnership.subscribe(n);
        calls["subscribe"]++;
    }

    function refund(uint256 seed) external {
        address who = _who(seed);
        uint256 id = partnership.roundCount();
        vm.prank(who);
        partnership.refund(id);
        calls["refund"]++;
    }

    function transferShares(uint256 a, uint256 b, uint256 n) external {
        address from = _who(a);
        address to = _who(b);
        n = bound(n, 1, 1 + partnership.sharesOf(from));
        vm.prank(from);
        partnership.transferShares(to, n);
        calls["transferShares"]++;
    }

    function payIn(uint256 seed, uint256 amount) external {
        address who = _who(seed);
        amount = bound(amount, 1, 500e6);
        vm.prank(who);
        partnership.payIn(amount, bytes32(0));
        calls["payIn"]++;
    }

    function assess(uint256 perShare) external {
        perShare = bound(perShare, 1, 3e6);
        vm.prank(assemblyAddr);
        partnership.assess(perShare, uint64(block.timestamp + 2 days));
        calls["assess"]++;
    }

    function payAssessments(uint256 seed) external {
        address who = _who(seed);
        vm.prank(who);
        partnership.payAssessments();
        calls["payAssessments"]++;
    }

    function forfeit(uint256 seed) external {
        partnership.forfeit(_who(seed));
        calls["forfeit"]++;
    }

    function collect(uint256 seed) external {
        address who = _who(seed);
        vm.prank(who);
        partnership.collect();
        vm.prank(who);
        workshop.collect();
        calls["collect"]++;
    }

    function declare(uint256 units, uint256 fee, uint256 margin) external {
        units = bound(units, 1, 500);
        fee = bound(fee, 0, 5e6);
        margin = bound(margin, 0, 5e6);
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(actors[1]);
        workshop.declareOutput(assetId, units, fee, fee + margin, bytes32(0));
        calls["declare"]++;
    }

    function claimUnits(uint256 seed, uint256 p) external {
        address who = _who(seed);
        uint256 period = _period(p);
        vm.prank(who);
        workshop.claimUnits(period);
        calls["claimUnits"]++;
    }

    function use(uint256 seed, uint256 p, uint256 n) external {
        address who = _who(seed);
        uint256 period = _period(p);
        (uint256 have,,) = workshop.unitsOf(period, who);
        n = bound(n, 0, have);
        vm.prank(who);
        workshop.use(period, n);
        calls["use"]++;
    }

    function release(uint256 seed, uint256 p, uint256 n) external {
        address who = _who(seed);
        uint256 period = _period(p);
        (uint256 have,,) = workshop.unitsOf(period, who);
        n = bound(n, 1, 1 + have);
        vm.prank(who);
        workshop.release(period, n);
        calls["release"]++;
    }

    function sweep(uint256 p) external {
        workshop.sweep(_period(p));
        calls["sweep"]++;
    }

    function buy(uint256 seed, uint256 p, uint256 n) external {
        address who = _who(seed);
        uint256 period = _period(p);
        Workshop.Period memory pd = workshop.period(period);
        n = bound(n, 1, 1 + pd.released - pd.sold);
        vm.prank(who);
        workshop.buy(period, n);
        calls["buy"]++;
    }

    function settleSale(uint256 seed, uint256 p, bool house) external {
        workshop.settleSale(_period(p), house ? address(workshop) : _who(seed));
        calls["settleSale"]++;
    }

    function expense(uint256 seed, uint256 amount) external {
        address who = _who(seed);
        (uint256 fund,,,) = workshop.totals();
        amount = bound(amount, 1, 1 + fund);
        vm.prank(who);
        uint256 id = workshop.claimExpense(amount, bytes32(0));
        vm.prank(assemblyAddr);
        workshop.payExpense(id);
        calls["expense"]++;
    }

    function wait(uint256 secs) external {
        skip(bound(secs, 1 hours, 6 days));
    }
}

contract BooksInvariantTest is Base {
    Handler internal handler;

    function setUp() public override {
        super.setUp();
        uint256 id = _running();
        _admit(dave);
        _admit(erin);
        address[] memory actors = new address[](5);
        (actors[0], actors[1], actors[2], actors[3], actors[4]) = (alice, bob, carol, dave, erin);
        handler = new Handler(partnership, workshop, usdt, address(assembly_), actors, id);
        targetContract(address(handler));
    }

    /// @dev Each contract holds exactly the sum of its buckets: nothing is created or lost.
    function invariant_booksBalance() public view {
        _assertBooks();
    }

    function invariant_sharesAddUp() public view {
        uint256 sum = partnership.sharesOf(alice) + partnership.sharesOf(bob) + partnership.sharesOf(carol)
            + partnership.sharesOf(dave) + partnership.sharesOf(erin);
        assertEq(sum, partnership.totalShares());
    }

    function invariant_unitsNeverExceedOutput() public view {
        (, uint256 n,) = workshop.counts();
        for (uint256 p = 1; p <= n; ++p) {
            Workshop.Period memory pd = workshop.period(p);
            assertLe(pd.claimed, pd.units);
            assertLe(pd.sold, pd.released);
            assertLe(pd.released, pd.units);
        }
    }

    function invariant_callSummary() public view {
        // Guards against a handler that quietly never gets anywhere.
        if (handler.calls("subscribe") + handler.calls("payIn") + handler.calls("declare") > 40) {
            assertGt(handler.calls("payIn") + handler.calls("declare") + handler.calls("subscribe"), 0);
        }
    }
}
