// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {VolEMA} from "../../src/VolEMA.sol";

/// @notice Storage host so the ring buffer can be exercised without a pool.
contract VolEMAHarness {
    using VolEMA for VolEMA.State;

    VolEMA.State internal s;

    function initialize(int24 tick, uint32 ts) external {
        s.initialize(tick, ts);
    }

    function write(int24 tick, uint32 ts) external {
        s.write(tick, ts);
    }

    function consult(int24 currentTick, uint32 nowTs, uint32 window) external view returns (int24, uint32) {
        return s.consult(currentTick, nowTs, window);
    }

    function consultSqrtPrice(int24 currentTick, uint32 nowTs) external view returns (uint160, uint32, bool) {
        return s.consultSqrtPrice(currentTick, nowTs);
    }

    function sigmaWad() external view returns (uint256) {
        return s.sigmaWad();
    }

    function varianceEmaWad() external view returns (uint128) {
        return s.varianceEmaWad;
    }

    function index() external view returns (uint16) {
        return s.index;
    }

    function cardinality() external view returns (uint16) {
        return s.cardinality;
    }

    function observationAt(uint16 i) external view returns (uint32 ts, int56 cum, int24 tick, bool init) {
        VolEMA.Observation memory o = s.observations[i];
        return (o.blockTimestamp, o.tickCumulative, o.tick, o.initialized);
    }
}
