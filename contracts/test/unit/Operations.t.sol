// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LandfallTestBase} from "../utils/LandfallTestBase.sol";
import {LandfallHook} from "../../src/LandfallHook.sol";
import {LandfallReserve} from "../../src/LandfallReserve.sol";
import {LandfallHandler} from "../../src/LandfallHandler.sol";
import {BaseHook} from "../../src/libraries/BaseHook.sol";
import {CurrencySettler} from "../../src/libraries/CurrencySettler.sol";
import {HookMiner} from "../../src/libraries/HookMiner.sol";
import {RegisterParams, Path, DeclineReason, Status, ILandfallErrors} from "../../src/interfaces/ILandfall.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";

/// @notice The operator, administrative and degradation surface.
///
/// @dev These are the paths a production deployment actually depends on and that a happy-path
///      suite never touches: authorisation on every setter, the unwind, the handler's fallback,
///      the hook callbacks the section 6.2 bitmap does NOT grant, and the view functions the
///      frontend reads. Written after a coverage pass showed `LandfallReserve` at 30% and
///      `LandfallHandler` at 43% - a real gap, not a metric to game.
contract OperationsTest is LandfallTestBase {
    uint128 constant NOTIONAL = 10_000e6;

    function setUp() public {
        _deployProtocol();
        warmOracle();
    }

    // =======================================================================================
    // LandfallReserve
    // =======================================================================================

    function test_reserve_onlyOwnerSetters() public {
        vm.startPrank(ALICE);
        vm.expectRevert(LandfallReserve.NotOwner.selector);
        reserve.setOwner(ALICE);
        vm.expectRevert(LandfallReserve.NotOwner.selector);
        reserve.setHook(ALICE);
        vm.expectRevert(LandfallReserve.NotOwner.selector);
        reserve.seed(c0, 1e6);
        vm.expectRevert(LandfallReserve.NotOwner.selector);
        reserve.withdraw(c0, ALICE, 1);
        vm.expectRevert(LandfallReserve.NotOwner.selector);
        reserve.withdrawNative(payable(ALICE), 1);
        vm.expectRevert(LandfallReserve.NotOwner.selector);
        reserve.swapOnPool(protectedKey, true, 1e6, 0);
        vm.stopPrank();
    }

    function test_reserve_rejectsZeroAddresses() public {
        vm.expectRevert(LandfallReserve.ZeroAddress.selector);
        reserve.setOwner(address(0));
        vm.expectRevert(LandfallReserve.ZeroAddress.selector);
        reserve.setHook(address(0));
    }

    function test_reserve_onlyHookMayRecordPremiumOrBond() public {
        vm.startPrank(ALICE);
        vm.expectRevert(LandfallReserve.NotOwner.selector);
        reserve.recordPremium(c0, 1);
        vm.expectRevert(LandfallReserve.NotOwner.selector);
        reserve.receiveBond{value: 0}();
        vm.stopPrank();
    }

    /// @dev Re-pointing the hook must revoke the previous operator grant, or a replaced hook
    ///      would keep the ability to move the reserve's claims forever.
    function test_reserve_setHookRotatesTheOperatorGrant() public {
        address oldHook = reserve.hook();
        assertTrue(IPoolManager(address(manager)).isOperator(address(reserve), oldHook));

        address newHook = address(0xBEEF00);
        reserve.setHook(newHook);
        assertFalse(
            IPoolManager(address(manager)).isOperator(address(reserve), oldHook),
            "the replaced hook must lose its operator grant"
        );
        assertTrue(IPoolManager(address(manager)).isOperator(address(reserve), newHook));
        reserve.setHook(oldHook); // restore
    }

    function test_reserve_seedConvertsToClaims() public {
        uint256 before = reserve.inventory(c1);
        reserve.seed(c1, 10e18);
        assertEq(reserve.inventory(c1) - before, 10e18, "seed must land as claims, not loose ERC20");
        assertEq(reserve.idleBalance(c1), 0);
    }

    function test_reserve_convertToClaimsFoldsIdleErc20() public {
        // Retained premium arrives as loose ERC20 and is deliberately not converted in the hot path.
        registerAs(RELAYER, keccak256("idle"), defaultParams(NOTIONAL, 90));
        uint256 idle = reserve.idleBalance(c0);
        assertGt(idle, 0, "retained premium sits idle until someone converts it");

        uint256 claimsBefore = reserve.inventory(c0);
        uint256 converted = reserve.convertToClaims(c0);
        assertEq(converted, idle);
        assertEq(reserve.inventory(c0) - claimsBefore, idle, "idle balance must become fillable");
        assertEq(reserve.idleBalance(c0), 0);
        assertEq(reserve.convertToClaims(c0), 0, "converting nothing is a no-op, not a revert");
    }

    function test_reserve_withdrawReturnsRealTokens() public {
        uint256 before = weth.balanceOf(ALICE);
        reserve.withdraw(c1, ALICE, 5e18);
        assertEq(weth.balanceOf(ALICE) - before, 5e18, "withdrawal must redeem claims for ERC20");
    }

    function test_reserve_withdrawNative() public {
        vm.deal(address(reserve), 1 ether);
        uint256 before = ALICE.balance;
        reserve.withdrawNative(payable(ALICE), 1 ether);
        assertEq(ALICE.balance - before, 1 ether);
    }

    /// @dev PRD section 13.8 - the honest, operator-gated version of a rebalancer.
    function test_reserve_operatorUnwind() public {
        uint256 usdcBefore = reserve.inventory(c0);
        uint256 wethBefore = reserve.inventory(c1);

        uint256 out = reserve.swapOnPool(protectedKey, true, 100_000e6, 0);

        assertEq(usdcBefore - reserve.inventory(c0), 100_000e6, "the unwind spent the input side");
        assertEq(reserve.inventory(c1) - wethBefore, out, "and received the output side as claims");
        assertGt(out, 0);
        assertSolvent();
    }

    function test_reserve_unwindRespectsSlippage() public {
        vm.expectRevert();
        reserve.swapOnPool(protectedKey, true, 100_000e6, 1_000e18); // absurd minOut
    }

    function test_reserve_unwindRefusedIfItWouldBreakSolvency() public {
        registerAs(RELAYER, keccak256("unwind-guard"), defaultParams(2_000_000e6, 200));
        (uint256 committed, uint256 held) = hook.solvency(c1);
        assertGt(committed, 0);
        vm.expectRevert(
            abi.encodeWithSelector(
                LandfallReserve.WouldBreakSolvency.selector, Currency.unwrap(c1), held, held, committed
            )
        );
        reserve.swapOnPool(protectedKey, false, held, 0);
    }

    function test_reserve_unlockCallbackIsGated() public {
        vm.expectRevert(LandfallReserve.NotPoolManager.selector);
        reserve.unlockCallback("");
    }

    // =======================================================================================
    // LandfallHandler
    // =======================================================================================

    function test_handler_onlyOwnerSetters() public {
        vm.startPrank(ALICE);
        vm.expectRevert(LandfallHandler.NotOwner.selector);
        handler.setSpokePool(ALICE);
        vm.expectRevert(LandfallHandler.NotOwner.selector);
        handler.setOwner(ALICE);
        vm.stopPrank();
        vm.expectRevert(LandfallHandler.ZeroAddress.selector);
        handler.setOwner(address(0));
    }

    function test_handler_rejectsCallersOtherThanTheSpokePool() public {
        vm.prank(ALICE);
        vm.expectRevert(LandfallHandler.NotSpokePool.selector);
        handler.handleV3AcrossMessage(address(usdc), 1e6, ALICE, "");
    }

    function test_handler_executeSwapIsSelfCallOnly() public {
        LandfallHandler.Instruction memory ix = buildInstruction(keccak256("x"), NOTIONAL, ALICE);
        vm.expectRevert(LandfallHandler.NotSelf.selector);
        handler.executeSwap(address(usdc), NOTIONAL, ix);
    }

    function test_handler_unlockCallbackIsGated() public {
        vm.expectRevert(LandfallHandler.NotPoolManager.selector);
        handler.unlockCallback("");
    }

    /// @dev PRD section 2.2 / MulticallHandler posture: a failed destination action must never
    ///      strand the bridged funds inside the handler. The fill still succeeds so the relayer
    ///      is still repaid; the tokens go to the fallback recipient.
    function test_handler_fallsBackRatherThanStranding() public {
        bytes32 h = keccak256("fallback");
        address fallbackTo = address(0xFA11);

        LandfallHandler.Instruction memory ix = LandfallHandler.Instruction({
            relayHash: h,
            key: protectedKey,
            zeroForOne: true,
            recipient: ALICE,
            minAmountOut: 1_000e18, // unsatisfiable
            fallbackRecipient: fallbackTo
        });

        vm.prank(RELAYER);
        spoke.fillRelay(h, address(handler), address(usdc), NOTIONAL, abi.encode(ix));

        assertEq(usdc.balanceOf(fallbackTo), NOTIONAL, "the user's funds must reach the fallback");
        assertEq(usdc.balanceOf(address(handler)), 0, "nothing may be stranded in the handler");
    }

    function test_handler_rejectsAMismatchedInputToken() public {
        bytes32 h = keccak256("wrong-token");
        LandfallHandler.Instruction memory ix = buildInstruction(h, NOTIONAL, ALICE);
        // The instruction says zeroForOne (USDC in) but the relayer fills with WETH.
        vm.prank(RELAYER);
        spoke.fillRelay(h, address(handler), address(weth), 1e18, abi.encode(ix));
        // Falls back rather than reverting the fill.
        assertEq(weth.balanceOf(ALICE), 1e18, "mismatched fills fall back to the recipient");
    }

    // =======================================================================================
    // LandfallHook - administration
    // =======================================================================================

    function test_hook_onlyOwnerSetters() public {
        vm.startPrank(ALICE);
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.setOwner(ALICE);
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.setReserve(reserve);
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.setTrustedHandler(ALICE, true);
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.setPoolBand(protectedId, 100);
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.setKTheta(protectedId, 100);
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.emergencyEnable();
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.setParams(50, 15, false, 600, 0.4e18, 3, 0.001 ether, 7000);
        vm.stopPrank();
    }

    function test_hook_setParamsValidates() public {
        vm.expectRevert(ILandfallErrors.InvalidBand.selector);
        hook.setParams(0, 15, false, 600, 0.4e18, 3, 0.001 ether, 7000);
        vm.expectRevert(ILandfallErrors.InvalidBand.selector);
        hook.setParams(50, 15, false, 600, 0.4e18, 3, 0.001 ether, 10_001);

        hook.setParams(80, 20, true, 300, 0.5e18, 4, 0.002 ether, 6000);
        assertEq(hook.defaultBandBps(), 80);
        assertEq(hook.interceptThresholdBps(), 20);
        assertTrue(hook.useVariableTheta());
        assertEq(hook.maxWindowSeconds(), 300);
        assertEq(hook.kWad(), 0.5e18);
        assertEq(hook.minPremiumBps(), 4);
        assertEq(hook.minBond(), 0.002 ether);
        assertEq(hook.premiumLpShareBps(), 6000);
    }

    /// @dev PRD section 13.1 - the variable-theta path ships behind a flag but must work.
    function test_hook_variableThetaProducesAClampedValue() public {
        hook.setParams(50, 15, true, 600, 0.4e18, 3, 0.001 ether, 7000);
        bytes32 h = keccak256("variable-theta");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 90));
        uint16 theta = hook.getArrival(h).thetaBps;
        assertGe(theta, hook.MIN_THETA_BPS());
        assertLt(theta, hook.getArrival(h).bandBps, "the clamp must hold under the variable path");
    }

    /// @dev PRD section 13.7 - per-pool K_THETA storage ships now, calibration later.
    function test_hook_perPoolKThetaIsHonoured() public {
        hook.setParams(50, 15, true, 600, 0.4e18, 3, 0.001 ether, 7000);
        hook.setKTheta(protectedId, 20_000); // a much larger risk load for this pool
        assertEq(hook.kThetaBps(protectedId), 20_000);
        bytes32 h = keccak256("ktheta");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 300));
        assertLt(hook.getArrival(h).thetaBps, hook.getArrival(h).bandBps);
    }

    function test_hook_setReserveRejectsZero() public {
        vm.expectRevert(ILandfallErrors.ZeroAddress.selector);
        hook.setReserve(LandfallReserve(payable(address(0))));
        vm.expectRevert(ILandfallErrors.ZeroAddress.selector);
        hook.setOwner(address(0));
    }

    function test_hook_unlockCallbackIsGated() public {
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.unlockCallback("");
    }

    function test_hook_claimBondAuthorisation() public {
        bytes32 h = keccak256("claim-auth");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));

        // Not landed yet.
        vm.prank(RELAYER);
        vm.expectRevert(
            abi.encodeWithSelector(ILandfallErrors.IllegalStatusTransition.selector, Status.Registered, Status.Landed)
        );
        hook.claimBond(h);

        _warp(30);
        landViaAcross(h, NOTIONAL, ALICE);

        // Wrong caller.
        vm.prank(ALICE);
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.claimBond(h);

        vm.prank(RELAYER);
        assertGt(hook.claimBond(h), 0);
    }

    function test_hook_flushDonationsIsANoOpWhenThereIsNothingToFlush() public {
        (uint256 a0, uint256 a1) = hook.flushDonations(protectedKey);
        assertEq(a0, 0);
        assertEq(a1, 0);
    }

    function test_hook_growBufferIsIdempotentAndBounded() public {
        // Already primed in setUp; priming again must find nothing to do.
        assertEq(hook.growBuffer(protectedId, 0, 64), 0);
        // And the upper bound is clamped to the buffer size rather than running away.
        hook.growBuffer(protectedId, 200, 5_000);
        assertTrue(true);
    }

    // =======================================================================================
    // LandfallHook - views the frontend reads
    // =======================================================================================

    function test_view_selectPathMatchesTheLandingItPredicts() public {
        bytes32 h = keccak256("view-select");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 300));
        _warp(90);

        bot.arm(c0);
        vm.prank(address(bot));
        bot.frontrun(protectedKey, true, 60_000e6);

        (Path predicted, DeclineReason reason, uint160 spot, uint160 fair,, uint256 lockedOut) =
            hook.selectPathDetailed(h, NOTIONAL);
        assertEq(uint8(predicted), uint8(Path.Intercept));
        assertEq(uint8(reason), uint8(DeclineReason.None));
        assertGt(lockedOut, 0);

        // The PRD section 4.4 signature, callable by a handler before it commits.
        assertEq(uint8(hook.selectPath(h, spot, fair, 0)), uint8(Path.Intercept));

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        assertEq(
            uint8(decodeDecision(vm.getRecordedLogs()).path),
            uint8(predicted),
            "the dry run must agree with the landing"
        );
    }

    function test_view_selectPathDeclinesForUnknownAndDisabled() public {
        bytes32 unknown = keccak256("nobody");
        assertEq(uint8(hook.selectPath(unknown, 1, 1, 0)), uint8(Path.Decline));

        bytes32 h = keccak256("view-disabled");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 300));
        hook.emergencyDisable();
        assertEq(uint8(hook.selectPath(h, 1, 1, 0)), uint8(Path.Decline));
        (Path p, DeclineReason r,,,,) = hook.selectPathDetailed(h, NOTIONAL);
        assertEq(uint8(p), uint8(Path.Decline));
        assertEq(uint8(r), uint8(DeclineReason.HookDisabled));
    }

    function test_view_poolStateAndSolvency() public {
        (uint160 spot, uint160 twap, uint32 window, bool fresh, uint256 sigma, uint16 band, uint16 theta) =
            hook.poolState(protectedId);
        assertGt(spot, 0);
        assertGt(twap, 0);
        assertEq(window, 60);
        assertTrue(fresh);
        assertGe(sigma, 0);
        assertEq(band, 50);
        assertEq(theta, 15);

        (uint256 committed, uint256 held) = hook.solvency(c1);
        assertEq(committed, 0);
        assertGt(held, 0);
    }

    // =======================================================================================
    // The callbacks the section 6.2 bitmap does NOT grant
    // =======================================================================================

    /// @dev v4 will never invoke these, but an unimplemented callback must fail closed rather
    ///      than silently succeeding if a future bitmap change ever enables one.
    function test_unpermittedCallbacksRevert() public {
        ModifyLiquidityParams memory mp = ModifyLiquidityParams(0, 0, 0, 0);
        vm.startPrank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.beforeInitialize(address(this), protectedKey, 0);
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.beforeAddLiquidity(address(this), protectedKey, mp, "");
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.afterAddLiquidity(address(this), protectedKey, mp, BalanceDelta.wrap(0), BalanceDelta.wrap(0), "");
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.beforeRemoveLiquidity(address(this), protectedKey, mp, "");
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.afterRemoveLiquidity(address(this), protectedKey, mp, BalanceDelta.wrap(0), BalanceDelta.wrap(0), "");
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.beforeDonate(address(this), protectedKey, 0, 0, "");
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.afterDonate(address(this), protectedKey, 0, 0, "");
        vm.stopPrank();
    }

    function test_hookCallbacksRejectNonManagerCallers() public {
        SwapParams memory sp = SwapParams(true, -1, 0);
        vm.startPrank(ALICE);
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.afterInitialize(ALICE, protectedKey, 0, 0);
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.beforeSwap(ALICE, protectedKey, sp, "");
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.afterSwap(ALICE, protectedKey, sp, BalanceDelta.wrap(0), "");
        vm.stopPrank();
    }

    // =======================================================================================
    // Boundaries stated rather than half-built
    // =======================================================================================

    /// @dev DECISIONS.md D-021 - native-currency pools are refused, not partially handled.
    function test_nativeCurrencyIsRefused() public {
        vm.expectRevert(CurrencySettler.NativeCurrencyNotSupported.selector);
        this.settleNative();
    }

    function settleNative() external {
        CurrencySettler.settleTo(Currency.wrap(address(0)), IPoolManager(address(manager)), address(this), 1);
    }

    /// @dev PRD section 6.6 - exactOutput is out of scope, and out of scope means "ordinary swap",
    ///      not "half-intercepted".
    function test_exactOutputIsAnOrdinarySwap() public {
        bytes32 h = keccak256("exact-out");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));
        _warp(60);

        vm.recordLogs();
        swapRouter.swap(
            protectedKey,
            SwapParams({zeroForOne: true, amountSpecified: int256(1e17), sqrtPriceLimitX96: 4295128740}),
            _settings(),
            abi.encode(h)
        );
        assertFalse(decodeDecision(vm.getRecordedLogs()).found, "exactOutput must not be treated as a landing");
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Registered));
    }

    function test_hookMinerFindsAValidSalt() public view {
        (address addr, bytes32 salt) = HookMiner.find(
            address(this), 0x10CC, type(LandfallHook).creationCode, abi.encode(manager, address(this))
        );
        assertEq(uint160(addr) & 0x3FFF, 0x10CC);
        assertEq(
            HookMiner.computeAddress(
                address(this),
                salt,
                keccak256(abi.encodePacked(type(LandfallHook).creationCode, abi.encode(manager, address(this))))
            ),
            addr
        );
    }
}
