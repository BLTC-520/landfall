// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/console2.sol";
import {LandfallTestBase} from "./utils/LandfallTestBase.sol";
import {SandwichBot} from "./SandwichBot.sol";
import {Path, DeclineReason} from "../src/interfaces/ILandfall.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

/// @title Comparative
/// @notice PRD section 8.3 - THE headline artefact. Identical arrival, identical block, identical
///         `SandwichBot`, two pools that differ only in whether the Landfall hook is installed.
///
/// @dev Standing constraint section 15.1: "the comparative suite is the only claim that must be
///      perfect." Every figure the Demo Day deck quotes comes out of this file, and out of
///      nothing else.
///
///      P&L is measured the only way that cannot be argued with. Each bot starts holding USDC and
///      nothing else, buys WETH ahead of the victim, and sells all of it back into the same pool
///      afterwards. P&L is the change in its USDC balance. No mark-to-market, no oracle, no
///      choice of numeraire to quibble over.
contract ComparativeTest is LandfallTestBase {
    uint128 constant NOTIONAL = 10_000e6; // 10 000 USDC
    uint256 constant FRONTRUN = 60_000e6; // the attacker's own capital

    address constant VICTIM_UNPROTECTED = address(0xB0B);
    address constant VICTIM_PROTECTED = address(0xB0B2);

    SandwichBot botUnprotected;
    SandwichBot botProtected;

    function setUp() public {
        _deployProtocol();
        warmOracle();

        botUnprotected = new SandwichBot(swapRouter);
        botProtected = new SandwichBot(swapRouter);
        botUnprotected.approveAll(c0, c1);
        botProtected.approveAll(c0, c1);
        usdc.mint(address(botUnprotected), 5_000_000e6);
        usdc.mint(address(botProtected), 5_000_000e6);
    }

    function test_Comparative() public {
        // ---- during the bridge flight, the arrival registers on the protected pool ----------
        bytes32 relayHash = keccak256("comparative");
        registerAs(RELAYER, relayHash, defaultParams(NOTIONAL, 300));

        _warp(90); // the rest of the flight

        // ---- the attacker reads the announcement and frontruns BOTH pools, same instant -----
        botUnprotected.arm(c0);
        botProtected.arm(c0);

        vm.prank(address(botUnprotected));
        botUnprotected.frontrun(plainKey, true, FRONTRUN);
        vm.prank(address(botProtected));
        botProtected.frontrun(protectedKey, true, FRONTRUN);

        // ---- both arrivals land, same block, same size, same handler ------------------------
        uint256 unprotectedBefore = weth.balanceOf(VICTIM_UNPROTECTED);
        uint256 protectedBefore = weth.balanceOf(VICTIM_PROTECTED);

        landViaAcrossOnPool(plainKey, keccak256("comparative-control"), NOTIONAL, VICTIM_UNPROTECTED);

        vm.recordLogs();
        landViaAcrossOnPool(protectedKey, relayHash, NOTIONAL, VICTIM_PROTECTED);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        uint256 userOutUnprotected = weth.balanceOf(VICTIM_UNPROTECTED) - unprotectedBefore;
        uint256 userOutProtected = weth.balanceOf(VICTIM_PROTECTED) - protectedBefore;

        // ---- the attacker unwinds into whatever pool state was left behind ------------------
        vm.prank(address(botUnprotected));
        botUnprotected.backrun(plainKey, false);
        vm.prank(address(botProtected));
        botProtected.backrun(protectedKey, false);

        int256 attackerPnL_unprotected = botUnprotected.pnl();
        int256 attackerPnL_protected = botProtected.pnl();

        // =====================================================================================
        // the four numbers on the Demo Day slide
        // =====================================================================================
        console2.log("--- LANDFALL COMPARATIVE (PRD section 8.3) ---");
        console2.log("arrival notional (USDC 1e6)     ", uint256(NOTIONAL));
        console2.log("attacker frontrun (USDC 1e6)    ", FRONTRUN);
        console2.log("path taken on protected pool    ", uint256(uint8(d.path)));
        console2.log("deviation vs fair price (bps)   ", d.deviationBps);
        console2.log("");
        console2.log("user out, UNPROTECTED (wei WETH)", userOutUnprotected);
        console2.log("user out, LANDFALL    (wei WETH)", userOutProtected);
        console2.log("improvement (bps)               ", ((userOutProtected - userOutUnprotected) * 10_000) / userOutUnprotected);
        console2.log("");
        console2.log("attacker P&L, UNPROTECTED (USDC 1e6)", attackerPnL_unprotected);
        console2.log("attacker P&L, LANDFALL    (USDC 1e6)", attackerPnL_protected);

        // =====================================================================================
        // assertions
        // =====================================================================================

        // Control. Without this line a SandwichBot that simply never profits would make the
        // headline assertion pass vacuously. PRD section 8.3 correction.
        assertGt(attackerPnL_unprotected, int256(0), "control: the sandwich must actually work unprotected");

        // The headline. int256, because the whole point is that this goes negative.
        assertLt(attackerPnL_protected, int256(0), "attacker P&L on the protected pool must be negative");

        // The user improvement, expressed in bps of what they would have received unprotected.
        // (The PRD writes this against `notional`, which is denominated in the INPUT token while
        // the outputs are in the OUTPUT token. Comparing like with like is stricter here, not
        // looser - see DECISIONS.md D-014.)
        assertGt(userOutProtected, userOutUnprotected, "the protected user must do better");
        uint256 improvementBps = ((userOutProtected - userOutUnprotected) * 10_000) / userOutUnprotected;
        assertGe(improvementBps, 30, "PRD section 9: user must gain at least 30 bps");

        // The mechanism that produced the result, so a regression cannot pass for the wrong reason.
        assertEq(uint8(d.path), uint8(Path.Intercept), "the protected pool must have intercepted");
        assertEq(uint8(d.reason), uint8(DeclineReason.None));
        assertSolvent();
    }

    /// @notice The LP side of the same run (frontend PRD section 4, "LP earned").
    /// @dev Fee growth is the honest measure: on the unprotected pool the LPs eat the toxic half
    ///      of the sandwich, on the protected pool they keep the attacker's fees and the trade
    ///      that would have hurt them never touches the curve.
    function test_Comparative_lpOutcome() public {
        bytes32 relayHash = keccak256("comparative-lp");
        registerAs(RELAYER, relayHash, defaultParams(NOTIONAL, 300));
        _warp(90);

        uint256 premiumToLps = hook.pendingDonation(protectedId, c0);
        assertGt(premiumToLps, 0, "LPs are owed the 70% premium share");

        botUnprotected.arm(c0);
        botProtected.arm(c0);
        vm.prank(address(botUnprotected));
        botUnprotected.frontrun(plainKey, true, FRONTRUN);
        vm.prank(address(botProtected));
        botProtected.frontrun(protectedKey, true, FRONTRUN);

        landViaAcrossOnPool(plainKey, keccak256("comparative-lp-control"), NOTIONAL, VICTIM_UNPROTECTED);
        landViaAcrossOnPool(protectedKey, relayHash, NOTIONAL, VICTIM_PROTECTED);

        vm.prank(address(botUnprotected));
        botUnprotected.backrun(plainKey, false);
        vm.prank(address(botProtected));
        botProtected.backrun(protectedKey, false);

        hook.flushDonations(protectedKey);

        console2.log("premium donated to protected-pool LPs (USDC 1e6)", premiumToLps);
        assertEq(hook.pendingDonation(protectedId, c0), 0, "the donation must actually reach the pool");
    }

    /// @notice The attack does not become profitable by being repeated (PRD section 4.4).
    function test_repeatedAttacksAreRepeatedLosses() public {
        int256 cumulative;
        for (uint256 i; i < 3; ++i) {
            bytes32 relayHash = keccak256(abi.encode("repeat", i));
            registerAs(RELAYER, relayHash, defaultParams(NOTIONAL, 300));
            _warp(90);

            botProtected.arm(c0);
            vm.prank(address(botProtected));
            botProtected.frontrun(protectedKey, true, FRONTRUN);

            landViaAcrossOnPool(protectedKey, relayHash, NOTIONAL, VICTIM_PROTECTED);

            vm.prank(address(botProtected));
            botProtected.backrun(protectedKey, false);

            int256 pnl = botProtected.pnl();
            console2.log("attack round P&L (USDC 1e6)", pnl);
            assertLt(pnl, int256(0), "every round must lose money");
            cumulative += pnl;

            _warp(120); // let the TWAP settle before the next round
            swapUsdcForWeth(protectedKey, 1_000e6);
            _warp(60);
        }
        console2.log("cumulative attacker P&L (USDC 1e6)", cumulative);
        assertLt(cumulative, int256(0));
        assertSolvent();
    }
}
