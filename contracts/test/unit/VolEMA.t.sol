// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {VolEMAHarness} from "./VolEMAHarness.sol";
import {VolEMA} from "../../src/VolEMA.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";

/// @notice PRD §8.1 — 256-slot ring buffer, TWAP, and the realised-volatility EMA.
contract VolEMATest is Test {
    VolEMAHarness h;

    function setUp() public {
        h = new VolEMAHarness();
        h.initialize(0, 1_000);
    }

    // ---- ring buffer -------------------------------------------------------------------------

    function test_volEMA_ringBuffer() public {
        // Fill past a full wrap and check the buffer neither aliases nor loses ordering.
        uint32 t = 1_000;
        for (uint256 i = 1; i <= 300; ++i) {
            t += 12;
            h.write(int24(int256(i % 50)), t);
        }
        assertEq(h.cardinality(), 256, "cardinality should saturate at 256");
        assertEq(h.index(), uint16(300 % 256), "index should wrap modulo 256");

        // Every slot is initialised and timestamps are strictly increasing in logical order.
        uint16 base = uint16((h.index() + 1) % 256);
        uint32 prev;
        for (uint16 i; i < 256; ++i) {
            (uint32 ts,,, bool init) = h.observationAt(uint16((base + i) % 256));
            assertTrue(init, "uninitialised slot after a full wrap");
            if (i > 0) assertGt(ts, prev, "ring buffer lost ordering at wraparound");
            prev = ts;
        }
    }

    function test_write_isIdempotentWithinABlock() public {
        h.write(100, 1_012);
        uint16 idx = h.index();
        h.write(200, 1_012);
        assertEq(h.index(), idx, "a second write in the same block must be a no-op");
    }

    function test_write_onUninitialisedStateSeeds() public {
        VolEMAHarness fresh = new VolEMAHarness();
        fresh.write(42, 5_000);
        assertEq(fresh.cardinality(), 1);
        (uint32 ts,, int24 tick, bool init) = fresh.observationAt(0);
        assertEq(ts, 5_000);
        assertEq(tick, 42);
        assertTrue(init);
    }

    // ---- TWAP -------------------------------------------------------------------------------

    function test_consult_constantTickReturnsThatTick() public {
        uint32 t = 1_000;
        for (uint256 i; i < 10; ++i) {
            t += 12;
            h.write(500, t);
        }
        (int24 mean, uint32 window) = h.consult(500, t, 60);
        assertEq(window, 60);
        assertEq(mean, 500);
    }

    function test_consult_clampsToAvailableHistory() public {
        h.write(100, 1_010);
        (, uint32 window) = h.consult(100, 1_010, 60);
        assertEq(window, 10, "should clamp to the 10 s the buffer actually covers");
        (,, bool fresh) = h.consultSqrtPrice(100, 1_010);
        assertFalse(fresh, "10 s is below MIN_WINDOW and must read as stale");
    }

    function test_consult_freshAtTwentySeconds() public {
        h.write(100, 1_020);
        (,, bool fresh) = h.consultSqrtPrice(100, 1_020);
        assertTrue(fresh, "20 s is exactly MIN_WINDOW");
    }

    /// @dev The property Path B depends on: a single late spike moves the mean by roughly its
    ///      share of the window, so a one-block push cannot drag a 60 s TWAP to spot.
    function test_consult_resistsASingleBlockSpike() public {
        uint32 t = 1_000;
        for (uint256 i; i < 20; ++i) {
            t += 12;
            h.write(0, t);
        }
        // A spike arriving right now contributes zero elapsed time to the cumulative.
        (int24 mean,) = h.consult(1_000, t, 60);
        assertEq(mean, 0, "a same-instant spike must not move the TWAP at all");

        // One block later it contributes 12 s out of 60.
        h.write(1_000, t + 12);
        (int24 mean2,) = h.consult(1_000, t + 12, 60);
        assertApproxEqAbs(int256(mean2), int256(200), 5, "12/60 of a 1000-tick spike ~ 200");
    }

    function test_consult_extrapolatesForwardFromStaleBuffer() public {
        uint32 t = 1_000;
        for (uint256 i; i < 10; ++i) {
            t += 12;
            h.write(0, t);
        }
        // No writes for 5 minutes; the current tick is what prevailed throughout.
        (int24 mean, uint32 window) = h.consult(777, t + 300, 60);
        assertEq(window, 60);
        assertEq(mean, 777, "the whole window is covered by the extrapolated current tick");
    }

    function test_consult_negativeTicksRoundTowardNegativeInfinity() public {
        uint32 t = 1_000;
        for (uint256 i; i < 10; ++i) {
            t += 12;
            h.write(-333, t);
        }
        (int24 mean,) = h.consult(-333, t, 60);
        assertEq(mean, -333);
    }

    function test_consultSqrtPrice_matchesTickMath() public {
        uint32 t = 1_000;
        for (uint256 i; i < 10; ++i) {
            t += 12;
            h.write(1_234, t);
        }
        (uint160 sqrtP,, bool fresh) = h.consultSqrtPrice(1_234, t);
        assertTrue(fresh);
        assertEq(sqrtP, TickMath.getSqrtPriceAtTick(1_234));
    }

    // ---- volatility --------------------------------------------------------------------------

    function test_sigma_isZeroForAFlatPool() public {
        uint32 t = 1_000;
        for (uint256 i; i < 30; ++i) {
            t += 12;
            h.write(0, t);
        }
        assertEq(h.sigmaWad(), 0, "a pool that never moves has no realised volatility");
    }

    function test_sigma_risesWithMovement() public {
        uint32 t = 1_000;
        int24 tick;
        for (uint256 i; i < 60; ++i) {
            t += 12;
            tick = int24(int256(i % 2 == 0 ? int256(4) : int256(-4)));
            h.write(tick, t);
        }
        uint256 sigma = h.sigmaWad();
        assertGt(sigma, 0, "an oscillating pool must register volatility");
        assertLt(sigma, 10e18, "sigma must stay inside the 1000% cap");
    }

    function test_sigma_isCapped() public {
        uint32 t = 1_000;
        // Alternate across an enormous range every second.
        for (uint256 i; i < 40; ++i) {
            t += 1;
            h.write(int24(int256(i % 2 == 0 ? int256(500_000) : int256(-500_000))), t);
        }
        assertLe(h.varianceEmaWad(), VolEMA.MAX_VARIANCE_WAD, "variance must be capped");
        assertLe(h.sigmaWad(), 10e18);
    }

    function testFuzz_consult_neverReverts(int24 tick, uint32 dt, uint8 writes) public {
        tick = int24(bound(tick, TickMath.MIN_TICK + 1, TickMath.MAX_TICK - 1));
        dt = uint32(bound(dt, 1, 3_600));
        uint32 t = 1_000;
        for (uint256 i; i < writes; ++i) {
            t += dt;
            h.write(tick, t);
        }
        h.consult(tick, t + dt, 60);
        assertTrue(true);
    }
}
