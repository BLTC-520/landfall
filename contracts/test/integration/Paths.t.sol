// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "forge-std/Vm.sol";
import {console2} from "forge-std/console2.sol";
import {LandfallTestBase} from "../utils/LandfallTestBase.sol";
import {LandfallHook} from "../../src/LandfallHook.sol";
import {RegisterParams, Arrival, Path, DeclineReason, Status} from "../../src/interfaces/ILandfall.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PriceMath} from "../../src/libraries/PriceMath.sol";

/// @notice PRD section 8.2 - the full lifecycle against a real `PoolManager`.
contract PathsTest is LandfallTestBase {
    using StateLibrary for IPoolManager;

    uint128 constant NOTIONAL = 10_000e6;

    function setUp() public {
        _deployProtocol();
        warmOracle();
    }

    // =======================================================================================
    // 1. Path A - clean pool
    // =======================================================================================

    function test_pathA_cleanPool() public {
        bytes32 h = keccak256("A");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 120));
        Arrival memory a = hook.getArrival(h);

        _warp(60);

        uint256 reserveBefore = reserve.inventory(c1);
        uint256 aliceBefore = weth.balanceOf(ALICE);

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        assertTrue(d.found, "every landing must emit PathSelected");
        assertEq(uint8(d.path), uint8(Path.PassThrough));
        assertEq(uint8(d.reason), uint8(DeclineReason.None));
        assertEq(d.locked, a.lockedSqrtPriceX96);

        uint256 received = weth.balanceOf(ALICE) - aliceBefore;
        uint256 lockedOut = _lockedOutOf(a, NOTIONAL);
        uint256 band = (lockedOut * a.bandBps) / 10_000;

        // The pool executed, and the user ended up at the locked price (drift was inside the band).
        assertGe(received + band, lockedOut, "user must not be worse than locked minus the band");
        assertApproxEqAbs(received, lockedOut, band, "true-up should land the user at the lock");

        uint256 reserveMove = reserveBefore > reserve.inventory(c1)
            ? reserveBefore - reserve.inventory(c1)
            : reserve.inventory(c1) - reserveBefore;
        assertLe(reserveMove, band, "reserve exposure must be capped at the band");

        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Landed));
        assertSolvent();
    }

    function test_pathA_reserveCapturesAFavourableDrift() public {
        bytes32 h = keccak256("A-surplus");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));

        // Drift favourably by a little - inside the decline tolerance, so Path A still runs.
        _warp(30);
        swapWethForUsdc(protectedKey, 5e18);
        _warp(90); // let the TWAP catch up so this reads as drift, not manipulation

        uint256 reserveBefore = reserve.inventory(c1);
        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        assertEq(uint8(d.path), uint8(Path.PassThrough), "a modest favourable drift is still Path A");
        assertGe(reserve.inventory(c1), reserveBefore, "reserve must capture the surplus, not gift it");
        assertSolvent();
    }

    // =======================================================================================
    // 2. Path B - interception
    // =======================================================================================

    function test_pathB_interception_poolPerformsNoSwap() public {
        bytes32 h = keccak256("B");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));
        Arrival memory a = hook.getArrival(h);

        _warp(90);

        // attacker pushes the pool beyond theta, adverse to the arrival
        bot.arm(c0);
        vm.prank(address(bot));
        bot.frontrun(protectedKey, true, 60_000e6);

        (uint160 priceBefore,,,) = IPoolManager(address(manager)).getSlot0(protectedId);
        (uint256 fg0Before, uint256 fg1Before) = IPoolManager(address(manager)).getFeeGrowthGlobals(protectedId);
        uint128 liqBefore = IPoolManager(address(manager)).getLiquidity(protectedId);

        uint256 reserveWethBefore = reserve.inventory(c1);
        uint256 reserveUsdcBefore = reserve.inventory(c0);
        uint256 aliceBefore = weth.balanceOf(ALICE);

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        Decision memory d = decodeDecision(logs);

        assertEq(uint8(d.path), uint8(Path.Intercept), "a pushed pool must be intercepted");
        assertEq(uint8(d.reason), uint8(DeclineReason.None));
        assertLt(d.deviationBps, int256(0), "spot must read below fair for a 0->1 arrival under attack");

        // --- the pool did not trade ---
        (uint160 priceAfter,,,) = IPoolManager(address(manager)).getSlot0(protectedId);
        (uint256 fg0After, uint256 fg1After) = IPoolManager(address(manager)).getFeeGrowthGlobals(protectedId);
        assertEq(priceAfter, priceBefore, "PoolManager must not have moved the price");
        assertEq(fg0After, fg0Before, "no LP fee may accrue on an intercepted swap");
        assertEq(fg1After, fg1Before);
        assertEq(IPoolManager(address(manager)).getLiquidity(protectedId), liqBefore);

        (uint256 magnitude, uint256 count) = swapEventMagnitude(logs, protectedId);
        assertEq(count, 1, "v4 always emits exactly one Swap per swap call");
        assertEq(magnitude, 0, "the Swap event must carry zero amounts - the pool no-opped");

        // --- the reserve filled at the locked price ---
        uint256 received = weth.balanceOf(ALICE) - aliceBefore;
        uint256 lockedOut = _lockedOutOf(a, NOTIONAL);
        assertEq(received, lockedOut, "Path B must pay exactly the locked-price output");
        assertEq(reserveWethBefore - reserve.inventory(c1), lockedOut, "reserve funded the fill");
        assertEq(reserve.inventory(c0) - reserveUsdcBefore, NOTIONAL, "reserve took the input side");

        assertSolvent();
    }

    function test_pathB_premiumIsNotRefunded() public {
        bytes32 h = keccak256("B-premium");
        (uint128 premium,) = registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));
        assertGt(premium, 0);
        uint256 relayerUsdcAfterRegister = usdc.balanceOf(RELAYER);

        _warp(90);
        bot.arm(c0);
        vm.prank(address(bot));
        bot.frontrun(protectedKey, true, 60_000e6);
        landViaAcross(h, NOTIONAL, ALICE);

        // PRD section 5.1 / 13.2: Path B is the event the user paid for. No refund, ever.
        assertEq(usdc.balanceOf(RELAYER), relayerUsdcAfterRegister - NOTIONAL, "premium must not be refunded");
    }

    // =======================================================================================
    // 3 & 4. Path C
    // =======================================================================================

    function test_pathC_declineOnInsufficientReserveForAFill() public {
        bytes32 h = keccak256("C-fill");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));

        // Take the reserve down to less than one fill but still above committed exposure, so the
        // withdrawal itself is legal and only Path B becomes unfundable.
        (uint256 committed, uint256 held) = hook.solvency(c1);
        reserve.withdraw(c1, address(this), held - committed - 1e15);

        _warp(90);
        bot.arm(c0);
        vm.prank(address(bot));
        bot.frontrun(protectedKey, true, 60_000e6);

        uint160 priceBefore = spotSqrtPrice(protectedId);
        uint256 aliceBefore = weth.balanceOf(ALICE);

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        assertEq(uint8(d.path), uint8(Path.Decline));
        assertEq(uint8(d.reason), uint8(DeclineReason.InsufficientReserve));
        assertLt(spotSqrtPrice(protectedId), priceBefore, "declining must degrade to a real pool swap");
        assertGt(weth.balanceOf(ALICE) - aliceBefore, 0, "the user still receives the pool price");
        assertSolvent();
    }

    /// @dev The C1 rule (`available < band`) guards against inventory leaving the reserve by any
    ///      route the protocol does not control - `withdraw` itself refuses to break solvency.
    function test_pathC_declineWhenReserveCannotEvenCoverTheBand() public {
        bytes32 h = keccak256("C-band");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));

        // Simulate an out-of-band inventory loss: tokens leave without going through `withdraw`.
        // Inventory leaves by a route the protocol does not control (`withdraw` itself refuses
        // to break solvency), which is precisely what the C1 rule exists to catch.
        uint256 drain = reserve.inventory(c1);
        vm.prank(address(reserve));
        IPoolManager(address(manager)).transfer(address(0xdead), c1.toId(), drain);

        _warp(90);
        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        assertEq(uint8(d.path), uint8(Path.Decline));
        assertEq(uint8(d.reason), uint8(DeclineReason.InsufficientReserve));
    }

    function test_pathC_declineOnAbsurdLock() public {
        bytes32 h = keccak256("C-absurd");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 400));

        // Move spot favourably by well over DECLINE_TOLERANCE (3 x 50 = 150 bps).
        _warp(30);
        swapWethForUsdc(protectedKey, 400e18);

        Arrival memory a = hook.getArrival(h);
        int256 fav = PriceMath.favourableBps(spotSqrtPrice(protectedId), a.lockedSqrtPriceX96, true);
        assertGt(fav, int256(150), "setup: the lock must be genuinely absurd");

        uint256 aliceBefore = weth.balanceOf(ALICE);
        uint256 reserveBefore = reserve.inventory(c1);

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        assertEq(uint8(d.path), uint8(Path.Decline));
        assertEq(uint8(d.reason), uint8(DeclineReason.FavourablePriceMove));

        uint256 received = weth.balanceOf(ALICE) - aliceBefore;
        uint256 lockedOut = _lockedOutOf(a, NOTIONAL);
        assertGt(received, lockedOut, "the user keeps the whole favourable move");
        assertEq(reserve.inventory(c1), reserveBefore, "the reserve captures nothing on a decline");
        assertSolvent();
    }

    // =======================================================================================
    // 5. Path selection ordering: C (cannot fill) -> C (absurd lock) -> A -> B
    // =======================================================================================

    function test_pathSelectionOrdering_cannotFillBeatsAbsurdLock() public {
        bytes32 h = keccak256("order");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 400));

        // Condition C2: a hugely favourable move.
        _warp(30);
        swapWethForUsdc(protectedKey, 400e18);
        assertGt(
            PriceMath.favourableBps(spotSqrtPrice(protectedId), hook.getArrival(h).lockedSqrtPriceX96, true),
            int256(150)
        );

        // Condition C1: the reserve can no longer cover even the band.
        // Inventory leaves by a route the protocol does not control (`withdraw` itself refuses
        // to break solvency), which is precisely what the C1 rule exists to catch.
        uint256 drain = reserve.inventory(c1);
        vm.prank(address(reserve));
        IPoolManager(address(manager)).transfer(address(0xdead), c1.toId(), drain);

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        assertEq(uint8(d.path), uint8(Path.Decline));
        assertEq(uint8(d.reason), uint8(DeclineReason.InsufficientReserve), "C1 must be evaluated before C2");
    }

    function test_pathSelectionOrdering_absurdLockBeatsThetaBreach() public {
        // A single state cannot be both hugely favourable and adverse beyond theta at once, so
        // the ordering that matters here is C2 before A: even a clean-looking pool declines when
        // the lock has gone stale.
        bytes32 h = keccak256("order-2");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 400));
        _warp(30);
        swapWethForUsdc(protectedKey, 400e18);
        _warp(120); // TWAP catches up: deviation vs fair is now small, so A would otherwise fire

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        assertApproxEqAbs(d.deviationBps, int256(0), 20, "setup: the pool now looks clean vs fair");
        assertEq(uint8(d.path), uint8(Path.Decline));
        assertEq(uint8(d.reason), uint8(DeclineReason.FavourablePriceMove), "C2 must be evaluated before A");
    }

    // =======================================================================================
    // 6. Expiry and bond forfeit
    // =======================================================================================

    function test_expiryForfeitsBondAndFreesCapacity() public {
        bytes32 h = keccak256("expire");
        (, uint96 bond) = registerAs(RELAYER, h, defaultParams(NOTIONAL, 90));
        (uint256 committed,) = hook.solvency(c1);
        assertGt(committed, 0);

        _warp(200);
        uint256 forfeitedBefore = reserve.bondsForfeited();
        hook.expire(h);

        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Expired));
        assertEq(reserve.bondsForfeited() - forfeitedBefore, bond);
        (uint256 after_,) = hook.solvency(c1);
        assertEq(after_, 0);

        // A subsequent fill is just an ordinary swap: no PathSelected, status unchanged.
        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        assertFalse(decodeDecision(vm.getRecordedLogs()).found, "an expired arrival cannot land");
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Expired));
    }

    // =======================================================================================
    // 8. Untrusted callers cannot claim an arrival
    // =======================================================================================

    /// @dev PRD section 6.4 - the redirection attack. A hostile router presenting a real relay
    ///      hash must get an ordinary swap, never the reserve's money.
    function test_untrustedRouterCannotClaimAnArrival() public {
        bytes32 h = keccak256("hostile");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));
        _warp(90);

        uint256 reserveBefore = reserve.inventory(c1);
        vm.recordLogs();
        // swapRouter is not a trusted handler; hookData carries a genuine relay hash.
        swapRouterWithHookData(protectedKey, NOTIONAL, abi.encode(h));
        assertFalse(decodeDecision(vm.getRecordedLogs()).found, "no landing may be recognised");

        assertEq(reserve.inventory(c1), reserveBefore, "the reserve must not pay an untrusted caller");
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Registered), "the arrival is untouched");
    }

    // =======================================================================================
    // 9. Gas (PRD section 9: Path A overhead < 60k)
    // =======================================================================================

    /// @dev Overhead is (Landfall landing) - (identical handler-driven landing on a hookless
    ///      pool). Same handler, same router, same swap; only the hook differs.
    ///
    ///      Two numbers are reported, and both are real:
    ///
    ///      * STEADY STATE is the marginal cost of an arrival on a pool that is already in use -
    ///        the number an integrator budgets against, and the one PRD section 9 constrains.
    ///      * FIRST TOUCH is the very first landing after deployment, where the arrival record,
    ///        the exposure counter and the reserve's claim slot are all being read for the first
    ///        time in the transaction. That premium is EIP-2929 cold-access cost on storage that
    ///        has never been touched, not work the mechanism does twice.
    ///
    ///      Both are printed so the README can quote them side by side rather than picking the
    ///      flattering one. See reports/gas.md.
    function test_gas_pathAOverheadUnder60k() public {
        bytes32 h1 = keccak256("gas-cold");
        registerAs(RELAYER, h1, defaultParams(NOTIONAL, 200));
        _warp(90);
        vm.recordLogs();
        uint256 coldProtected = landViaAcrossOnPool(protectedKey, h1, NOTIONAL, ALICE);
        assertEq(uint8(decodeDecision(vm.getRecordedLogs()).path), uint8(Path.PassThrough));
        uint256 coldPlain = landViaAcrossOnPool(plainKey, keccak256("gas-cold-ctl"), NOTIONAL, ALICE);

        bytes32 h2 = keccak256("gas-warm");
        registerAs(RELAYER, h2, defaultParams(NOTIONAL, 200));
        _warp(90);
        vm.recordLogs();
        uint256 warmProtected = landViaAcrossOnPool(protectedKey, h2, NOTIONAL, ALICE);
        assertEq(uint8(decodeDecision(vm.getRecordedLogs()).path), uint8(Path.PassThrough));
        uint256 warmPlain = landViaAcrossOnPool(plainKey, keccak256("gas-warm-ctl"), NOTIONAL, ALICE);

        console2.log("first touch  : protected", coldProtected);
        console2.log("first touch  : control  ", coldPlain);
        console2.log("first touch  : OVERHEAD ", coldProtected - coldPlain);
        console2.log("steady state : protected", warmProtected);
        console2.log("steady state : control  ", warmPlain);
        console2.log("steady state : OVERHEAD ", warmProtected - warmPlain);

        assertLt(warmProtected - warmPlain, 60_000, "PRD section 9: Path A overhead must be below 60k");
    }

    function test_gas_oracleOverheadOnOrdinaryFlow() public {
        // What every other swapper in the pool pays for Landfall's existence.
        _warp(12);
        uint256 g = gasleft();
        swapUsdcForWeth(protectedKey, 10_000e6);
        uint256 hooked = g - gasleft();
        _warp(12);
        g = gasleft();
        swapUsdcForWeth(protectedKey, 10_000e6);
        uint256 hookedWarm = g - gasleft();
        console2.log("hooked swap (first) ", hooked);
        console2.log("hooked swap (steady)", hookedWarm);
        assertLt(hookedWarm, 130_000, "an ordinary swap must stay in the normal v4 range");
    }

    // =======================================================================================
    // graceful degradation (PRD section 7 attack 9, section 15.3)
    // =======================================================================================

    function test_emergencyDisableDegradesToPlainSwap() public {
        bytes32 h = keccak256("disabled");
        registerAs(RELAYER, h, defaultParams(NOTIONAL, 200));
        _warp(90);
        hook.emergencyDisable();

        uint160 priceBefore = spotSqrtPrice(protectedId);
        uint256 reserveBefore = reserve.inventory(c1);

        vm.recordLogs();
        landViaAcross(h, NOTIONAL, ALICE);
        Decision memory d = decodeDecision(vm.getRecordedLogs());

        assertEq(uint8(d.path), uint8(Path.Decline));
        assertEq(uint8(d.reason), uint8(DeclineReason.HookDisabled));
        assertLt(spotSqrtPrice(protectedId), priceBefore, "the pool executed the swap normally");
        assertEq(reserve.inventory(c1), reserveBefore, "the reserve is untouched when disabled");
    }

    function test_ordinarySwapsStillWorkWhenDisabled() public {
        hook.emergencyDisable();
        uint256 before = weth.balanceOf(address(this));
        swapUsdcForWeth(protectedKey, 10_000e6);
        assertGt(weth.balanceOf(address(this)), before, "a disabled hook must not brick the pool");
    }

    // =======================================================================================

    function _lockedOutOf(Arrival memory a, uint256 amountIn) internal view returns (uint256) {
        (,,, uint24 lpFee) = IPoolManager(address(manager)).getSlot0(protectedId);
        uint256 netIn = (amountIn * (1_000_000 - lpFee)) / 1_000_000;
        return PriceMath.quote(netIn, a.lockedSqrtPriceX96, a.zeroForOne);
    }
}
