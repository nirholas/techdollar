// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {StdInvariant} from "forge-std/StdInvariant.sol";

import {Base} from "../Base.t.sol";
import {ProtocolHandler} from "./ProtocolHandler.sol";

/// @notice Stateful invariants over the full protocol: the vault engine, the liquidation auction,
///         the peg stability module and the savings vault, driven together by `ProtocolHandler`.
/// @dev The unit suites prove each path does what it says. This suite proves that no ordering of
///      those paths, under moving prices, halts and compounding interest, can break the books. The
///      central one is the balance sheet: every TECHDOLLAR in circulation, plus every dollar of
///      surplus the engine may still mint, is matched by debt someone owes or by bad debt the engine
///      has recognised. If that ever fails, dollars exist that nothing backs.
contract ProtocolInvariantTest is StdInvariant, Base {
    uint256 internal constant MAX_RATE_ROUNDING_PER_CALL = 4;

    ProtocolHandler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new ProtocolHandler(techd, engine, auction, psm, savings, oracle, usdg, nvda);

        bytes4[] memory selectors = new bytes4[](17);
        selectors[0] = ProtocolHandler.deposit.selector;
        selectors[1] = ProtocolHandler.withdraw.selector;
        selectors[2] = ProtocolHandler.mint.selector;
        selectors[3] = ProtocolHandler.repay.selector;
        selectors[4] = ProtocolHandler.flag.selector;
        selectors[5] = ProtocolHandler.unflag.selector;
        selectors[6] = ProtocolHandler.liquidate.selector;
        selectors[7] = ProtocolHandler.take.selector;
        selectors[8] = ProtocolHandler.redo.selector;
        selectors[9] = ProtocolHandler.settle.selector;
        selectors[10] = ProtocolHandler.psmSell.selector;
        selectors[11] = ProtocolHandler.psmBuy.selector;
        selectors[12] = ProtocolHandler.save.selector;
        selectors[13] = ProtocolHandler.unsave.selector;
        selectors[14] = ProtocolHandler.movePrice.selector;
        selectors[15] = ProtocolHandler.setHalt.selector;
        selectors[16] = ProtocolHandler.passTime.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @notice Circulating dollars plus unminted surplus never exceed what is owed plus recognised
    ///         bad debt. Every rounding step in the engine rounds in the protocol's favour, so the
    ///         gap can only open toward overcollateralisation, and only by rounding dust.
    function invariant_every_dollar_is_backed_by_debt_or_recognised_bad_debt() public view {
        uint256 liabilities = techd.totalSupply() + engine.surplus();
        uint256 claims = engine.totalDebt() + engine.badDebt();
        assertLe(liabilities, claims, "dollars exist that no debt and no recognised bad debt accounts for");
        assertLe(
            claims - liabilities,
            handler.ghostCalls() * MAX_RATE_ROUNDING_PER_CALL,
            "the books drifted by more than rounding"
        );
    }

    /// @notice The collateral's normalized debt is exactly the sum of its positions'.
    function invariant_ilk_debt_is_the_sum_of_position_debt() public view {
        (, uint128 ilkNormalized,,,,,,,,,,,) = engine.ilks(address(nvda));
        uint256 sum;
        for (uint256 i; i < handler.actorCount(); ++i) {
            (, uint128 normalized,,) = engine.positions(address(nvda), handler.actorAt(i));
            sum += normalized;
        }
        assertEq(ilkNormalized, sum, "ilk normalized debt drifted from its positions");
    }

    /// @notice The engine holds exactly the collateral its positions record, the auction house holds
    ///         exactly what its live auctions are selling, and no share was created or lost.
    function invariant_collateral_is_conserved_and_fully_accounted() public view {
        uint256 positionsTotal;
        uint256 walletsTotal;
        for (uint256 i; i < handler.actorCount(); ++i) {
            address actor = handler.actorAt(i);
            (uint128 collateral,,,) = engine.positions(address(nvda), actor);
            positionsTotal += collateral;
            walletsTotal += nvda.balanceOf(actor);
        }
        assertEq(nvda.balanceOf(address(engine)), positionsTotal, "engine collateral differs from its positions");

        uint256 lots;
        for (uint256 id = 1; id <= auction.auctionCount(); ++id) {
            (,,,,,, uint128 lot,,,,) = auction.auctions(id);
            lots += lot;
        }
        assertEq(nvda.balanceOf(address(auction)), lots, "auction house collateral differs from its live lots");

        assertEq(walletsTotal + positionsTotal + lots, handler.ghostNvdaMinted(), "collateral was created or destroyed");
    }

    /// @notice The peg module can always redeem every dollar it minted, and its own count of those
    ///         dollars is the debt the engine books against it.
    function invariant_the_peg_module_is_fully_reserved() public view {
        assertGe(usdg.balanceOf(address(psm)) * 1e12, psm.outstanding(), "peg module under-reserved");
        assertEq(psm.outstanding(), engine.moduleDebt(), "peg module and engine disagree on module debt");
    }

    /// @notice A flag lives only on a position that still has debt, and always names who set it.
    ///         A position with debt never sits below the dust floor.
    function invariant_flags_and_dust_are_consistent() public view {
        (uint128 rate,,, uint128 dust,,,,,,,,,) = engine.ilks(address(nvda));
        for (uint256 i; i < handler.actorCount(); ++i) {
            (, uint128 normalized, uint64 flaggedAt, address flagger) =
                engine.positions(address(nvda), handler.actorAt(i));
            if (flaggedAt != 0) {
                assertGt(normalized, 0, "a flag outlived the debt it was raised on");
                assertTrue(flagger != address(0), "a flag with no flagger");
            } else {
                assertEq(flagger, address(0), "a flagger recorded without a flag");
            }
            if (normalized != 0) {
                uint256 debt = (uint256(normalized) * rate + RAY - 1) / RAY;
                assertGe(debt, dust, "a position with debt sits below the dust floor");
            }
        }
    }

    /// @notice Post-conditions checked inside handler calls: every accepted mint and withdrawal left
    ///         a safe position, no mint crossed the global ceiling, and the rate never fell.
    function invariant_no_in_call_postcondition_failed() public view {
        assertEq(handler.violations(), 0, handler.firstViolation());
    }

    /// @notice Shows how much of each path the fuzzer actually exercised, so a green run is not
    ///         mistaken for coverage. Run with `-vv` to see it.
    function invariant_call_summary() public {
        string[17] memory names = [
            "deposit",
            "withdraw",
            "mint",
            "repay",
            "flag",
            "unflag",
            "liquidate",
            "take",
            "redo",
            "settle",
            "psmSell",
            "psmBuy",
            "save",
            "unsave",
            "movePrice",
            "setHalt",
            "passTime"
        ];
        for (uint256 i; i < names.length; ++i) {
            bytes32 key = bytes32(bytes(names[i]));
            emit log_named_string(
                names[i],
                string.concat(
                    vm.toString(handler.succeeded(key)), " ok / ", vm.toString(handler.reverted(key)), " reverted"
                )
            );
        }
    }
}
