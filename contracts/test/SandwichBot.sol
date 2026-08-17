// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IERC20Minimal} from "v4-core/src/interfaces/external/IERC20Minimal.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";

/// @title SandwichBot
/// @notice TEST-ONLY adversary. Reads the announced arrival and executes the classic
///         frontrun/backrun pair against a v4 pool.
///
/// @dev PRD §6.1 lists this as test-only and it is excluded from the coverage target (§8.7).
///      It is deliberately naive — a real searcher would size the frontrun optimally — because
///      the comparative claim (§8.3) must hold for the STRATEGY, not for a particular tuning.
///      P&L is measured the only unambiguous way: the bot starts holding the input token and
///      nothing else, ends by selling everything it bought back into the same pool, and P&L is
///      the change in its input-token balance. No mark-to-market, no oracle, nothing to argue with.
contract SandwichBot {
    PoolSwapTest public immutable router;

    /// @notice Numeraire the bot measures itself in — always the arrival's input token.
    Currency public numeraire;
    uint256 public openingBalance;
    uint256 public boughtAmount;

    event Frontrun(uint256 amountIn, uint256 amountOut);
    event Backrun(uint256 amountIn, uint256 amountOut);

    constructor(PoolSwapTest _router) {
        router = _router;
    }

    /// @notice Record the opening position. Call immediately before the attack.
    function arm(Currency _numeraire) external {
        numeraire = _numeraire;
        openingBalance = _numeraire.balanceOf(address(this));
        boughtAmount = 0;
    }

    /// @notice Buy ahead of the victim, in the victim's direction, pushing price against them.
    function frontrun(PoolKey calldata key, bool zeroForOne, uint256 amountIn) external returns (uint256 amountOut) {
        amountOut = _swap(key, zeroForOne, amountIn);
        boughtAmount += amountOut;
        emit Frontrun(amountIn, amountOut);
    }

    /// @notice Unwind the whole position back into the pool.
    function backrun(PoolKey calldata key, bool zeroForOne) external returns (uint256 amountOut) {
        uint256 amountIn = boughtAmount;
        if (amountIn == 0) return 0;
        boughtAmount = 0;
        amountOut = _swap(key, zeroForOne, amountIn);
        emit Backrun(amountIn, amountOut);
    }

    /// @notice Realised P&L in numeraire units. MUST be signed — the whole point of the
    ///         comparative test is that this goes negative on the protected pool (PRD §8.3).
    function pnl() external view returns (int256) {
        return int256(numeraire.balanceOf(address(this))) - int256(openingBalance);
    }

    function approveAll(Currency c0, Currency c1) external {
        IERC20Minimal(Currency.unwrap(c0)).approve(address(router), type(uint256).max);
        IERC20Minimal(Currency.unwrap(c1)).approve(address(router), type(uint256).max);
    }

    function _swap(PoolKey calldata key, bool zeroForOne, uint256 amountIn) internal returns (uint256) {
        BalanceDelta delta = router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        int128 out = zeroForOne ? delta.amount1() : delta.amount0();
        return out > 0 ? uint256(uint128(out)) : 0;
    }
}
