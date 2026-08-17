// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {PoolManager} from "v4-core/src/PoolManager.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {LandfallHook} from "../../src/LandfallHook.sol";
import {LandfallReserve} from "../../src/LandfallReserve.sol";
import {LandfallHandler} from "../../src/LandfallHandler.sol";
import {HookMiner} from "../../src/libraries/HookMiner.sol";
import {PremiumMath} from "../../src/PremiumMath.sol";
import {RegisterParams, Arrival, Path, DeclineReason, Status} from "../../src/interfaces/ILandfall.sol";
import {MockSpokePool} from "./MockSpokePool.sol";
import {SandwichBot} from "../SandwichBot.sol";

/// @notice Shared harness.
///
/// @dev PRD §6.6 and §8.2 forbid mock pool managers: "a mock that no-ops `take()` and ignores
///      hook-side deltas will pass while real v4 reverts with `CurrencyNotSettled`." This harness
///      deploys Uniswap's REAL `PoolManager` — the same source that is deployed on Sepolia — into
///      the test EVM. Hook-side delta accounting, the unlock cycle, `BeforeSwapDelta` arithmetic
///      and `CurrencyNotSettled` all behave exactly as they do on chain. There is no mock manager
///      anywhere in this repository. See DECISIONS.md D-002 for why the live-fork variant of the
///      same suite lives in `test/fork` behind an RPC guard.
abstract contract LandfallTestBase is Test {
    using StateLibrary for IPoolManager;

    // ---- protocol ------------------------------------------------------------------------
    PoolManager internal manager;
    PoolSwapTest internal swapRouter;
    PoolModifyLiquidityTest internal lpRouter;

    LandfallHook internal hook;
    LandfallReserve internal reserve;
    LandfallHandler internal handler;
    MockSpokePool internal spoke;
    SandwichBot internal bot;

    // ---- tokens --------------------------------------------------------------------------
    MockERC20 internal usdc; // 6 decimals, always currency0
    MockERC20 internal weth; // 18 decimals, always currency1
    Currency internal c0;
    Currency internal c1;

    // ---- pools ---------------------------------------------------------------------------
    PoolKey internal protectedKey; // Landfall hook installed
    PoolKey internal plainKey; // identical pool, no hook - the control
    PoolId internal protectedId;
    PoolId internal plainId;

    // ---- constants -----------------------------------------------------------------------
    uint24 internal constant FEE = 500;
    int24 internal constant TICK_SPACING = 10;
    int24 internal constant MIN_TICK = -887270;
    int24 internal constant MAX_TICK = 887270;

    /// @dev ~3 000 000 USDC / ~900 WETH of full-range depth at 3 333 USDC/ETH. Sized so a
    ///      10 000 USDC arrival moves the pool ~65 bps — enough that an unprotected sandwich is
    ///      genuinely profitable, which the comparative test asserts as a control (PRD §8.3).
    uint128 internal constant LIQUIDITY = 51_960_000_000_000_000;

    uint256 internal constant USDC_PER_ETH = 3333;

    /// @dev 0x10CC — afterInitialize | beforeSwap | afterSwap | beforeSwapReturnDelta |
    ///      afterSwapReturnDelta. PRD §6.2.
    uint160 internal constant EXPECTED_HOOK_FLAGS = 0x10CC;

    address internal constant ALICE = address(0xA11CE); // the bridging user
    address internal constant RELAYER = address(0xBEEF1);
    address internal owner = address(this);

    /// @dev Time and block height are tracked explicitly rather than read back from
    ///      `block.timestamp`. Under `via_ir` the Yul optimizer treats `TIMESTAMP` as invariant
    ///      within a transaction — sound on a real chain, false under `vm.warp` — so
    ///      `vm.warp(block.timestamp + n)` in a loop silently warps to the same instant every
    ///      iteration. This bit us once; the clock exists so it cannot bite again.
    uint256 internal clock;
    uint256 internal blockNo;

    /// @notice Advance the chain by `dt` seconds and a plausible number of blocks.
    function _warp(uint256 dt) internal {
        clock += dt;
        blockNo += (dt / 12) + 1;
        vm.warp(clock);
        vm.roll(blockNo);
    }

    // =======================================================================================

    function _deployProtocol() internal {
        clock = block.timestamp;
        blockNo = block.number;
        manager = new PoolManager(owner);
        swapRouter = new PoolSwapTest(manager);
        lpRouter = new PoolModifyLiquidityTest(manager);

        _deployOrderedTokens();

        reserve = new LandfallReserve(manager, owner);

        // --- CREATE2 mining, PRD §6.2 ---
        (address hookAddr, bytes32 salt) = HookMiner.find(
            address(this), EXPECTED_HOOK_FLAGS, type(LandfallHook).creationCode, abi.encode(manager, owner)
        );
        hook = new LandfallHook{salt: salt}(manager, owner);
        require(address(hook) == hookAddr, "hook address mismatch");

        handler = new LandfallHandler(manager, owner);
        spoke = new MockSpokePool();
        handler.setSpokePool(address(spoke));

        reserve.setHook(address(hook));
        hook.setReserve(reserve);
        hook.setTrustedHandler(address(handler), true);

        bot = new SandwichBot(swapRouter);
        bot.approveAll(c0, c1);

        _createPools();
        _primeOracleBuffers();
        _fundEveryone();
        _addLiquidity();
        _seedReserve();
    }

    function _deployOrderedTokens() private {
        // Deterministically arrange USDC as currency0 so every test can read `zeroForOne = true`
        // as "USDC → WETH" without a decoder ring.
        uint256 salt;
        while (true) {
            address a = address(new MockERC20{salt: bytes32(salt)}("USD Coin", "USDC", 6));
            address b = address(new MockERC20{salt: bytes32(salt + 1)}("Wrapped Ether", "WETH", 18));
            if (a < b) {
                usdc = MockERC20(a);
                weth = MockERC20(b);
                break;
            }
            salt += 2;
        }
        c0 = Currency.wrap(address(usdc));
        c1 = Currency.wrap(address(weth));
        vm.label(address(usdc), "USDC");
        vm.label(address(weth), "WETH");
    }

    function _createPools() private {
        uint160 sqrtP = startingSqrtPriceX96();

        protectedKey = PoolKey(c0, c1, FEE, TICK_SPACING, IHooks(address(hook)));
        plainKey = PoolKey(c0, c1, FEE, TICK_SPACING, IHooks(address(0)));
        protectedId = protectedKey.toId();
        plainId = plainKey.toId();

        manager.initialize(protectedKey, sqrtP);
        manager.initialize(plainKey, sqrtP);
    }

    /// @dev Mirrors `script/Deploy.s.sol`: the ring buffer is primed at deploy so the oracle's
    ///      per-swap cost is flat rather than carrying a 17k surcharge for the first 256 swaps.
    function _primeOracleBuffers() private {
        for (uint16 i; i < 256; i += 64) {
            hook.growBuffer(protectedId, i, i + 64);
        }
    }

    function _fundEveryone() private {
        usdc.mint(address(this), 500_000_000e6);
        weth.mint(address(this), 150_000e18);
        usdc.mint(address(bot), 5_000_000e6);
        usdc.mint(RELAYER, 50_000_000e6);
        weth.mint(RELAYER, 20_000e18);
        usdc.mint(ALICE, 1_000_000e6);

        usdc.approve(address(lpRouter), type(uint256).max);
        weth.approve(address(lpRouter), type(uint256).max);
        usdc.approve(address(swapRouter), type(uint256).max);
        weth.approve(address(swapRouter), type(uint256).max);
        usdc.approve(address(reserve), type(uint256).max);
        weth.approve(address(reserve), type(uint256).max);
        usdc.approve(address(hook), type(uint256).max);
        weth.approve(address(hook), type(uint256).max);

        vm.startPrank(RELAYER);
        usdc.approve(address(spoke), type(uint256).max);
        weth.approve(address(spoke), type(uint256).max);
        usdc.approve(address(hook), type(uint256).max);
        weth.approve(address(hook), type(uint256).max);
        vm.stopPrank();

        vm.deal(address(this), 1_000 ether);
        vm.deal(RELAYER, 1_000 ether);
        vm.deal(ALICE, 1_000 ether);
    }

    function _addLiquidity() private {
        ModifyLiquidityParams memory p =
            ModifyLiquidityParams({tickLower: MIN_TICK, tickUpper: MAX_TICK, liquidityDelta: int256(uint256(LIQUIDITY)), salt: 0});
        lpRouter.modifyLiquidity(protectedKey, p, "");
        lpRouter.modifyLiquidity(plainKey, p, "");
    }

    function _seedReserve() private {
        // PRD §10 item 2 — seeded at deploy, no vault.
        reserve.seed(c0, 2_000_000e6);
        reserve.seed(c1, 600e18);
    }

    // =======================================================================================
    // helpers
    // =======================================================================================

    function startingSqrtPriceX96() internal pure returns (uint160) {
        // price = amount1 / amount0 in RAW units: 1e18 wei WETH per (USDC_PER_ETH · 1e6) USDC
        return sqrtPriceX96For(1e18, USDC_PER_ETH * 1e6);
    }

    function sqrtPriceX96For(uint256 amount1, uint256 amount0) internal pure returns (uint160) {
        uint256 ratio = FullMath.mulDiv(amount1, 1 << 192, amount0);
        return uint160(PremiumMath.sqrt(ratio));
    }

    /// @notice Build ≥ 60 s of oracle history on the protected pool.
    /// @dev The §6.2 bitmap gives the hook no liquidity or donate callbacks, so swaps are the
    ///      only write point. Heartbeat swaps are how a real pool's buffer fills; doing it
    ///      explicitly here keeps every test honest about that dependency.
    function warmOracle() internal {
        for (uint256 i; i < 8; ++i) {
            _warp(15);
            _plainSwap(protectedKey, i % 2 == 0, 1_000e6, 1e17);
        }
        _warp(15);
    }

    function _plainSwap(PoolKey memory key, bool zeroForOne, uint256 amount0In, uint256 amount1In)
        internal
        returns (BalanceDelta)
    {
        uint256 amountIn = zeroForOne ? amount0In : amount1In;
        return swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    /// @notice Swap through the ordinary test router while carrying hookData.
    /// @dev Used to prove an untrusted caller cannot claim someone else's arrival.
    function swapRouterWithHookData(PoolKey memory key, uint256 usdcIn, bytes memory hookData)
        internal
        returns (BalanceDelta)
    {
        return swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: true,
                amountSpecified: -int256(usdcIn),
                sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            hookData
        );
    }

    function _settings() internal pure returns (PoolSwapTest.TestSettings memory) {
        return PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
    }

    function swapUsdcForWeth(PoolKey memory key, uint256 usdcIn) internal returns (BalanceDelta) {
        return _plainSwap(key, true, usdcIn, 0);
    }

    function swapWethForUsdc(PoolKey memory key, uint256 wethIn) internal returns (BalanceDelta) {
        return _plainSwap(key, false, 0, wethIn);
    }

    function spotSqrtPrice(PoolId id) internal view returns (uint160 sqrtP) {
        (sqrtP,,,) = IPoolManager(address(manager)).getSlot0(id);
    }

    function spotTick(PoolId id) internal view returns (int24 tick) {
        (, tick,,) = IPoolManager(address(manager)).getSlot0(id);
    }

    // ---- registration ----------------------------------------------------------------------

    /// @dev Derived from `clock`, never from `block.timestamp`. Under via_ir the Yul optimizer
    ///      treats TIMESTAMP as loop-invariant, so an inlined `block.timestamp + n` inside a
    ///      `for` loop silently reuses the first iteration's value and every later arrival is
    ///      registered with a `landBy` already in the past.
    function defaultParams(uint128 notional, uint32 flightSeconds) internal view returns (RegisterParams memory) {
        return RegisterParams({
            key: protectedKey,
            zeroForOne: true,
            notional: notional,
            landBy: uint32(clock + flightSeconds)
        });
    }

    /// @notice Fund and approve `who` for a registration without performing it.
    /// @dev Split out from `registerAs` because `vm.expectRevert` binds to the very next call:
    ///      a helper that quotes first would arm the expectation against `quoteRegistration`.
    function prepareRegistration(address who, RegisterParams memory p)
        internal
        returns (LandfallHook.Quote memory q)
    {
        q = hook.quoteRegistration(p);
        Currency inC = p.zeroForOne ? p.key.currency0 : p.key.currency1;
        deal(Currency.unwrap(inC), who, q.premium + 1e12);
        vm.prank(who);
        MockERC20(Currency.unwrap(inC)).approve(address(hook), type(uint256).max);
        vm.deal(who, who.balance + q.bond + 1 ether);
    }

    /// @notice Register as `who`, approving and paying the premium out of their balance.
    function registerAs(address who, bytes32 relayHash, RegisterParams memory p)
        internal
        returns (uint128 premium, uint96 bond)
    {
        LandfallHook.Quote memory q = prepareRegistration(who, p);
        vm.prank(who);
        (premium, bond) = hook.register{value: q.bond}(relayHash, p);
    }

    // ---- landing ---------------------------------------------------------------------------

    function buildInstruction(bytes32 relayHash, uint256 amountIn, address recipient)
        internal
        view
        returns (LandfallHandler.Instruction memory)
    {
        amountIn; // amount is carried by the fill, not the instruction
        return LandfallHandler.Instruction({
            relayHash: relayHash,
            key: protectedKey,
            zeroForOne: true,
            recipient: recipient,
            minAmountOut: 0,
            fallbackRecipient: recipient
        });
    }

    /// @notice Full destination leg: relayer fills, SpokePool invokes the handler, handler swaps.
    function landViaAcross(bytes32 relayHash, uint256 amountIn, address recipient) internal {
        landViaAcrossOnPool(protectedKey, relayHash, amountIn, recipient);
    }

    /// @notice Same destination leg against an arbitrary pool.
    /// @dev Pointing this at `plainKey` gives an apples-to-apples control for the gas budget:
    ///      identical handler, identical router path, identical swap - only the hook differs.
    function landViaAcrossOnPool(PoolKey memory key, bytes32 relayHash, uint256 amountIn, address recipient)
        internal
        returns (uint256 gasUsed)
    {
        LandfallHandler.Instruction memory ix = LandfallHandler.Instruction({
            relayHash: relayHash,
            key: key,
            zeroForOne: true,
            recipient: recipient,
            minAmountOut: 0,
            fallbackRecipient: recipient
        });
        bytes memory message = abi.encode(ix);
        vm.prank(RELAYER);
        uint256 g0 = gasleft();
        spoke.fillRelay(relayHash, address(handler), address(usdc), amountIn, message);
        gasUsed = g0 - gasleft();
    }

    // ---- log decoding -----------------------------------------------------------------------

    bytes32 internal constant PATH_SELECTED_TOPIC =
        keccak256("PathSelected(bytes32,uint8,uint8,uint160,uint160,uint160,int256)");
    bytes32 internal constant SWAP_TOPIC =
        keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");

    struct Decision {
        bool found;
        bytes32 relayHash;
        Path path;
        DeclineReason reason;
        uint160 locked;
        uint160 fair;
        uint160 spot;
        int256 deviationBps;
    }

    /// @notice Decode the `PathSelected` emitted by the landing that just happened.
    /// @dev The frontend reads exactly this one log for the whole Mechanism Inspector
    ///      (frontend PRD section 6), so the tests read it the same way rather than reaching
    ///      into storage. If the event is wrong, these tests fail.
    function decodeDecision(Vm.Log[] memory logs) internal pure returns (Decision memory d) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics.length > 0 && logs[i].topics[0] == PATH_SELECTED_TOPIC) {
                d.found = true;
                d.relayHash = logs[i].topics[1];
                (uint8 p, uint8 r, uint160 l, uint160 f, uint160 sp, int256 dev) =
                    abi.decode(logs[i].data, (uint8, uint8, uint160, uint160, uint160, int256));
                d.path = Path(p);
                d.reason = DeclineReason(r);
                d.locked = l;
                d.fair = f;
                d.spot = sp;
                d.deviationBps = dev;
            }
        }
    }

    /// @notice Sum of |amount0| + |amount1| across every `Swap` event for `id`.
    /// @dev PRD section 8.2 item 2 asks for "no `Swap` event". Real v4 always emits one, with
    ///      zero amounts when `amountToSwap` is zero - so the substantive assertion is that the
    ///      pool moved nothing. See DECISIONS.md D-010.
    function swapEventMagnitude(Vm.Log[] memory logs, PoolId id) internal pure returns (uint256 total, uint256 count) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics.length > 1 && logs[i].topics[0] == SWAP_TOPIC && logs[i].topics[1] == PoolId.unwrap(id)) {
                (int128 a0, int128 a1,,,,) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
                total += uint256(int256(a0 < 0 ? -a0 : a0)) + uint256(int256(a1 < 0 ? -a1 : a1));
                count++;
            }
        }
    }

    /// @notice Origin leg, so the flight tracker and the attacker have a real message to read.
    function depositOnOrigin(bytes32 /*unused*/, uint256 amountIn, address recipient)
        internal
        returns (bytes32 relayHash, bytes memory message)
    {
        // Build the instruction against a provisional hash, then bind the real one.
        vm.prank(ALICE);
        relayHash = spoke.depositV3(
            ALICE,
            recipient,
            address(usdc),
            address(usdc),
            amountIn,
            amountIn,
            block.chainid,
            address(0),
            uint32(block.timestamp),
            uint32(block.timestamp + 600),
            uint32(block.timestamp + 30),
            ""
        );
        message = abi.encode(buildInstruction(relayHash, amountIn, recipient));
    }

    // ---- assertions -------------------------------------------------------------------------

    function assertSolvent() internal view {
        (uint256 committed0, uint256 held0) = hook.solvency(c0);
        (uint256 committed1, uint256 held1) = hook.solvency(c1);
        require(committed0 <= held0, "solvency violated on currency0");
        require(committed1 <= held1, "solvency violated on currency1");
    }
}
