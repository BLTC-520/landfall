// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "v4-core/src/libraries/FullMath.sol";

/// @title PriceMath
/// @notice Spot-price quoting and signed deviation measurement on sqrtPriceX96 values.
/// @dev Every conversion is staged through two `mulDiv`s rather than forming `sqrtP²` in one
///      step. Forming `sqrtP² / 2^64` directly overflows uint256 near the top of the tick
///      range (max sqrtPriceX96 ≈ 1.46e48 ⇒ price ≈ 1.2e77, within a factor of 10 of
///      `type(uint256).max`). The staged form never holds a value larger than
///      `amountIn · sqrtP / 2^96`, which is bounded by the token supply.
library PriceMath {
    uint256 internal constant Q96 = 0x1000000000000000000000000; // 2^96
    uint256 internal constant BPS = 10_000;

    /// @dev Deviations are clamped to ±100 000 bps (±1000%). Beyond that the number is
    ///      meaningless for path selection and only invites overflow in downstream int math.
    int256 internal constant MAX_DEVIATION_BPS = 100_000;

    uint256 private constant RATIO_ONE = 1e9;

    /// @notice Quote an exact-input swap at a fixed price, ignoring liquidity and fees.
    /// @param amountIn Input amount in input-token units.
    /// @param sqrtPriceX96 The price to quote at.
    /// @param zeroForOne True when selling currency0 for currency1.
    /// @return amountOut Output amount in output-token units.
    function quote(uint256 amountIn, uint160 sqrtPriceX96, bool zeroForOne)
        internal
        pure
        returns (uint256 amountOut)
    {
        if (amountIn == 0 || sqrtPriceX96 == 0) return 0;
        if (zeroForOne) {
            // out = in · (sqrtP / 2^96)²
            uint256 t = FullMath.mulDiv(amountIn, uint256(sqrtPriceX96), Q96);
            amountOut = FullMath.mulDiv(t, uint256(sqrtPriceX96), Q96);
        } else {
            // out = in · (2^96 / sqrtP)²
            uint256 t = FullMath.mulDiv(amountIn, Q96, uint256(sqrtPriceX96));
            amountOut = FullMath.mulDiv(t, Q96, uint256(sqrtPriceX96));
        }
    }

    /// @notice Signed deviation of `spot` from `reference`, in bps of PRICE (not sqrt price).
    /// @dev Positive ⇒ price(spot) > price(reference), i.e. currency0 is dearer than the
    ///      reference says.
    function deviationBps(uint160 spot, uint160 ref) internal pure returns (int256) {
        if (ref == 0 || spot == 0) return 0;
        // Clamp the sqrt-price ratio BEFORE squaring it. Across the full tick range the ratio
        // spans ~3.4e38, and `r · r` would overflow uint256 long before the clamp below could
        // apply. A sqrt ratio past 100x is a price ratio past 10 000x, three orders of magnitude
        // beyond MAX_DEVIATION_BPS, so saturating here loses nothing a caller could use.
        if (uint256(spot) > uint256(ref) * 100) return MAX_DEVIATION_BPS;
        if (uint256(ref) > uint256(spot) * 100) return -MAX_DEVIATION_BPS;
        // sqrt-price ratio, scaled 1e9
        uint256 r = FullMath.mulDiv(uint256(spot), RATIO_ONE, uint256(ref));
        // price ratio, scaled 1e9
        uint256 ratio = FullMath.mulDiv(r, r, RATIO_ONE);
        int256 diff = int256(ratio) - int256(RATIO_ONE);
        int256 bps = (diff * int256(BPS)) / int256(RATIO_ONE);
        if (bps > MAX_DEVIATION_BPS) return MAX_DEVIATION_BPS;
        if (bps < -MAX_DEVIATION_BPS) return -MAX_DEVIATION_BPS;
        return bps;
    }

    /// @notice Deviation of `spot` from `reference` expressed from the ARRIVAL's point of view.
    /// @dev Positive ⇒ adverse for the arrival (worse execution than the reference implies).
    ///      For a zeroForOne arrival the user is selling currency0, so a LOWER price is adverse.
    ///      For oneForZero the user is buying currency0, so a HIGHER price is adverse.
    function adverseBps(uint160 spot, uint160 ref, bool zeroForOne) internal pure returns (int256) {
        int256 d = deviationBps(spot, ref);
        return zeroForOne ? -d : d;
    }

    /// @notice Deviation of `spot` from `reference` expressed as "better for the arrival".
    /// @dev Exactly `-adverseBps`. Named separately because §4.4's decline rule reads in this
    ///      direction and a reader should not have to negate in their head.
    function favourableBps(uint160 spot, uint160 ref, bool zeroForOne) internal pure returns (int256) {
        int256 d = deviationBps(spot, ref);
        return zeroForOne ? d : -d;
    }

    /// @notice The snapshot rule from PRD §6.5: pick whichever of spot and TWAP is better
    ///         for THIS arrival's direction.
    /// @return locked The chosen sqrt price.
    /// @return fromTwap True when the TWAP side was chosen (surfaced in `ArrivalRegistered`
    ///         so the frontend's "snapshot rule applied" row has a source, not a derivation).
    function favourableSnapshot(uint160 spot, uint160 twap, bool zeroForOne)
        internal
        pure
        returns (uint160 locked, bool fromTwap)
    {
        if (zeroForOne) {
            // selling currency0 — a HIGHER price gives the user more currency1
            fromTwap = twap > spot;
        } else {
            // selling currency1 — a LOWER price gives the user more currency0
            fromTwap = twap < spot;
        }
        locked = fromTwap ? twap : spot;
    }
}
