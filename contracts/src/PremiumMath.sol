// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title PremiumMath
/// @notice PRD §5.1 premium, §5.3 θ, §5.4 decline tolerance. Pure arithmetic, no storage.
library PremiumMath {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant BPS = 10_000;
    uint256 internal constant SECONDS_PER_YEAR = 31_536_000;

    /// @dev θ is clamped ABOVE by `bandBps · MAX_THETA_NUM / MAX_THETA_DEN`, deliberately a
    ///      fraction of the band rather than an absolute constant. PRD §5.4 deviation note:
    ///      with an absolute ceiling and a per-arrival band, a low-band arrival could produce
    ///      θ ≥ bandBps and silently break the ordering the invariant suite asserts.
    uint256 internal constant MAX_THETA_NUM = 4;
    uint256 internal constant MAX_THETA_DEN = 5;

    error BandTooSmall();

    /// @notice √(T years) in WAD, where T is given in seconds.
    function sqrtTimeWad(uint256 tSeconds) internal pure returns (uint256) {
        if (tSeconds == 0) return 0;
        // T in years, WAD-scaled. Multiply first: tSeconds is small, WAD is exact.
        uint256 tYearsWad = (tSeconds * WAD) / SECONDS_PER_YEAR;
        return sqrtWad(tYearsWad);
    }

    /// @notice √x for a WAD-scaled x, returned WAD-scaled.
    /// @dev √(x/1e18) · 1e18 = √(x · 1e18). Computed exactly (floor) via `sqrt`.
    function sqrtWad(uint256 xWad) internal pure returns (uint256) {
        if (xWad == 0) return 0;
        return sqrt(xWad * WAD);
    }

    /// @notice Floor integer square root (Babylonian, seeded by bit-length). Exact.
    function sqrt(uint256 x) internal pure returns (uint256 z) {
        if (x == 0) return 0;
        // Seed with 2^(ceil(bitlen/2)) so the iteration converges in ≤ 7 steps.
        uint256 xx = x;
        uint256 r = 1;
        if (xx >= 0x100000000000000000000000000000000) { xx >>= 128; r <<= 64; }
        if (xx >= 0x10000000000000000) { xx >>= 64; r <<= 32; }
        if (xx >= 0x100000000) { xx >>= 32; r <<= 16; }
        if (xx >= 0x10000) { xx >>= 16; r <<= 8; }
        if (xx >= 0x100) { xx >>= 8; r <<= 4; }
        if (xx >= 0x10) { xx >>= 4; r <<= 2; }
        if (xx >= 0x4) { r <<= 1; }

        unchecked {
            r = (r + x / r) >> 1;
            r = (r + x / r) >> 1;
            r = (r + x / r) >> 1;
            r = (r + x / r) >> 1;
            r = (r + x / r) >> 1;
            r = (r + x / r) >> 1;
            r = (r + x / r) >> 1;
            uint256 r1 = x / r;
            z = r < r1 ? r : r1;
        }
    }

    /// @notice `premium = max(MIN_PREMIUM, notional × k × σ̂ × √T)` — PRD §5.1.
    /// @param notional Expected amountIn, input-token units.
    /// @param sigmaWad Annualised realised volatility, WAD (0.62e18 = 62%).
    /// @param tSeconds `landBy − registeredAt`.
    /// @param kWad Risk load coefficient, WAD (MVP 0.40e18).
    /// @param minPremiumBps Floor, bps of notional (MVP 3).
    function premium(uint256 notional, uint256 sigmaWad, uint256 tSeconds, uint256 kWad, uint16 minPremiumBps)
        internal
        pure
        returns (uint256)
    {
        uint256 floor_ = (notional * minPremiumBps) / BPS;
        // Staged so the intermediate never exceeds notional · max(k,σ,√T); each factor is ≤ ~1e19.
        uint256 p = (notional * kWad) / WAD;
        p = (p * sigmaWad) / WAD;
        p = (p * sqrtTimeWad(tSeconds)) / WAD;
        return p > floor_ ? p : floor_;
    }

    /// @notice Variable θ per PRD §5.3, clamped to [minThetaBps, bandBps·4/5].
    /// @dev Shipped behind `useVariableTheta` (default false ⇒ fixed 15 bps). The clamp is
    ///      unit-tested across the whole σ̂ range regardless, because the invariant
    ///      θ < bandBps must hold by construction, not by configuration.
    function thetaBps(uint256 sigmaWad, uint256 tSeconds, uint256 kThetaWad, uint16 bandBps, uint16 minThetaBps)
        internal
        pure
        returns (uint16)
    {
        uint256 ceil_ = (uint256(bandBps) * MAX_THETA_NUM) / MAX_THETA_DEN;
        if (ceil_ == 0) revert BandTooSmall();

        uint256 raw = (sigmaWad * kThetaWad) / WAD;
        raw = (raw * sqrtTimeWad(tSeconds)) / WAD; // WAD fraction
        uint256 bps = (raw * BPS) / WAD;

        if (bps < minThetaBps) bps = minThetaBps;
        // Ceiling applied LAST so θ < bandBps holds even when minThetaBps is misconfigured high.
        if (bps > ceil_) bps = ceil_;
        return uint16(bps);
    }

    /// @notice Clamp a fixed θ into the same band-derived envelope.
    /// @dev Used by the fixed-θ MVP path so that a governance setter cannot produce θ ≥ band.
    function clampTheta(uint16 fixedThetaBps, uint16 bandBps, uint16 minThetaBps) internal pure returns (uint16) {
        uint256 ceil_ = (uint256(bandBps) * MAX_THETA_NUM) / MAX_THETA_DEN;
        if (ceil_ == 0) revert BandTooSmall();
        uint256 bps = fixedThetaBps;
        if (bps < minThetaBps) bps = minThetaBps;
        if (bps > ceil_) bps = ceil_;
        return uint16(bps);
    }

    /// @notice σ̂ from an annualised variance EMA. Both WAD.
    function sigmaFromVariance(uint256 varianceWad) internal pure returns (uint256) {
        return sqrtWad(varianceWad);
    }
}
