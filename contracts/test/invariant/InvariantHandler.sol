// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {LandfallHook} from "../../src/LandfallHook.sol";
import {LandfallReserve} from "../../src/LandfallReserve.sol";
import {LandfallHandler} from "../../src/LandfallHandler.sol";
import {MockSpokePool} from "../utils/MockSpokePool.sol";
import {RegisterParams, Arrival, Status} from "../../src/interfaces/ILandfall.sol";

/// @notice PRD section 8.4 handler. Actions: register, land, expire, swap, sandwich, seedReserve,
///         withdrawReserve, plus a clock so arrivals can actually mature.
///
/// @dev Every action is wrapped so a legitimate revert (capacity exhausted, window in the past,
///      rate limited) simply ends that action rather than aborting the run. The invariants must
///      hold across the reachable state space, not only across the paths that happen to succeed.
contract InvariantHandler is CommonBase, StdCheats, StdUtils {
    LandfallHook public hook;
    LandfallReserve public reserve;
    LandfallHandler public handler;
    MockSpokePool public spoke;
    PoolSwapTest public swapRouter;
    PoolKey public key;
    PoolId public poolId;
    Currency public c0;
    Currency public c1;
    MockERC20 public t0;
    MockERC20 public t1;
    address public relayer;

    bytes32[] public relayHashes;
    mapping(bytes32 => bool) public known;

    /// @notice Highest status ever observed per arrival. Backs `invariant_noResurrection`.
    mapping(bytes32 => uint8) public highWaterStatus;

    uint256 public clock;
    uint256 public blockNo;
    uint256 public nonce;

    // counters, for the invariant run summary
    uint256 public registered;
    uint256 public landed;
    uint256 public expired;
    uint256 public swaps;
    uint256 public sandwiches;

    // monotonic capital tracking (PRD section 8.4 invariant_capitalMonotonic)
    uint256 public lastPremiumRetained0;
    uint256 public lastPremiumRetained1;
    uint256 public lastBondsForfeited;
    bool public capitalWentBackwards;

    constructor(
        LandfallHook _hook,
        LandfallReserve _reserve,
        LandfallHandler _handler,
        MockSpokePool _spoke,
        PoolSwapTest _swapRouter,
        PoolKey memory _key,
        address _relayer
    ) {
        hook = _hook;
        reserve = _reserve;
        handler = _handler;
        spoke = _spoke;
        swapRouter = _swapRouter;
        key = _key;
        poolId = _key.toId();
        c0 = _key.currency0;
        c1 = _key.currency1;
        t0 = MockERC20(Currency.unwrap(c0));
        t1 = MockERC20(Currency.unwrap(c1));
        relayer = _relayer;
        clock = block.timestamp;
        blockNo = block.number;
    }

    // ---------------------------------------------------------------------------------------

    function _tick(uint256 dt) internal {
        clock += dt;
        blockNo += (dt / 12) + 1;
        vm.warp(clock);
        vm.roll(blockNo);
    }

    function _snapshotCapital() internal {
        uint256 p0 = reserve.premiumRetained(c0);
        uint256 p1 = reserve.premiumRetained(c1);
        uint256 b = reserve.bondsForfeited();
        if (p0 < lastPremiumRetained0 || p1 < lastPremiumRetained1 || b < lastBondsForfeited) {
            capitalWentBackwards = true;
        }
        lastPremiumRetained0 = p0;
        lastPremiumRetained1 = p1;
        lastBondsForfeited = b;
    }

    // ---------------------------------------------------------------------------------------
    // actions
    // ---------------------------------------------------------------------------------------

    function warp(uint8 dt) external {
        _tick(uint256(bound(dt, 1, 200)));
        _snapshotCapital();
    }

    function register(uint128 notional, uint16 flight, bool zeroForOne) external {
        _tick(bound(uint256(flight) % 30, 1, 30));
        notional = uint128(bound(notional, 1e6, 200_000e6));
        if (!zeroForOne) notional = uint128(bound(notional, 1e15, 60e18));
        uint32 landBy = uint32(clock + bound(uint256(flight), 30, 500));

        bytes32 h = keccak256(abi.encode("inv", nonce++));
        RegisterParams memory p =
            RegisterParams({key: key, zeroForOne: zeroForOne, notional: notional, landBy: landBy});

        try hook.quoteRegistration(p) returns (LandfallHook.Quote memory q) {
            MockERC20 inTok = zeroForOne ? t0 : t1;
            deal(address(inTok), relayer, uint256(q.premium) + 1e18);
            vm.deal(relayer, uint256(q.bond) + 1 ether);
            vm.startPrank(relayer);
            inTok.approve(address(hook), type(uint256).max);
            try hook.register{value: q.bond}(h, p) {
                relayHashes.push(h);
                known[h] = true;
                highWaterStatus[h] = uint8(Status.Registered);
                registered++;
            } catch {}
            vm.stopPrank();
        } catch {}
        _snapshotCapital();
    }

    function land(uint256 idx, uint16 dt) external {
        if (relayHashes.length == 0) return;
        _tick(bound(uint256(dt), 1, 120));
        bytes32 h = relayHashes[idx % relayHashes.length];
        Arrival memory a = hook.getArrival(h);
        if (a.status != Status.Registered) return;

        MockERC20 inTok = a.zeroForOne ? t0 : t1;
        deal(address(inTok), relayer, uint256(a.notional) + 1e18);

        LandfallHandler.Instruction memory ix = LandfallHandler.Instruction({
            relayHash: h,
            key: key,
            zeroForOne: a.zeroForOne,
            recipient: address(0xFEE1),
            minAmountOut: 0,
            fallbackRecipient: address(0xFEE1)
        });
        vm.startPrank(relayer);
        inTok.approve(address(spoke), type(uint256).max);
        try spoke.fillRelay(h, address(handler), address(inTok), a.notional, abi.encode(ix)) {
            landed++;
        } catch {}
        vm.stopPrank();

        _recordStatus(h);
        _snapshotCapital();
    }

    function expire(uint256 idx) external {
        if (relayHashes.length == 0) return;
        bytes32 h = relayHashes[idx % relayHashes.length];
        Arrival memory a = hook.getArrival(h);
        if (a.status != Status.Registered) return;
        if (clock <= a.landBy) _tick(uint256(a.landBy) - clock + 1);
        try hook.expire(h) {
            expired++;
        } catch {}
        _recordStatus(h);
        _snapshotCapital();
    }

    function swap(uint128 amount, bool zeroForOne) external {
        _tick(bound(uint256(amount) % 60, 1, 60));
        uint256 amt = zeroForOne ? bound(uint256(amount), 1e6, 300_000e6) : bound(uint256(amount), 1e15, 90e18);
        MockERC20 inTok = zeroForOne ? t0 : t1;
        deal(address(inTok), address(this), amt);
        inTok.approve(address(swapRouter), type(uint256).max);
        try swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amt),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        ) {
            swaps++;
        } catch {}
        _snapshotCapital();
    }

    /// @notice Frontrun-then-backrun in the same instant, the way a searcher would.
    function sandwich(uint128 amount, bool zeroForOne) external {
        uint256 amt = zeroForOne ? bound(uint256(amount), 1e6, 400_000e6) : bound(uint256(amount), 1e15, 120e18);
        MockERC20 inTok = zeroForOne ? t0 : t1;
        MockERC20 outTok = zeroForOne ? t1 : t0;
        deal(address(inTok), address(this), amt);
        inTok.approve(address(swapRouter), type(uint256).max);
        outTok.approve(address(swapRouter), type(uint256).max);
        uint256 before = outTok.balanceOf(address(this));
        try swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amt),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        ) {
            sandwiches++;
            uint256 got = outTok.balanceOf(address(this)) - before;
            if (got > 0) {
                try swapRouter.swap(
                    key,
                    SwapParams({
                        zeroForOne: !zeroForOne,
                        amountSpecified: -int256(got),
                        sqrtPriceLimitX96: !zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
                    }),
                    PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
                    ""
                ) {} catch {}
            }
        } catch {}
        _snapshotCapital();
    }

    function seedReserve(uint128 amount, bool token0) external {
        uint256 amt = token0 ? bound(uint256(amount), 1e6, 1_000_000e6) : bound(uint256(amount), 1e15, 300e18);
        MockERC20 tok = token0 ? t0 : t1;
        address o = reserve.owner();
        deal(address(tok), o, amt);
        vm.startPrank(o);
        tok.approve(address(reserve), type(uint256).max);
        try reserve.seed(token0 ? c0 : c1, amt) {} catch {}
        vm.stopPrank();
        _snapshotCapital();
    }

    /// @dev The action PRD section 8.4 explicitly lists, and the one most likely to break
    ///      solvency if the reserve did not refuse promised capital.
    function withdrawReserve(uint128 amount, bool token0) external {
        Currency c = token0 ? c0 : c1;
        uint256 held = reserve.inventory(c);
        if (held == 0) return;
        uint256 amt = bound(uint256(amount), 1, held);
        address o = reserve.owner();
        vm.prank(o);
        try reserve.withdraw(c, o, amt) {} catch {}
        _snapshotCapital();
    }

    function _recordStatus(bytes32 h) internal {
        uint8 s = uint8(hook.getArrival(h).status);
        if (s > highWaterStatus[h]) highWaterStatus[h] = s;
    }

    // ---------------------------------------------------------------------------------------

    function relayHashCount() external view returns (uint256) {
        return relayHashes.length;
    }

    function relayHashAt(uint256 i) external view returns (bytes32) {
        return relayHashes[i];
    }
}
