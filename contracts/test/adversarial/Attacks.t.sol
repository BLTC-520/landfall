// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/console2.sol";
import {Vm} from "forge-std/Vm.sol";
import {LandfallTestBase} from "../utils/LandfallTestBase.sol";
import {LandfallHook} from "../../src/LandfallHook.sol";
import {LandfallHandler} from "../../src/LandfallHandler.sol";
import {SandwichBot} from "../SandwichBot.sol";
import {PriceMath} from "../../src/libraries/PriceMath.sol";
import {RegisterParams, Arrival, Path, DeclineReason, Status} from "../../src/interfaces/ILandfall.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

/// @notice PRD section 8.6 - one test per row of the section 7 security table.
contract AttacksTest is LandfallTestBase {
    uint128 constant NOTIONAL = 10_000e6;

    function setUp() public {
        _deployProtocol();
        warmOracle();
    }

    // =======================================================================================
    // Event completeness - every landing emits its decision
    // =======================================================================================

    function test_everyLandingEmitsPathSelected() public {
        // PassThrough
        _assertEmits(keccak256("ev-A"), Path.PassThrough, DeclineReason.None, _noop);
        // Intercept
        _assertEmits(keccak256("ev-B"), Path.Intercept, DeclineReason.None, _pushAdverse);
        // Decline - favourable price move
        _assertEmits(keccak256("ev-C1"), Path.Decline, DeclineReason.FavourablePriceMove, _pushFavourable);
        // Decline - hook disabled
        _assertEmits(keccak256("ev-C2"), Path.Decline, DeclineReason.HookDisabled, _disable);
        // Decline - insufficient reserve (last: it empties the reserve for good)
        _assertEmits(keccak256("ev-C3"), Path.Decline, DeclineReason.InsufficientReserve, _drainReserve);
    }

    function _noop() internal {}

    function _pushAdverse() internal {
        bot.arm(c0);
        vm.prank(address(bot));
        bot.frontrun(protectedKey, true, 60_000e6);
    }

    function _pushFavourable() internal {
        swapWethForUsdc(protectedKey, 400e18);
    }

    function _drainReserve() internal {
        uint256 drain = reserve.inventory(c1);
        vm.prank(address(reserve));
        IPoolManager(address(manager)).transfer(address(0xdead), c1.toId(), drain);
    }

    function _disable() internal {
        hook.emergencyDisable();
    }

    function _assertEmits(bytes32 h, Path expectedPath, DeclineReason expectedReason, function() internal setup)
        internal
    {
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 400));
        _warp(90);
        setup();
        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());
        assertTrue(d.found, "a landing emitted nothing at all");
        assertEq(uint8(d.path), uint8(expectedPath), "wrong path");
        assertEq(uint8(d.reason), uint8(expectedReason), "wrong reason");
        assertGt(d.locked, 0);
        assertGt(d.spot, 0);
        // reset for the next case
        if (hook.emergencyDisabled()) hook.emergencyEnable();
        if (reserve.inventory(c1) < 100e18) reserve.seed(c1, 500e18);
        _warp(180);
        swapUsdcForWeth(protectedKey, 500e6);
        _warp(90);
    }

    /// @dev The one case that is genuinely indistinguishable, and must stay that way: an arrival
    ///      that was never registered has no relay hash to emit against (PRD section 4.5).
    function test_unregisteredArrivalEmitsNothing() public {
        vm.recordLogs();
        landViaAcross(keccak256("never-registered"), NOTIONAL, ALICE);
        assertFalse(decodeDecision(vm.getRecordedLogs()).found, "there is no relayHash to emit against");
    }

    // =======================================================================================
    // Attack 1b - the drift-masked sandwich. PRD section 13.6 regression guard.
    // =======================================================================================

    /// @dev This is the test that fails against a lock-referenced theta, which is what v2 of the
    ///      PRD specified and what section 13.6 corrects. The setup is exactly the counterexample
    ///      in that section: price drifts FAVOURABLY during flight by more than the attacker then
    ///      moves it adversely, so deviation measured against the LOCK still reads favourable and
    ///      interception would never fire. Measured against a 60 s TWAP at landing, it does.
    function test_attack1b_driftMaskedSandwich() public {
        bytes32 h = keccak256("drift-masked");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 500));
        Arrival memory a = hook.getArrival(h);

        // --- legitimate favourable drift during the flight ---
        _warp(30);
        swapWethForUsdc(protectedKey, 4e18);
        _warp(150); // long enough for the 60 s TWAP to absorb the drift as the new fair price

        int256 favourableDrift = PriceMath.favourableBps(spotSqrtPrice(protectedId), a.lockedSqrtPriceX96, true);
        assertGt(favourableDrift, int256(40), "setup: the drift must be clearly favourable");
        assertLt(favourableDrift, int256(150), "setup: but inside DECLINE_TOLERANCE, or C2 fires first");

        // --- now the attacker sandwiches on top of the drift ---
        bot.arm(c0);
        vm.prank(address(bot));
        bot.frontrun(protectedKey, true, 4_000e6);

        int256 vsLock = PriceMath.favourableBps(spotSqrtPrice(protectedId), a.lockedSqrtPriceX96, true);
        console2.log("deviation vs LOCK after the attack (bps, +ve = looks favourable)", vsLock);

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());
        console2.log("deviation vs FAIR price at landing (bps)", d.deviationBps);
        assertGt(vsLock, int256(0), "the sandwich is MASKED: measured against the lock it still looks favourable");
        assertLt(d.deviationBps, int256(0), "measured against the fair price it is plainly adverse");

        vm.prank(address(bot));
        bot.backrun(protectedKey, false);

        assertEq(uint8(d.path), uint8(Path.Intercept), "PRD 13.6: theta must be measured against fair, not the lock");
        assertLt(bot.pnl(), int256(0), "the drift-masked sandwich must still lose money");
        assertSolvent();
    }

    // =======================================================================================
    // Attack 2 - pre-registration push to poison the snapshot
    // =======================================================================================

    function test_attack2_preRegistrationPushIsSelfDefeating() public {
        // Baseline lock with a clean pool.
        bytes32 clean = keccak256("atk2-clean");
        registerAs(RELAYER, clean, defaultParams(NOTIONAL, 120));
        uint160 lockClean = hook.getArrival(clean).lockedSqrtPriceX96;

        // Attacker pushes hard, then the arrival registers into the pushed pool.
        swapUsdcForWeth(protectedKey, 500_000e6);
        bytes32 pushed = keccak256("atk2-pushed");
        registerAs(RELAYER, pushed, defaultParams(NOTIONAL, 120));
        uint160 lockPushed = hook.getArrival(pushed).lockedSqrtPriceX96;

        assertGt(lockPushed, spotSqrtPrice(protectedId), "the lock ignores the pushed spot");
        assertApproxEqRel(lockPushed, lockClean, 1e16, "the push barely moves the lock at all");
    }

    // =======================================================================================
    // Attack 4 - register and abandon
    // =======================================================================================

    function test_attack4_registerAndAbandonBurnsBonds() public {
        uint256 forfeitedBefore = reserve.bondsForfeited();
        bytes32[] memory hashes = new bytes32[](5);
        for (uint256 i; i < 5; ++i) {
            hashes[i] = keccak256(abi.encode("grief", i));
            registerAs(RELAYER, hashes[i], defaultParams(NOTIONAL, 90));
        }
        (uint256 committed,) = hook.solvency(c1);
        assertGt(committed, 0, "capacity is consumed while the griefs are live");

        _warp(200);
        for (uint256 i; i < 5; ++i) {
            hook.expire(hashes[i]);
        }

        (uint256 after_,) = hook.solvency(c1);
        assertEq(after_, 0, "capacity is fully restored");
        assertGt(reserve.bondsForfeited(), forfeitedBefore, "the griefer paid for it");
    }

    function test_attack4_burstIsRateLimited() public {
        for (uint256 i; i < 8; ++i) {
            registerAs(address(this), keccak256(abi.encode("burst", i)), defaultParams(1_000e6, 90));
        }
        LandfallHook.Quote memory q = prepareRegistration(address(this), defaultParams(1_000e6, 90));
        vm.expectRevert();
        hook.register{value: q.bond}(keccak256("burst-overflow"), defaultParams(1_000e6, 90));
    }

    // =======================================================================================
    // Attack 5 - fake relayHash. DOCUMENTED MVP LIMITATION, not hidden.
    // =======================================================================================

    /// @dev PRD sections 7.5 and 10.1: there is no on-chain verification that the origin deposit
    ///      exists. The bond is the economic substitute. This test asserts the limitation exists
    ///      so nobody can claim it was overlooked, and pins the cost of exploiting it.
    function test_attack5_fakeRelayHashSucceedsOnBondAlone() public {
        bytes32 fake = keccak256("no-such-deposit-anywhere");
        (uint128 premium, uint96 bond) = registerAs(RELAYER, fake, defaultParams(NOTIONAL, 90));

        assertEq(uint8(hook.getArrival(fake).status), uint8(Status.Registered), "registration is bond-gated only");
        console2.log("cost of one bogus registration: premium (USDC 1e6)", premium);
        console2.log("                                bond    (wei ETH) ", bond);

        // The economics: it never lands, so the bond is forfeited and the premium is already spent.
        _warp(200);
        hook.expire(fake);
        assertEq(uint8(hook.getArrival(fake).status), uint8(Status.Expired));
        assertGt(reserve.bondsForfeited(), 0, "the griefer pays the reserve for the privilege");
    }

    // =======================================================================================
    // Attack 6 - reserve drain by repeated adverse selection
    // =======================================================================================

    function test_attack6_repeatedInterceptionsStayBounded() public {
        uint256 startInventory = reserve.inventory(c1);
        for (uint256 i; i < 4; ++i) {
            bytes32 h = keccak256(abi.encode("drain", i));
            registerAs(RELAYER, h, defaultParams(NOTIONAL, 300));
            _warp(90);
            bot.arm(c0);
            vm.prank(address(bot));
            bot.frontrun(protectedKey, true, 60_000e6);
            landViaAcross(h, NOTIONAL, ALICE);
            vm.prank(address(bot));
            bot.backrun(protectedKey, false);
            assertSolvent();
            _warp(180);
            swapUsdcForWeth(protectedKey, 500e6);
            _warp(90);
        }
        console2.log("reserve WETH before (wei)", startInventory);
        console2.log("reserve WETH after  (wei)", reserve.inventory(c1));
        console2.log("reserve USDC after  (1e6)", reserve.inventory(c0));
        // The reserve is directionally skewed - that is Path B working - but never insolvent.
        assertSolvent();
        assertGt(reserve.inventory(c0), 0, "the reserve took the input side of every fill");
    }

    // =======================================================================================
    // Payout redirection - PRD section 6.4
    // =======================================================================================

    /// @dev A hostile registrant front-runs a real deposit and registers it first. Under the
    ///      reviewed sketch they would have supplied a `beneficiary` and collected the reserve's
    ///      payout. Here they supply nothing: the payout follows the handler's decoded Across
    ///      recipient, and all the attacker achieves is paying a premium on someone else's trade.
    function test_payoutRedirectionIsImpossible() public {
        address attacker = address(0xBAD);
        bytes32 h = keccak256("redirect");

        registerAs(attacker, h, defaultParams(NOTIONAL, 200));
        assertEq(hook.getArrival(h).registrant, attacker);

        _warp(90);
        bot.arm(c0);
        vm.prank(address(bot));
        bot.frontrun(protectedKey, true, 60_000e6);

        uint256 attackerWethBefore = weth.balanceOf(attacker);
        uint256 aliceBefore = weth.balanceOf(ALICE);

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE); // the true Across recipient
        assertEq(uint8(decodeDecision(vm.getRecordedLogs()).path), uint8(Path.Intercept));

        assertEq(weth.balanceOf(attacker), attackerWethBefore, "the hostile registrant receives nothing");
        assertGt(weth.balanceOf(ALICE) - aliceBefore, 0, "the real recipient is paid");
    }

    /// @dev The other half of the same defence: an untrusted contract cannot present a relay hash.
    function test_untrustedHandlerCannotClaim() public {
        bytes32 h = keccak256("untrusted");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));
        _warp(90);

        // Deploy a second handler that the hook has never been told to trust.
        LandfallHandler rogue = new LandfallHandler(IPoolManager(address(manager)), address(this));
        rogue.setSpokePool(address(spoke));

        uint256 reserveBefore = reserve.inventory(c1);
        LandfallHandler.Instruction memory ix = LandfallHandler.Instruction({
            relayHash: h,
            key: protectedKey,
            zeroForOne: true,
            recipient: address(0xBAD),
            minAmountOut: 0,
            fallbackRecipient: address(0xBAD)
        });
        vm.recordLogs();
        vm.prank(RELAYER);
        spoke.fillRelay(h, address(rogue), address(usdc), NOTIONAL, abi.encode(ix));

        assertFalse(decodeDecision(vm.getRecordedLogs()).found, "an untrusted handler cannot land an arrival");
        assertEq(reserve.inventory(c1), reserveBefore, "the reserve pays nothing");
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Registered));
    }

    // =======================================================================================
    // Attack 9 - graceful degradation
    // =======================================================================================

    function test_attack9_emptyReserveAndDisabledHookBothDegrade() public {
        // (a) empty reserve
        bytes32 h1 = keccak256("degrade-empty");
        registerAs(RELAYER, h1, defaultParams(NOTIONAL, 200));
        _drainReserve();
        _warp(90);
        uint256 before1 = weth.balanceOf(ALICE);
        landViaAcross(h1, NOTIONAL, ALICE);
        assertGt(weth.balanceOf(ALICE) - before1, 0, "empty reserve must still yield a plain swap");

        // (b) disabled hook
        reserve.seed(c1, 100e18);
        bytes32 h2 = keccak256("degrade-disabled");
        registerAs(RELAYER, h2, defaultParams(NOTIONAL, 200));
        hook.emergencyDisable();
        _warp(90);
        uint256 before2 = weth.balanceOf(ALICE);
        landViaAcross(h2, NOTIONAL, ALICE);
        assertGt(weth.balanceOf(ALICE) - before2, 0, "a disabled hook must still yield a plain swap");
    }

    /// @dev A pool the oracle cannot speak for is refused at registration rather than guessed at.
    function test_thinOracleRefusesRegistration() public {
        // A pool whose buffer covers less than MIN_WINDOW cannot produce a fair price.
        // Registration reverts; it does not silently lock a spot price.
        vm.warp(1);
        vm.expectRevert();
        hook.register{value: 1 ether}(keccak256("thin"), defaultParams(NOTIONAL, 90));
    }
}
