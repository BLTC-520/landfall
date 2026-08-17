// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LandfallTestBase} from "../utils/LandfallTestBase.sol";
import {LandfallHook} from "../../src/LandfallHook.sol";
import {LandfallReserve} from "../../src/LandfallReserve.sol";
import {PriceMath} from "../../src/libraries/PriceMath.sol";
import {PremiumMath} from "../../src/PremiumMath.sol";
import {RegisterParams, Arrival, Status, ILandfallErrors} from "../../src/interfaces/ILandfall.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @notice PRD section 8.1 - registry, snapshot rule, status machine, weighted capacity, packing.
contract RegistryTest is LandfallTestBase {
    function setUp() public {
        _deployProtocol();
        warmOracle();
    }

    // ---- snapshot (PRD section 6.5) -----------------------------------------------------------

    function test_snapshot_favourableToUser_zeroForOne() public {
        // Push spot DOWN so the (higher) TWAP is the better side for a USDC->WETH arrival.
        swapUsdcForWeth(protectedKey, 200_000e6);

        (uint160 spot, uint160 twap,,,,,) = hook.poolState(protectedId);
        assertLt(spot, twap, "setup: spot should now sit below the TWAP");

        bytes32 h = keccak256("snap-0for1");
        registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        Arrival memory a = hook.getArrival(h);
        assertEq(a.lockedSqrtPriceX96, twap, "lock must take the TWAP side, better for the user");
    }

    function test_snapshot_favourableToUser_oneForZero() public {
        // Same push: for a WETH->USDC arrival the LOWER price is better, so spot wins.
        swapUsdcForWeth(protectedKey, 200_000e6);
        (uint160 spot, uint160 twap,,,,,) = hook.poolState(protectedId);
        assertLt(spot, twap);

        bytes32 h = keccak256("snap-1for0");
        RegisterParams memory p = RegisterParams({
            key: protectedKey,
            zeroForOne: false,
            notional: 3e18,
            landBy: uint32(block.timestamp + 90)
        });
        registerAs(RELAYER, h, p);
        assertEq(hook.getArrival(h).lockedSqrtPriceX96, spot, "lock must take the spot side here");
    }

    /// @dev PRD section 7 attack 2: a pre-registration push does not merely fail, it makes the
    ///      lock better for the user. Manipulation is self-defeating on both ends of the window.
    function test_snapshot_preRegistrationPushHelpsTheUser() public {
        bytes32 clean = keccak256("clean");
        registerAs(RELAYER, clean, defaultParams(10_000e6, 90));
        uint160 lockedClean = hook.getArrival(clean).lockedSqrtPriceX96;

        swapUsdcForWeth(protectedKey, 300_000e6); // attacker pushes price against a 0->1 arrival

        bytes32 pushed = keccak256("pushed");
        registerAs(RELAYER, pushed, defaultParams(10_000e6, 90));
        uint160 lockedPushed = hook.getArrival(pushed).lockedSqrtPriceX96;

        assertApproxEqRel(lockedPushed, lockedClean, 5e15, "a push must not meaningfully poison the lock");
        assertGt(lockedPushed, spotSqrtPrice(protectedId), "lock is better than the pushed spot");
    }

    // ---- status machine ------------------------------------------------------------------------

    function test_statusMachine_noneToRegistered() public {
        bytes32 h = keccak256("sm-1");
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.None));
        registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Registered));
    }

    function test_statusMachine_cannotRegisterTwice() public {
        bytes32 h = keccak256("sm-2");
        registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        LandfallHook.Quote memory q = prepareRegistration(RELAYER, defaultParams(10_000e6, 90));
        vm.expectRevert(ILandfallErrors.AlreadyRegistered.selector);
        vm.prank(RELAYER);
        hook.register{value: q.bond}(h, defaultParams(10_000e6, 90));
    }

    function test_statusMachine_cannotExpireBeforeLandBy() public {
        bytes32 h = keccak256("sm-3");
        registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        vm.expectRevert(ILandfallErrors.NotExpiredYet.selector);
        hook.expire(h);
    }

    function test_statusMachine_cannotExpireTwice() public {
        bytes32 h = keccak256("sm-4");
        registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        _warp(200);
        hook.expire(h);
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Expired));
        vm.expectRevert(
            abi.encodeWithSelector(ILandfallErrors.IllegalStatusTransition.selector, Status.Expired, Status.Expired)
        );
        hook.expire(h);
    }

    function test_statusMachine_cannotExpireALandedArrival() public {
        bytes32 h = keccak256("sm-5");
        uint128 notional = 10_000e6;
        registerAs(RELAYER, h, defaultParams(notional, 120));
        _warp(30);
        landViaAcross(h, notional, ALICE);
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Landed));
        _warp(200);
        vm.expectRevert(
            abi.encodeWithSelector(ILandfallErrors.IllegalStatusTransition.selector, Status.Landed, Status.Expired)
        );
        hook.expire(h);
    }

    /// @dev A landing after `landBy` is not a landing at all - the swap goes through as ordinary
    ///      v4 flow and the arrival stays expirable (PRD section 7 attack 7).
    function test_lateFillIsAnOrdinarySwap() public {
        bytes32 h = keccak256("sm-6");
        uint128 notional = 10_000e6;
        registerAs(RELAYER, h, defaultParams(notional, 60));
        _warp(120);
        landViaAcross(h, notional, ALICE);
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Registered), "late fill must not land");
        hook.expire(h);
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Expired));
    }

    // ---- registration edge cases (PRD section 8.2 item 7) --------------------------------------

    function test_register_rejectsZeroNotional() public {
        vm.expectRevert(ILandfallErrors.ZeroNotional.selector);
        hook.register{value: 1 ether}(keccak256("z"), defaultParams(0, 90));
    }

    function test_register_rejectsWindowInPast() public {
        RegisterParams memory p = defaultParams(10_000e6, 90);
        p.landBy = uint32(block.timestamp);
        vm.expectRevert(ILandfallErrors.WindowInPast.selector);
        hook.register{value: 1 ether}(keccak256("p"), p);
    }

    function test_register_rejectsWindowTooLong() public {
        vm.expectRevert(ILandfallErrors.WindowTooLong.selector);
        hook.register{value: 1 ether}(keccak256("w"), defaultParams(10_000e6, 601));
    }

    function test_register_rejectsInsufficientBond() public {
        vm.expectRevert(ILandfallErrors.InsufficientBond.selector);
        hook.register{value: 0}(keccak256("b"), defaultParams(10_000e6, 90));
    }

    function test_register_rejectsUnknownPool() public {
        PoolKey memory unknown = PoolKey(c0, c1, 3000, 60, IHooks(address(hook)));
        RegisterParams memory p =
            RegisterParams({key: unknown, zeroForOne: true, notional: 10_000e6, landBy: uint32(block.timestamp + 90)});
        vm.expectRevert(ILandfallErrors.UnknownPool.selector);
        hook.register{value: 1 ether}(keccak256("u"), p);
    }

    function test_register_rateLimited() public {
        // Eight registrations in one block are allowed; the ninth is not.
        for (uint256 i; i < 8; ++i) {
            registerAs(address(this), keccak256(abi.encode("rl", i)), defaultParams(1_000e6, 90));
        }
        LandfallHook.Quote memory q = prepareRegistration(address(this), defaultParams(1_000e6, 90));
        vm.expectRevert(ILandfallErrors.RegistrationRateLimited.selector);
        hook.register{value: q.bond}(keccak256("rl-9"), defaultParams(1_000e6, 90));
    }

    // ---- weighted solvency capacity (PRD section 5.5 / 13.3) -----------------------------------

    function test_solvencyCapacity_reducesRemainingCapacity() public {
        (uint256 committedBefore,) = hook.solvency(c1);
        bytes32 h = keccak256("cap-1");
        registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        (uint256 committedAfter, uint256 held) = hook.solvency(c1);

        Arrival memory a = hook.getArrival(h);
        assertEq(committedAfter - committedBefore, a.exposure, "capacity must fall by the arrival exposure");
        assertLe(committedAfter, held, "solvency invariant");
        assertGt(a.exposure, 0);
    }

    /// @dev PRD section 13.3 - the sum is weighted per arrival from the first commit, even though
    ///      the MVP writes a uniform pool band into every arrival.
    function test_solvencyCapacity_isWeightedPerArrival() public {
        hook.setPoolBand(protectedId, 50);
        bytes32 h1 = keccak256("cap-w1");
        registerAs(RELAYER, h1, defaultParams(10_000e6, 90));
        uint128 e1 = hook.getArrival(h1).exposure;

        hook.setPoolBand(protectedId, 100); // a different band for the next arrival
        bytes32 h2 = keccak256("cap-w2");
        registerAs(RELAYER, h2, defaultParams(10_000e6, 90));
        uint128 e2 = hook.getArrival(h2).exposure;

        assertEq(hook.getArrival(h1).bandBps, 50);
        assertEq(hook.getArrival(h2).bandBps, 100);
        assertApproxEqRel(uint256(e2), uint256(e1) * 2, 1e14, "exposure must track each arrival's own band");

        (uint256 committed,) = hook.solvency(c1);
        assertEq(committed, uint256(e1) + uint256(e2), "committed must be the weighted sum");
    }

    function test_solvencyCapacity_exhaustionReverts() public {
        // Drain the reserve to a sliver, then ask for more capacity than remains.
        reserve.withdraw(c1, address(this), 599e18);
        RegisterParams memory p = defaultParams(50_000_000e6, 90);
        LandfallHook.Quote memory q = prepareRegistration(RELAYER, p);
        vm.expectRevert(ILandfallErrors.InsufficientReserveCapacity.selector);
        vm.prank(RELAYER);
        hook.register{value: q.bond}(keccak256("cap-x"), p);
    }

    function test_capacityIsFreedOnExpiry() public {
        bytes32 h = keccak256("cap-free");
        registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        (uint256 committed,) = hook.solvency(c1);
        assertGt(committed, 0);
        _warp(200);
        hook.expire(h);
        (uint256 after_,) = hook.solvency(c1);
        assertEq(after_, 0, "expiry must free the committed exposure");
    }

    function test_capacityIsFreedOnLanding() public {
        bytes32 h = keccak256("cap-land");
        uint128 notional = 10_000e6;
        registerAs(RELAYER, h, defaultParams(notional, 120));
        _warp(30);
        landViaAcross(h, notional, ALICE);
        (uint256 committed,) = hook.solvency(c1);
        assertEq(committed, 0);
    }

    /// @dev The reserve must refuse to withdraw capital it has already promised, or the §8.4
    ///      invariant could be broken by an ordinary operator action.
    function test_reserveRefusesWithdrawalThatWouldBreakSolvency() public {
        bytes32 h = keccak256("cap-guard");
        registerAs(RELAYER, h, defaultParams(1_000_000e6, 120));
        (uint256 committed, uint256 held) = hook.solvency(c1);
        assertGt(committed, 0);
        vm.expectRevert(
            abi.encodeWithSelector(
                LandfallReserve.WouldBreakSolvency.selector, Currency.unwrap(c1), held, held, committed
            )
        );
        reserve.withdraw(c1, address(this), held);
    }

    // ---- bond and premium ----------------------------------------------------------------------

    function test_bondForfeitsToReserveOnExpiry() public {
        bytes32 h = keccak256("bond-1");
        (, uint96 bond) = registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        uint256 before = reserve.bondsForfeited();
        _warp(200);
        hook.expire(h);
        assertEq(reserve.bondsForfeited() - before, bond, "forfeited bond must reach the reserve");
    }

    function test_bondRefundsToRegistrantOnLanding() public {
        bytes32 h = keccak256("bond-2");
        uint128 notional = 10_000e6;
        (, uint96 bond) = registerAs(RELAYER, h, defaultParams(notional, 120));
        _warp(30);
        landViaAcross(h, notional, ALICE);

        uint256 before = RELAYER.balance;
        vm.prank(RELAYER);
        hook.claimBond(h);
        assertEq(RELAYER.balance - before, bond, "the registrant gets the whole bond back");
        assertEq(hook.getArrival(h).bond, 0, "claiming must not be replayable");
        vm.prank(RELAYER);
        assertEq(hook.claimBond(h), 0);
    }

    function test_premiumSplitsSeventyThirty() public {
        bytes32 h = keccak256("prem-1");
        (uint128 premium,) = registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        assertGt(premium, 0);

        uint256 toLps = (uint256(premium) * 7000) / 10_000;
        uint256 toReserve = premium - toLps;
        assertEq(hook.pendingDonation(protectedId, c0), toLps, "70% earmarked for LPs");
        assertEq(reserve.premiumRetained(c0), toReserve, "30% retained by the reserve");
    }

    function test_flushDonationsPaysLps() public {
        bytes32 h = keccak256("prem-2");
        registerAs(RELAYER, h, defaultParams(10_000e6, 90));
        uint256 pending = hook.pendingDonation(protectedId, c0);
        assertGt(pending, 0);

        uint256 managerBefore = usdc.balanceOf(address(manager));
        hook.flushDonations(protectedKey);
        assertEq(hook.pendingDonation(protectedId, c0), 0, "pending must clear");
        assertEq(usdc.balanceOf(address(manager)) - managerBefore, pending, "donation must reach the pool");
    }

    // ---- third-party registration (PRD section 6.4 / 13.4) --------------------------------------

    function test_thirdPartyRegistrationBindsOnlyTheBondRefund() public {
        // A relayer registers on the user's behalf. The user never touches the destination chain.
        bytes32 h = keccak256("relayer-registers");
        uint128 notional = 10_000e6;
        (, uint96 bond) = registerAs(RELAYER, h, defaultParams(notional, 120));
        assertEq(hook.getArrival(h).registrant, RELAYER);

        _warp(30);
        uint256 aliceBefore = weth.balanceOf(ALICE);
        landViaAcross(h, notional, ALICE);

        assertGt(weth.balanceOf(ALICE) - aliceBefore, 0, "payout follows the handler's recipient");
        assertEq(weth.balanceOf(RELAYER), 20_000e18, "registrant receives no swap proceeds");
        assertEq(hook.getArrival(h).bond, bond, "registrant controls only the bond refund");
    }

    function test_registerForIsAliasOfRegister() public {
        bytes32 h = keccak256("registerFor");
        RegisterParams memory p = defaultParams(10_000e6, 90);
        LandfallHook.Quote memory q = hook.quoteRegistration(p);
        deal(address(usdc), RELAYER, q.premium + 1e12);
        vm.startPrank(RELAYER);
        usdc.approve(address(hook), type(uint256).max);
        hook.registerFor{value: q.bond}(h, p);
        vm.stopPrank();
        assertEq(uint8(hook.getArrival(h).status), uint8(Status.Registered));
        assertEq(hook.getArrival(h).registrant, RELAYER);
    }

    // ---- struct packing ---------------------------------------------------------------------------

    function test_arrivalPacking_roundTripsWithoutCollision() public {
        bytes32 h = keccak256("pack");
        uint128 notional = 123_456_789e3;
        uint32 landBy = uint32(block.timestamp + 137);
        RegisterParams memory p =
            RegisterParams({key: protectedKey, zeroForOne: true, notional: notional, landBy: landBy});
        registerAs(RELAYER, h, p);

        Arrival memory a = hook.getArrival(h);
        assertEq(a.registrant, RELAYER);
        assertTrue(a.zeroForOne);
        assertEq(a.bandBps, 50);
        assertEq(uint8(a.status), uint8(Status.Registered));
        assertEq(a.registeredAt, uint32(block.timestamp));
        assertEq(a.landBy, landBy);
        assertEq(a.notional, notional);
        assertEq(a.thetaBps, 15);
        assertGt(a.lockedSqrtPriceX96, 0);
        assertGt(a.bond, 0);
        assertGt(a.premium, 0);
        assertGt(a.exposure, 0);
    }

    // ---- emergency ---------------------------------------------------------------------------------

    function test_onlyOwnerCanDisable() public {
        vm.prank(ALICE);
        vm.expectRevert(ILandfallErrors.NotOwner.selector);
        hook.emergencyDisable();
        hook.emergencyDisable();
        assertTrue(hook.emergencyDisabled());
    }
}
