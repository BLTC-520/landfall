// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PremiumMath} from "./PremiumMath.sol";

/// @title VolEMA
/// @notice One 256-slot ring buffer serving two purposes (PRD §6.5): a 60-second arithmetic-mean
///         tick TWAP, and an EMA of realised annualised variance.
/// @dev Vanilla v4 pools ship no oracle, so the hook maintains its own. Observations are written
///      from `beforeSwap` with the PRE-swap tick, which is exactly the tick that prevailed over
///      the interval since the previous observation — the same convention as Uniswap v3's
///      `Oracle.write`.
///
///      The bitmap in PRD §6.2 grants the hook no liquidity or donate callbacks, so swaps and
///      pool initialisation are the only write points. That is a deliberate accepted limitation:
///      a pool with no swap flow has a stale buffer, and a stale buffer declines rather than
///      guesses. See `consult` / `STALE`.
library VolEMA {
    /// @dev One storage slot: 32 + 56 + 24 + 8 = 120 bits.
    struct Observation {
        uint32 blockTimestamp;
        int56 tickCumulative;
        int24 tick;
        bool initialized;
    }

    struct State {
        Observation[256] observations;
        uint16 index;
        uint16 cardinality;
        // --- realised volatility ---
        uint128 varianceEmaWad; // annualised variance, WAD
        uint32 lastVolTs;
        int24 lastVolTick;
        bool volInitialized;
    }

    uint16 internal constant CARDINALITY = 256;

    /// @dev ln(1.0001) · 1e18. One tick is one basis point of price to first order; this is the
    ///      exact factor, so a tick delta converts to a log return with no calibration constant.
    uint256 internal constant LN_1_0001_WAD = 99_995_000_333_308;

    uint256 internal constant WAD = 1e18;
    uint256 internal constant SECONDS_PER_YEAR = 31_536_000;

    /// @dev EMA smoothing: new = (old·(DEN−1) + sample)/DEN. 16 ⇒ ~16-observation half-life-ish.
    uint256 internal constant EMA_DEN = 16;

    /// @dev σ̂ is capped at 1000% annualised. Above that the premium formula is not meaningful
    ///      and the number only serves to overflow something downstream.
    uint256 internal constant MAX_VARIANCE_WAD = 100 * WAD; // sigma = 10.0

    /// @notice Minimum usable TWAP window. Below this the buffer is treated as stale and the
    ///         caller must degrade (decline at landing, revert at registration).
    uint32 internal constant MIN_WINDOW = 20;

    /// @notice The target window, PRD §13.9. Hard-coded, unified across both read points.
    uint32 internal constant TARGET_WINDOW = 60;

    error NoObservations();

    /// @notice Pay the zero-to-nonzero SSTORE cost for slots [from, to) up front.
    /// @dev The same trick as Uniswap v3's `increaseObservationCardinalityNext`. Without it the
    ///      first write into each of the 256 slots costs 22 100 gas instead of 5 000, so the
    ///      first 256 swaps in a pool each carry a 17 100 gas surcharge - and one of them is
    ///      whichever landing happens to be on screen during a demo. Priming at deploy makes the
    ///      per-swap oracle cost flat and predictable.
    ///
    ///      Safe by construction: `consult` only ever reads slots below `cardinality`, and
    ///      `cardinality` only advances through real writes. A primed slot is invisible until it
    ///      is genuinely written, at which point the whole slot is overwritten.
    function grow(State storage self, uint16 from, uint16 to) internal returns (uint16 primed) {
        if (to > CARDINALITY) to = CARDINALITY;
        for (uint16 i = from; i < to; ++i) {
            if (self.observations[i].blockTimestamp == 0 && !self.observations[i].initialized) {
                self.observations[i].blockTimestamp = 1;
                unchecked { ++primed; }
            }
        }
    }

    // ---------------------------------------------------------------------------------------
    // writes
    // ---------------------------------------------------------------------------------------

    /// @notice Seed the buffer. Called from `afterInitialize`.
    function initialize(State storage self, int24 tick, uint32 nowTs) internal {
        self.observations[0] =
            Observation({blockTimestamp: nowTs, tickCumulative: 0, tick: tick, initialized: true});
        self.index = 0;
        self.cardinality = 1;
        self.lastVolTs = nowTs;
        self.lastVolTick = tick;
        self.volInitialized = true;
        self.varianceEmaWad = 0;
    }

    /// @notice Record an observation at the current timestamp with the prevailing tick.
    /// @dev At most one observation per block; a repeat write in the same block is a no-op,
    ///      which also makes the buffer un-grindable within a single block.
    function write(State storage self, int24 tick, uint32 nowTs) internal {
        uint16 idx = self.index;
        Observation memory last = self.observations[idx];
        if (!last.initialized) {
            initialize(self, tick, nowTs);
            return;
        }
        if (last.blockTimestamp == nowTs) return;

        unchecked {
            uint32 delta = nowTs - last.blockTimestamp;
            uint16 next = (idx + 1) % CARDINALITY;
            self.observations[next] = Observation({
                blockTimestamp: nowTs,
                tickCumulative: last.tickCumulative + int56(tick) * int56(uint56(delta)),
                tick: tick,
                initialized: true
            });
            self.index = next;
            if (self.cardinality < CARDINALITY) self.cardinality = self.cardinality + 1;
        }

        _updateVariance(self, tick, nowTs);
    }

    function _updateVariance(State storage self, int24 tick, uint32 nowTs) private {
        if (!self.volInitialized) {
            self.volInitialized = true;
            self.lastVolTick = tick;
            self.lastVolTs = nowTs;
            return;
        }
        uint32 dt;
        unchecked {
            dt = nowTs - self.lastVolTs;
        }
        if (dt == 0) return;

        int256 tickDelta = int256(tick) - int256(self.lastVolTick);
        uint256 absTickDelta = uint256(tickDelta < 0 ? -tickDelta : tickDelta);

        // |r| in WAD. absTickDelta ≤ ~1.7e6 ⇒ rWad ≤ ~1.7e20, safe.
        uint256 rWad = absTickDelta * LN_1_0001_WAD;

        // annualised variance sample = r² / dt · secondsPerYear, WAD
        uint256 sample = (rWad * rWad) / WAD;
        sample = (sample * SECONDS_PER_YEAR) / dt;
        if (sample > MAX_VARIANCE_WAD) sample = MAX_VARIANCE_WAD;

        uint256 ema = (uint256(self.varianceEmaWad) * (EMA_DEN - 1) + sample) / EMA_DEN;
        if (ema > MAX_VARIANCE_WAD) ema = MAX_VARIANCE_WAD;

        self.varianceEmaWad = uint128(ema);
        self.lastVolTick = tick;
        self.lastVolTs = nowTs;
    }

    // ---------------------------------------------------------------------------------------
    // reads
    // ---------------------------------------------------------------------------------------

    /// @notice Annualised realised volatility, WAD.
    function sigmaWad(State storage self) internal view returns (uint256) {
        return PremiumMath.sigmaFromVariance(uint256(self.varianceEmaWad));
    }

    /// @notice Arithmetic-mean tick over the largest window ≤ `desiredWindow` the buffer covers.
    /// @dev Clamping rather than reverting is deliberate. A busy pool can fill all 256 slots
    ///      inside 60 s; reverting there would decline exactly the arrivals that matter most.
    ///      The caller checks `actualWindow >= MIN_WINDOW` and declines only when the buffer is
    ///      genuinely too thin to detect manipulation.
    /// @param currentTick The live tick, used to extrapolate from the newest observation to now.
    /// @return meanTick Arithmetic-mean tick over `actualWindow`.
    /// @return actualWindow Seconds actually covered. Zero when the buffer holds nothing usable.
    function consult(State storage self, int24 currentTick, uint32 nowTs, uint32 desiredWindow)
        internal
        view
        returns (int24 meanTick, uint32 actualWindow)
    {
        uint16 card = self.cardinality;
        if (card == 0) return (currentTick, 0);

        Observation memory newest = self.observations[self.index];
        if (!newest.initialized) return (currentTick, 0);

        // Cumulative as of now: extrapolate forward from the newest observation.
        int56 cumNow;
        unchecked {
            uint32 fwd = nowTs - newest.blockTimestamp;
            cumNow = newest.tickCumulative + int56(currentTick) * int56(uint56(fwd));
        }

        Observation memory oldest = _oldest(self, card);
        uint32 available;
        unchecked {
            available = nowTs - oldest.blockTimestamp;
        }
        if (available == 0) return (currentTick, 0);

        actualWindow = desiredWindow < available ? desiredWindow : available;

        uint32 target;
        unchecked {
            target = nowTs - actualWindow;
        }

        int56 cumThen = _cumulativeAt(self, card, target, currentTick, newest, oldest);

        int256 delta = int256(cumNow) - int256(cumThen);
        meanTick = int24(delta / int256(uint256(actualWindow)));
        // Round toward negative infinity, matching Uniswap v3's OracleLibrary convention.
        if (delta < 0 && (delta % int256(uint256(actualWindow)) != 0)) meanTick--;
    }

    /// @notice `consult` at the PRD's 60 s target, converted to a sqrt price.
    /// @return sqrtPriceX96 The TWAP as a sqrt price.
    /// @return actualWindow Seconds covered.
    /// @return fresh True when `actualWindow >= MIN_WINDOW`.
    function consultSqrtPrice(State storage self, int24 currentTick, uint32 nowTs)
        internal
        view
        returns (uint160 sqrtPriceX96, uint32 actualWindow, bool fresh)
    {
        int24 meanTick;
        (meanTick, actualWindow) = consult(self, currentTick, nowTs, TARGET_WINDOW);
        fresh = actualWindow >= MIN_WINDOW;
        sqrtPriceX96 = TickMath.getSqrtPriceAtTick(meanTick);
    }

    function _oldest(State storage self, uint16 card) private view returns (Observation memory o) {
        if (card < CARDINALITY) {
            o = self.observations[0];
        } else {
            unchecked {
                o = self.observations[(self.index + 1) % CARDINALITY];
            }
            if (!o.initialized) o = self.observations[0];
        }
    }

    function _cumulativeAt(
        State storage self,
        uint16 card,
        uint32 target,
        int24 currentTick,
        Observation memory newest,
        Observation memory oldest
    ) private view returns (int56) {
        if (target >= newest.blockTimestamp) {
            unchecked {
                uint32 fwd = target - newest.blockTimestamp;
                return newest.tickCumulative + int56(currentTick) * int56(uint56(fwd));
            }
        }
        if (target <= oldest.blockTimestamp) {
            return oldest.tickCumulative;
        }

        (Observation memory before_, Observation memory after_) = _binarySearch(self, card, target);
        if (after_.blockTimestamp == before_.blockTimestamp) return before_.tickCumulative;

        unchecked {
            uint32 span = after_.blockTimestamp - before_.blockTimestamp;
            uint32 elapsed = target - before_.blockTimestamp;
            int56 slope = (after_.tickCumulative - before_.tickCumulative) / int56(uint56(span));
            return before_.tickCumulative + slope * int56(uint56(elapsed));
        }
    }

    /// @dev Ordered binary search over the ring. Indices are taken modulo cardinality against
    ///      the logical ordering (oldest → newest), which is `index + 1` for a full buffer.
    function _binarySearch(State storage self, uint16 card, uint32 target)
        private
        view
        returns (Observation memory before_, Observation memory after_)
    {
        uint256 base = card < CARDINALITY ? 0 : uint256(self.index) + 1;
        uint256 lo = 0;
        uint256 hi = uint256(card) - 1;

        while (lo < hi) {
            uint256 mid = (lo + hi) / 2;
            Observation memory o = self.observations[(base + mid) % CARDINALITY];
            if (o.blockTimestamp <= target) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        // `lo` is the first observation strictly after `target`.
        uint256 afterIdx = lo == 0 ? 0 : lo;
        uint256 beforeIdx = lo == 0 ? 0 : lo - 1;
        before_ = self.observations[(base + beforeIdx) % CARDINALITY];
        after_ = self.observations[(base + afterIdx) % CARDINALITY];
    }
}
