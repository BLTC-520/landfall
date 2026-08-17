// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PriceMath} from "../../src/libraries/PriceMath.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";

/// @notice PRD §8.1 — snapshot rule and deviation measurement.
contract PriceMathTest is Test {
    uint160 constant ONE = uint160(1) << 96; // price 1.0

    function _atBps(int256 bps) internal pure returns (uint160) {
        // sqrt price for a price of (1 + bps/10 000)
        return TickMath.getSqrtPriceAtTick(int24(bps));
    }

    // ---- quote -----------------------------------------------------------------------------

    function test_quote_unitPrice() public pure {
        assertEq(PriceMath.quote(1e18, ONE, true), 1e18);
        assertEq(PriceMath.quote(1e18, ONE, false), 1e18);
    }

    function test_quote_isInverseAcrossDirections() public pure {
        uint160 p = _atBps(500);
        uint256 out = PriceMath.quote(1e18, p, true);
        uint256 back = PriceMath.quote(out, p, false);
        assertApproxEqRel(back, 1e18, 1e12); // 1e-6
    }

    function test_quote_zeroInputs() public pure {
        assertEq(PriceMath.quote(0, ONE, true), 0);
        assertEq(PriceMath.quote(1e18, 0, true), 0);
    }

    /// @dev The staged mulDiv exists so this does not overflow. A single `sqrtP²/2^64` would.
    function test_quote_survivesExtremeSqrtPrices() public pure {
        uint160 hi = TickMath.MAX_SQRT_PRICE - 1;
        uint160 lo = TickMath.MIN_SQRT_PRICE + 1;
        PriceMath.quote(1e6, lo, true);
        PriceMath.quote(1e6, hi, false);
        assertTrue(true);
    }

    // ---- deviation -------------------------------------------------------------------------

    function test_deviationBps_signAndMagnitude() public pure {
        // One tick is one basis point of price to first order.
        assertApproxEqAbs(PriceMath.deviationBps(_atBps(50), ONE), int256(50), 1);
        assertApproxEqAbs(PriceMath.deviationBps(_atBps(-50), ONE), int256(-50), 1);
        assertEq(PriceMath.deviationBps(ONE, ONE), 0);
    }

    function test_deviationBps_isClamped() public pure {
        int256 d = PriceMath.deviationBps(TickMath.MAX_SQRT_PRICE - 1, TickMath.MIN_SQRT_PRICE + 1);
        assertEq(d, PriceMath.MAX_DEVIATION_BPS);
        int256 d2 = PriceMath.deviationBps(TickMath.MIN_SQRT_PRICE + 1, TickMath.MAX_SQRT_PRICE - 1);
        assertEq(d2, -PriceMath.MAX_DEVIATION_BPS);
    }

    function test_deviationBps_zeroGuards() public pure {
        assertEq(PriceMath.deviationBps(0, ONE), 0);
        assertEq(PriceMath.deviationBps(ONE, 0), 0);
    }

    /// @dev The orientation helpers are where a sign error would silently disable Path B for one
    ///      swap direction, so both directions are asserted explicitly.
    function test_adverseBps_orientation() public pure {
        uint160 fair = ONE;
        uint160 lower = _atBps(-40);
        uint160 higher = _atBps(40);

        // zeroForOne sells currency0: a LOWER price is adverse.
        assertApproxEqAbs(PriceMath.adverseBps(lower, fair, true), int256(40), 1);
        assertApproxEqAbs(PriceMath.adverseBps(higher, fair, true), int256(-40), 1);

        // oneForZero buys currency0: a HIGHER price is adverse.
        assertApproxEqAbs(PriceMath.adverseBps(higher, fair, false), int256(40), 1);
        assertApproxEqAbs(PriceMath.adverseBps(lower, fair, false), int256(-40), 1);
    }

    function testFuzz_favourableIsNegatedAdverse(uint160 spot, uint160 ref, bool zeroForOne) public pure {
        spot = uint160(bound(spot, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        ref = uint160(bound(ref, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        assertEq(PriceMath.favourableBps(spot, ref, zeroForOne), -PriceMath.adverseBps(spot, ref, zeroForOne));
    }

    // ---- snapshot rule (PRD §6.5) -----------------------------------------------------------

    function test_snapshot_favourableToUser_bothDirections() public pure {
        uint160 spot = _atBps(-30);
        uint160 twap = _atBps(20);

        // zeroForOne (selling currency0) wants the HIGHER price ⇒ the TWAP here.
        (uint160 locked, bool fromTwap) = PriceMath.favourableSnapshot(spot, twap, true);
        assertEq(locked, twap);
        assertTrue(fromTwap);

        // oneForZero (buying currency0) wants the LOWER price ⇒ spot here.
        (locked, fromTwap) = PriceMath.favourableSnapshot(spot, twap, false);
        assertEq(locked, spot);
        assertFalse(fromTwap);
    }

    function testFuzz_snapshot_isNeverWorseThanEither(uint160 spot, uint160 twap, bool zeroForOne) public pure {
        spot = uint160(bound(spot, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        twap = uint160(bound(twap, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        (uint160 locked,) = PriceMath.favourableSnapshot(spot, twap, zeroForOne);
        if (zeroForOne) {
            assertGe(locked, spot < twap ? twap : spot);
        } else {
            assertLe(locked, spot < twap ? spot : twap);
        }
    }
}
