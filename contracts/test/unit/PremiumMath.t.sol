// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PremiumMath} from "../../src/PremiumMath.sol";

/// @notice PRD §8.1 — premium and θ arithmetic.
contract PremiumMathTest is Test {
    uint256 constant WAD = 1e18;
    uint256 constant SQRT2_WAD = 1_414_213_562_373_095_048;

    uint256 constant NOTIONAL = 10_000e6; // 10 000 USDC
    uint256 constant SIGMA = 0.62e18; // 62% annualised
    uint256 constant K = 0.40e18;
    uint16 constant MIN_PREMIUM_BPS = 3;

    // ---- premium ---------------------------------------------------------------------------

    function test_premium_minFloor() public pure {
        // A one-second flight in a dead-calm market must still clear the floor.
        uint256 p = PremiumMath.premium(NOTIONAL, 0, 1, K, MIN_PREMIUM_BPS);
        assertEq(p, (NOTIONAL * MIN_PREMIUM_BPS) / 10_000, "floor not applied at sigma = 0");

        uint256 p2 = PremiumMath.premium(NOTIONAL, SIGMA, 1, K, MIN_PREMIUM_BPS);
        assertGe(p2, (NOTIONAL * MIN_PREMIUM_BPS) / 10_000, "premium fell below floor");
    }

    function test_premium_scalesWithSqrtT() public pure {
        // Chosen well above the floor so the max() does not mask the scaling.
        uint256 notional = 10_000_000e6;
        uint256 p1 = PremiumMath.premium(notional, SIGMA, 90, K, 0);
        uint256 p2 = PremiumMath.premium(notional, SIGMA, 180, K, 0);
        uint256 expected = (p1 * SQRT2_WAD) / WAD;
        // Exactness is bounded by one ULP of the WAD square root propagating through three
        // truncating divisions, not by anything approximate in the formula.
        assertApproxEqAbs(p2, expected, 2, "premium must scale as sqrt(T)");
    }

    function test_premium_scalesLinearlyWithNotional() public pure {
        uint256 a = PremiumMath.premium(1_000_000e6, SIGMA, 120, K, 0);
        uint256 b = PremiumMath.premium(2_000_000e6, SIGMA, 120, K, 0);
        assertApproxEqAbs(b, a * 2, 2);
    }

    function test_premium_matchesPrdWorkedExample() public pure {
        // PRD frontend §4 Inspector shows "premium charged 4.1 bps" for a 10 000 USDC arrival.
        uint256 p = PremiumMath.premium(NOTIONAL, SIGMA, 90, K, MIN_PREMIUM_BPS);
        uint256 bps = (p * 10_000) / NOTIONAL;
        assertEq(bps, 4, "expected ~4 bps at sigma=0.62, T=90s, k=0.40");
    }

    function testFuzz_premium_neverBelowFloor(uint128 notional, uint96 sigma, uint32 t) public pure {
        t = uint32(bound(t, 1, 600));
        uint256 p = PremiumMath.premium(notional, sigma, t, K, MIN_PREMIUM_BPS);
        assertGe(p, (uint256(notional) * MIN_PREMIUM_BPS) / 10_000);
    }

    // ---- theta -----------------------------------------------------------------------------

    function test_theta_clampedBelowBand() public pure {
        uint16 band = 50;
        uint16 ceiling = uint16((uint256(band) * 4) / 5); // 40

        // sigma = 0 → floor
        assertEq(PremiumMath.thetaBps(0, 90, 0.7e18, band, 8), 8);
        // enormous sigma → ceiling, never the band
        assertEq(PremiumMath.thetaBps(100e18, 600, 0.7e18, band, 8), ceiling);
        assertLt(ceiling, band, "ceiling must sit strictly below the band");
    }

    /// @dev PRD §5.4: "Invariant θ < bandBps must hold for every arrival." Asserted here across
    ///      the whole parameter space rather than only at the two configured values.
    function testFuzz_theta_alwaysBelowBand(uint96 sigma, uint32 t, uint16 band, uint16 minTheta) public pure {
        band = uint16(bound(band, 2, 10_000));
        t = uint32(bound(t, 1, 600));
        minTheta = uint16(bound(minTheta, 0, 10_000));
        uint16 theta = PremiumMath.thetaBps(sigma, t, 0.7e18, band, minTheta);
        assertLt(theta, band, "theta must be strictly below the band");
    }

    function testFuzz_clampTheta_alwaysBelowBand(uint16 fixedTheta, uint16 band, uint16 minTheta) public pure {
        band = uint16(bound(band, 2, 10_000));
        minTheta = uint16(bound(minTheta, 0, 10_000));
        uint16 theta = PremiumMath.clampTheta(fixedTheta, band, minTheta);
        assertLt(theta, band);
    }

    function test_clampTheta_passesThroughTheMvpValue() public pure {
        // MVP ships θ = 15 with band = 50: inside [8, 40], so it survives the clamp untouched.
        assertEq(PremiumMath.clampTheta(15, 50, 8), 15);
    }

    function test_theta_revertsOnDegenerateBand() public {
        vm.expectRevert(PremiumMath.BandTooSmall.selector);
        PremiumMath.clampTheta(15, 1, 8); // 1  4/5 = 0
    }

    // ---- sqrt ------------------------------------------------------------------------------

    function testFuzz_sqrt_isFloorExact(uint128 x) public pure {
        uint256 r = PremiumMath.sqrt(x);
        assertLe(r * r, x, "sqrt overshoots");
        assertGt((r + 1) * (r + 1), x, "sqrt undershoots");
    }

    function test_sqrtWad_knownValues() public pure {
        assertApproxEqAbs(PremiumMath.sqrtWad(4e18), 2e18, 1);
        assertApproxEqAbs(PremiumMath.sqrtWad(2e18), SQRT2_WAD, 1);
        assertEq(PremiumMath.sqrtWad(0), 0);
    }

    function test_sigmaFromVariance() public pure {
        // variance 0.3844 (WAD) → sigma 0.62
        assertApproxEqAbs(PremiumMath.sigmaFromVariance(0.3844e18), 0.62e18, 1e6);
    }
}
