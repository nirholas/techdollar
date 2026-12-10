// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {TechDollar} from "../../src/TechDollar.sol";
import {VaultEngine} from "../../src/VaultEngine.sol";
import {LiquidationAuction} from "../../src/LiquidationAuction.sol";
import {PegStabilityModule} from "../../src/PegStabilityModule.sol";
import {SavingsTechDollar} from "../../src/SavingsTechDollar.sol";

import {MockStockToken} from "../mocks/MockStockToken.sol";
import {MockPriceSource} from "../mocks/MockPriceSource.sol";
import {MockUsdg} from "../mocks/MockUsdg.sol";

/// @notice Drives the whole protocol with random sequences of every user-facing action: deposits,
///         withdrawals, mints, repayments, flags, liquidations, auction takes and redos, peg module
///         swaps, savings deposits and redemptions, price moves, halts and the passage of time.
/// @dev Every call goes through the entry point a user or keeper would use, signed by one of a fixed
///      set of actors, so the invariant contract can sum state over every account that could hold
///      any of it. Inputs are bounded to the region where calls usually succeed. Calls that still
///      revert are caught and counted, because a revert is a valid outcome and must leave no trace
///      in the books.
contract ProtocolHandler is Test {
    TechDollar internal immutable techd;
    VaultEngine internal immutable engine;
    LiquidationAuction internal immutable auction;
    PegStabilityModule internal immutable psm;
    SavingsTechDollar internal immutable savings;
    MockPriceSource internal immutable oracle;
    MockUsdg internal immutable usdg;
    MockStockToken internal immutable nvda;

    address[] internal actors;

    /// @notice Every NVDA share this handler ever created. All of it must still be somewhere.
    uint256 public ghostNvdaMinted;
    /// @notice Handler calls made: the bound on how much rounding dust the books may have collected.
    uint256 public ghostCalls;
    /// @notice The highest rate accumulator observed so far. The accumulator may never go down.
    uint256 public ghostMaxRate = 1e27;

    /// @notice Post-conditions checked inside a call. Recorded rather than asserted, because a revert
    ///         inside a handler is discarded by the fuzzer and would hide the failure.
    uint256 public violations;
    string public firstViolation;

    mapping(bytes32 => uint256) public succeeded;
    mapping(bytes32 => uint256) public reverted;

    constructor(
        TechDollar techd_,
        VaultEngine engine_,
        LiquidationAuction auction_,
        PegStabilityModule psm_,
        SavingsTechDollar savings_,
        MockPriceSource oracle_,
        MockUsdg usdg_,
        MockStockToken nvda_
    ) {
        techd = techd_;
        engine = engine_;
        auction = auction_;
        psm = psm_;
        savings = savings_;
        oracle = oracle_;
        usdg = usdg_;
        nvda = nvda_;

        for (uint256 i; i < 4; ++i) {
            address actor = makeAddr(string.concat("actor-", vm.toString(i)));
            actors.push(actor);
            vm.startPrank(actor);
            techd.approve(address(engine), type(uint256).max);
            techd.approve(address(auction), type(uint256).max);
            techd.approve(address(savings), type(uint256).max);
            usdg.approve(address(psm), type(uint256).max);
            nvda.approve(address(engine), type(uint256).max);
            vm.stopPrank();
        }
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function actorAt(uint256 i) external view returns (address) {
        return actors[i];
    }

    modifier counted() {
        ++ghostCalls;
        _;
        (uint128 rate,,,,,,,,,,,,) = engine.ilks(address(nvda));
        if (rate < ghostMaxRate) _violate("the rate accumulator went down");
        else ghostMaxRate = rate;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _record(bytes32 action, bool ok) internal {
        if (ok) ++succeeded[action];
        else ++reverted[action];
    }

    function _violate(string memory why) internal {
        if (violations == 0) firstViolation = why;
        ++violations;
    }

    function _dust() internal view returns (uint256 dust) {
        (,,, dust,,,,,,,,,) = engine.ilks(address(nvda));
    }

    /// @dev Dollars come from the peg module, never from `deal`, so the module's debt and reserves
    ///      stay inside the books the invariants check.
    function _fundDollars(address who, uint256 amount) internal returns (bool) {
        uint256 have = techd.balanceOf(who);
        if (have >= amount) return true;
        uint256 usdgAmount = (amount - have) / 1e12 + 1;
        if (psm.outstanding() + usdgAmount * 1e12 > psm.ceiling()) return false;
        usdg.mint(who, usdgAmount);
        vm.prank(who);
        try psm.sell(usdgAmount, who) {
            return true;
        } catch {
            return false;
        }
    }

    /// @dev A position the engine just accepted must be safe at the price it was accepted at.
    function _checkSafe(address who, string memory why) internal {
        (,,, bool priceOk,, bool safe,,) = engine.inspect(address(nvda), who);
        if (priceOk && !safe) _violate(why);
    }

    // -----------------------------------------------------------------------------------------
    // positions
    // -----------------------------------------------------------------------------------------

    function deposit(uint256 actorSeed, uint256 shares) external counted {
        if (nvda.paused()) return;
        address who = _actor(actorSeed);
        shares = bound(shares, 1e18, 500e18);
        nvda.mint(who, shares);
        ghostNvdaMinted += shares;
        vm.prank(who);
        try engine.deposit(address(nvda), shares, who) {
            _record("deposit", true);
        } catch {
            _record("deposit", false);
        }
    }

    function withdraw(uint256 actorSeed, uint256 shares) external counted {
        address who = _actor(actorSeed);
        (uint128 collateral,,,) = engine.positions(address(nvda), who);
        if (collateral == 0) return;
        shares = bound(shares, 1, collateral);
        vm.prank(who);
        try engine.withdraw(address(nvda), shares, who) {
            _record("withdraw", true);
            _checkSafe(who, "a withdrawal left an unsafe position behind");
        } catch {
            _record("withdraw", false);
        }
    }

    function mint(uint256 actorSeed, uint256 amount) external counted {
        address who = _actor(actorSeed);
        uint256 room = engine.maxMintable(address(nvda), who);
        uint256 dust = _dust();
        if (room < dust) return;
        amount = bound(amount, dust, room);
        vm.prank(who);
        try engine.mint(address(nvda), amount, who) {
            _record("mint", true);
            _checkSafe(who, "a mint left an unsafe position behind");
            if (engine.totalDebt() > engine.globalDebtCeiling()) {
                _violate("a mint pushed debt past the global ceiling");
            }
        } catch {
            _record("mint", false);
        }
    }

    function repay(uint256 payerSeed, uint256 ownerSeed, uint256 amount, bool full) external counted {
        address payer = _actor(payerSeed);
        address owner = _actor(ownerSeed);
        uint256 debt = engine.debtOf(address(nvda), owner);
        if (debt == 0) return;
        uint256 dust = _dust();
        // Either clear the position or leave at least the dust floor behind: anything in between is
        // a guaranteed revert and teaches the fuzzer nothing.
        if (full || debt < 2 * dust) amount = debt;
        else amount = bound(amount, 1, debt - dust);
        if (!_fundDollars(payer, amount)) return;
        vm.prank(payer);
        try engine.repay(address(nvda), amount, owner) {
            _record("repay", true);
        } catch {
            _record("repay", false);
        }
    }

    // -----------------------------------------------------------------------------------------
    // liquidation
    // -----------------------------------------------------------------------------------------

    function flag(uint256 keeperSeed, uint256 ownerSeed) external counted {
        address owner = _actor(ownerSeed);
        vm.prank(_actor(keeperSeed));
        try engine.flag(address(nvda), owner) {
            _record("flag", true);
        } catch {
            _record("flag", false);
        }
    }

    function unflag(uint256 callerSeed, uint256 ownerSeed) external counted {
        address owner = _actor(ownerSeed);
        vm.prank(_actor(callerSeed));
        try engine.unflag(address(nvda), owner) {
            _record("unflag", true);
        } catch {
            _record("unflag", false);
        }
    }

    function liquidate(uint256 keeperSeed, uint256 ownerSeed) external counted {
        address owner = _actor(ownerSeed);
        vm.prank(_actor(keeperSeed));
        try engine.liquidate(address(nvda), owner) {
            _record("liquidate", true);
        } catch {
            _record("liquidate", false);
        }
    }

    function take(uint256 bidderSeed, uint256 idSeed, uint256 maxCollateral) external counted {
        uint256 count = auction.auctionCount();
        if (count == 0) return;
        uint256 id = (idSeed % count) + 1;
        (, uint256 lot, uint256 tab, uint256 current, bool expired, bool halted,) = auction.inspect(id);
        if (lot == 0 || tab == 0 || expired || halted || current == 0) return;
        maxCollateral = bound(maxCollateral, 1, lot);
        uint256 cost = (maxCollateral * current + 1e18 - 1) / 1e18;
        if (cost > tab) cost = tab;
        address bidder = _actor(bidderSeed);
        if (!_fundDollars(bidder, cost)) return;
        vm.prank(bidder);
        try auction.take(id, maxCollateral, current, bidder) {
            _record("take", true);
        } catch {
            _record("take", false);
        }
    }

    function redo(uint256 idSeed) external counted {
        uint256 count = auction.auctionCount();
        if (count == 0) return;
        try auction.redo((idSeed % count) + 1) {
            _record("redo", true);
        } catch {
            _record("redo", false);
        }
    }

    function settle() external counted {
        engine.settle();
        _record("settle", true);
    }

    // -----------------------------------------------------------------------------------------
    // peg module and savings
    // -----------------------------------------------------------------------------------------

    function psmSell(uint256 actorSeed, uint256 usdgAmount) external counted {
        address who = _actor(actorSeed);
        usdgAmount = bound(usdgAmount, 1, 200_000e6);
        if (psm.outstanding() + usdgAmount * 1e12 > psm.ceiling()) return;
        usdg.mint(who, usdgAmount);
        vm.prank(who);
        try psm.sell(usdgAmount, who) {
            _record("psmSell", true);
        } catch {
            _record("psmSell", false);
        }
    }

    function psmBuy(uint256 actorSeed, uint256 usdgAmount) external counted {
        address who = _actor(actorSeed);
        uint256 affordable = techd.balanceOf(who) / 1e12;
        uint256 redeemable = psm.outstanding() / 1e12;
        uint256 cap = affordable < redeemable ? affordable : redeemable;
        if (cap == 0) return;
        usdgAmount = bound(usdgAmount, 1, cap);
        vm.prank(who);
        try psm.buy(usdgAmount, who) {
            _record("psmBuy", true);
        } catch {
            _record("psmBuy", false);
        }
    }

    function save(uint256 actorSeed, uint256 amount) external counted {
        address who = _actor(actorSeed);
        uint256 balance = techd.balanceOf(who);
        if (balance == 0) return;
        amount = bound(amount, 1, balance);
        vm.prank(who);
        try savings.deposit(amount, who) {
            _record("save", true);
        } catch {
            _record("save", false);
        }
    }

    function unsave(uint256 actorSeed, uint256 shares) external counted {
        address who = _actor(actorSeed);
        uint256 held = savings.balanceOf(who);
        if (held == 0) return;
        shares = bound(shares, 1, held);
        vm.prank(who);
        try savings.redeem(shares, who, who) {
            _record("unsave", true);
        } catch {
            _record("unsave", false);
        }
    }

    // -----------------------------------------------------------------------------------------
    // the world
    // -----------------------------------------------------------------------------------------

    /// @dev $40 to $400 a share: wide enough to push healthy positions under water and back.
    function movePrice(uint256 usd) external counted {
        oracle.setPrice(address(nvda), bound(usd, 40, 400) * 1e8, 18);
        _record("movePrice", true);
    }

    /// @dev Halts are rarer than price moves in the real market, and a halt that never lifts would
    ///      freeze every collateral path for the rest of the run, so lifting is three times likelier.
    function setHalt(uint256 seed) external counted {
        nvda.setPaused(seed % 4 == 0);
        _record("setHalt", true);
    }

    function passTime(uint256 secondsAhead) external counted {
        skip(bound(secondsAhead, 1, 30 days));
        _record("passTime", true);
    }
}
