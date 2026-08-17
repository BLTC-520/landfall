// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/console2.sol";
import {LandfallTestBase} from "../utils/LandfallTestBase.sol";
import {RegisterParams, Arrival, Path, DeclineReason, Status} from "../../src/interfaces/ILandfall.sol";
import {LandfallHook} from "../../src/LandfallHook.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";

/// @notice Phase-0 exit criterion (PRD §12): the hook deploys at a CREATE2-mined address whose
///         low bits match the §6.2 bitmap, installs on a real `PoolManager`, and every permitted
///         callback actually fires.
contract SmokeTest is LandfallTestBase {
    function setUp() public {
        _deployProtocol();
    }

    function test_hookAddressMatchesPermissionBitmap() public view {
        assertEq(uint160(address(hook)) & 0x3FFF, EXPECTED_HOOK_FLAGS, "low 14 bits != 0x10CC");

        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.afterInitialize, "afterInitialize");
        assertTrue(p.beforeSwap, "beforeSwap");
        assertTrue(p.afterSwap, "afterSwap");
        assertTrue(p.beforeSwapReturnDelta, "beforeSwapReturnDelta");
        assertTrue(p.afterSwapReturnDelta, "afterSwapReturnDelta");
        assertFalse(p.beforeInitialize);
        assertFalse(p.beforeAddLiquidity);
        assertFalse(p.afterAddLiquidity);
        assertFalse(p.beforeRemoveLiquidity);
        assertFalse(p.afterRemoveLiquidity);
        assertFalse(p.beforeDonate);
        assertFalse(p.afterDonate);
        assertFalse(p.afterAddLiquidityReturnDelta);
        assertFalse(p.afterRemoveLiquidityReturnDelta);
    }

    function test_afterInitializeRecordedThePool() public view {
        (uint16 index, uint16 cardinality) = hook.oracleCardinality(protectedId);
        assertEq(index, 0);
        assertEq(cardinality, 1, "afterInitialize should have seeded one observation");
    }

    function test_beforeSwapWritesObservations() public {
        (, uint16 cardBefore) = hook.oracleCardinality(protectedId);
        _warp(15);
        swapUsdcForWeth(protectedKey, 1_000e6);
        (, uint16 cardAfter) = hook.oracleCardinality(protectedId);
        assertEq(cardAfter, cardBefore + 1, "swap should append an observation");
    }

    function test_oracleWarmsToASixtySecondWindow() public {
        warmOracle();
        (uint160 spot, uint160 twap, uint32 window, bool fresh,,,) = hook.poolState(protectedId);
        assertTrue(fresh, "oracle should be fresh after warm-up");
        assertEq(window, 60, "should cover the full 60 s target");
        assertGt(spot, 0);
        assertGt(twap, 0);
        console2.log("spot ", spot);
        console2.log("twap ", twap);
    }

    function test_registerThenPathA() public {
        warmOracle();
        bytes32 relayHash = keccak256("smoke-A");
        uint128 notional = 10_000e6;
        registerAs(RELAYER, relayHash, defaultParams(notional, 90));

        Arrival memory a = hook.getArrival(relayHash);
        assertEq(uint8(a.status), uint8(Status.Registered));
        assertEq(a.bandBps, 50);
        assertEq(a.thetaBps, 15);
        assertGt(a.lockedSqrtPriceX96, 0);

        _warp(60);
        uint256 before = weth.balanceOf(ALICE);
        landViaAcross(relayHash, notional, ALICE);
        uint256 received = weth.balanceOf(ALICE) - before;

        assertEq(uint8(hook.getArrival(relayHash).status), uint8(Status.Landed));
        assertGt(received, 0, "user received nothing");
        console2.log("Path A user received (wei WETH)", received);
        assertSolvent();
    }

    function test_registerThenPathB() public {
        warmOracle();
        bytes32 relayHash = keccak256("smoke-B");
        uint128 notional = 10_000e6;
        registerAs(RELAYER, relayHash, defaultParams(notional, 120));

        _warp(60);

        // attacker pushes the pool hard against the arrival
        bot.arm(c0);
        vm.prank(address(bot));
        bot.frontrun(protectedKey, true, 60_000e6);

        (,,,,,, uint160 spotAfter) = (0, 0, 0, 0, 0, 0, spotSqrtPrice(protectedId));
        console2.log("spot after frontrun", spotAfter);

        uint256 before = weth.balanceOf(ALICE);
        landViaAcross(relayHash, notional, ALICE);
        uint256 received = weth.balanceOf(ALICE) - before;
        console2.log("Path B user received (wei WETH)", received);

        assertEq(uint8(hook.getArrival(relayHash).status), uint8(Status.Landed));
        assertGt(received, 0);
        assertSolvent();
    }
}
