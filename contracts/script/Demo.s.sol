// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {PoolManager} from "v4-core/src/PoolManager.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {LandfallHook} from "../src/LandfallHook.sol";
import {LandfallReserve} from "../src/LandfallReserve.sol";
import {LandfallHandler} from "../src/LandfallHandler.sol";
import {HookMiner} from "../src/libraries/HookMiner.sol";
import {PremiumMath} from "../src/PremiumMath.sol";
import {RegisterParams} from "../src/interfaces/ILandfall.sol";
import {MockSpokePool} from "../test/utils/MockSpokePool.sol";
import {SandwichBot} from "../test/SandwichBot.sol";

/// @title Demo
/// @notice Drives the Demo Day scenario against a REAL chain, one broadcast transaction per step,
///         so the frontend has a genuine transaction hash for every row it renders.
///
/// @dev Split into `--sig`-addressable entry points rather than one script, because the steps
///      must land in different blocks with real time between them: the 60-second TWAP is the
///      whole mechanism, and a scenario executed inside a single simulated transaction would
///      prove nothing about it. `scripts/demo.mjs` advances the chain clock between calls.
///
///      Addresses are handed between steps through `demo-state.json`, written by `deployAll`.
contract Demo is Script {
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    uint160 internal constant FLAGS = 0x10CC;

    uint24 internal constant FEE = 500;
    int24 internal constant TICK_SPACING = 10;
    int24 internal constant MIN_TICK = -887270;
    int24 internal constant MAX_TICK = 887270;
    uint128 internal constant LIQUIDITY = 51_960_000_000_000_000;
    uint256 internal constant USDC_PER_ETH = 3333;

    uint128 internal constant NOTIONAL = 10_000e6;
    uint256 internal constant FRONTRUN_SIZE = 60_000e6;

    string internal constant STATE = "demo-state.json";

    /// @dev Deployment results are parked in storage rather than threaded through a
    ///      twelve-argument helper: `via_ir` runs out of stack slots long before the JSON is
    ///      assembled, and a script is exactly the place where storage is free.
    address internal _hook;
    address internal _reserve;
    address internal _handler;
    address internal _manager;
    address internal _spoke;
    address internal _token0;
    address internal _token1;
    address internal _swapRouter;
    address internal _botControl;
    address internal _botProtected;
    bytes32 internal _poolId;
    bytes32 internal _plainPoolId;

    struct Ctx {
        PoolManager manager;
        PoolSwapTest swapRouter;
        PoolModifyLiquidityTest lpRouter;
        MockERC20 usdc;
        MockERC20 weth;
        LandfallHook hook;
        LandfallReserve reserve;
        LandfallHandler handler;
        MockSpokePool spoke;
        SandwichBot botControl;
        SandwichBot botProtected;
        PoolKey protectedKey;
        PoolKey plainKey;
    }

    // =======================================================================================

    function deployAll() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address me = vm.addr(pk);
        vm.startBroadcast(pk);

        PoolManager manager = new PoolManager(me);
        PoolSwapTest swapRouter = new PoolSwapTest(manager);
        PoolModifyLiquidityTest lpRouter = new PoolModifyLiquidityTest(manager);

        (MockERC20 usdc, MockERC20 weth) = _orderedTokens();

        LandfallReserve reserve = new LandfallReserve(manager, me);
        (address hookAddr, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(LandfallHook).creationCode, abi.encode(manager, me));
        (bool ok,) = CREATE2_DEPLOYER.call(
            abi.encodePacked(salt, abi.encodePacked(type(LandfallHook).creationCode, abi.encode(manager, me)))
        );
        require(ok && hookAddr.code.length > 0, "hook CREATE2 failed");
        LandfallHook hook = LandfallHook(payable(hookAddr));
        require(uint160(hookAddr) & 0x3FFF == FLAGS, "bitmap mismatch");

        LandfallHandler handler = new LandfallHandler(manager, me);
        MockSpokePool spoke = new MockSpokePool();
        handler.setSpokePool(address(spoke));
        reserve.setHook(address(hook));
        hook.setReserve(reserve);
        hook.setTrustedHandler(address(handler), true);

        SandwichBot botControl = new SandwichBot(swapRouter);
        SandwichBot botProtected = new SandwichBot(swapRouter);
        botControl.approveAll(Currency.wrap(address(usdc)), Currency.wrap(address(weth)));
        botProtected.approveAll(Currency.wrap(address(usdc)), Currency.wrap(address(weth)));

        Currency c0 = Currency.wrap(address(usdc));
        Currency c1 = Currency.wrap(address(weth));
        PoolKey memory protectedKey = PoolKey(c0, c1, FEE, TICK_SPACING, IHooks(hookAddr));
        PoolKey memory plainKey = PoolKey(c0, c1, FEE, TICK_SPACING, IHooks(address(0)));

        uint160 sqrtP = _startingSqrtPrice();
        manager.initialize(protectedKey, sqrtP);
        manager.initialize(plainKey, sqrtP);

        for (uint16 i; i < 256; i += 64) {
            hook.growBuffer(protectedKey.toId(), i, i + 64);
        }

        usdc.mint(me, 500_000_000e6);
        weth.mint(me, 200_000e18);
        usdc.mint(address(botControl), 5_000_000e6);
        usdc.mint(address(botProtected), 5_000_000e6);
        usdc.approve(address(lpRouter), type(uint256).max);
        weth.approve(address(lpRouter), type(uint256).max);
        usdc.approve(address(swapRouter), type(uint256).max);
        weth.approve(address(swapRouter), type(uint256).max);
        usdc.approve(address(reserve), type(uint256).max);
        weth.approve(address(reserve), type(uint256).max);
        usdc.approve(address(hook), type(uint256).max);
        usdc.approve(address(spoke), type(uint256).max);

        ModifyLiquidityParams memory lp = ModifyLiquidityParams({
            tickLower: MIN_TICK,
            tickUpper: MAX_TICK,
            liquidityDelta: int256(uint256(LIQUIDITY)),
            salt: 0
        });
        lpRouter.modifyLiquidity(protectedKey, lp, "");
        lpRouter.modifyLiquidity(plainKey, lp, "");

        reserve.seed(c0, 2_000_000e6);
        reserve.seed(c1, 600e18);

        vm.stopBroadcast();

        _hook = hookAddr;
        _reserve = address(reserve);
        _handler = address(handler);
        _manager = address(manager);
        _spoke = address(spoke);
        _token0 = address(usdc);
        _token1 = address(weth);
        _swapRouter = address(swapRouter);
        _botControl = address(botControl);
        _botProtected = address(botProtected);
        _poolId = PoolId.unwrap(protectedKey.toId());
        _plainPoolId = PoolId.unwrap(plainKey.toId());
        _persist();

        console2.log("hook   ", hookAddr);
        console2.log("manager", address(manager));
    }

    /// @notice One heartbeat swap. Called repeatedly with real time in between so the ring
    ///         buffer accumulates a genuine 60-second window.
    function warm(uint256 i) external {
        Ctx memory c = _ctx();
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        _swap(c, c.protectedKey, i % 2 == 0, i % 2 == 0 ? 1_000e6 : 1e17);
        _swap(c, c.plainKey, i % 2 == 0, i % 2 == 0 ? 1_000e6 : 1e17);
        vm.stopBroadcast();
    }

    /// @notice Origin leg: publishes the message the attacker reads (PRD section 2.1).
    function deposit() external {
        Ctx memory c = _ctx();
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        c.spoke.depositV3(
            vm.addr(vm.envUint("PRIVATE_KEY")),
            vm.envAddress("RECIPIENT"),
            address(c.usdc),
            address(c.usdc),
            NOTIONAL,
            NOTIONAL,
            block.chainid,
            address(0),
            uint32(block.timestamp),
            uint32(block.timestamp + 600),
            uint32(block.timestamp + 30),
            ""
        );
        vm.stopBroadcast();
    }

    /// @notice Registers the arrival and locks its price.
    ///
    /// @dev `LAND_BY_SECONDS` is the flight window. On a local chain the clock is advanced
    ///      instantly and 300 s is ample; on a public testnet every step costs real wall-clock
    ///      time, and an arrival that misses `landBy` is treated as an ordinary late fill
    ///      (LandfallHook.sol:287) — the landing would silently route pass-through instead of
    ///      INTERCEPT. `scripts/demo.mjs` raises this for real networks. The hook's own ceiling
    ///      is `maxWindowSeconds` (600), so anything above that reverts `WindowTooLong`.
    function register() external {
        Ctx memory c = _ctx();
        bytes32 relayHash = _relayHash();
        uint256 window = vm.envOr("LAND_BY_SECONDS", uint256(300));
        RegisterParams memory p = RegisterParams({
            key: c.protectedKey,
            zeroForOne: true,
            notional: NOTIONAL,
            landBy: uint32(block.timestamp + window)
        });
        LandfallHook.Quote memory q = c.hook.quoteRegistration(p);
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        c.hook.register{value: q.bond}(relayHash, p);
        vm.stopBroadcast();
        console2.log("premium", q.premium);
    }

    function frontrunControl() external {
        Ctx memory c = _ctx();
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        c.botControl.arm(Currency.wrap(address(c.usdc)));
        c.botControl.frontrun(c.plainKey, true, FRONTRUN_SIZE);
        vm.stopBroadcast();
    }

    function frontrunProtected() external {
        Ctx memory c = _ctx();
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        c.botProtected.arm(Currency.wrap(address(c.usdc)));
        c.botProtected.frontrun(c.protectedKey, true, FRONTRUN_SIZE);
        vm.stopBroadcast();
    }

    function landControl() external {
        Ctx memory c = _ctx();
        _fill(c, c.plainKey, keccak256("landfall-demo-control"));
    }

    function landProtected() external {
        Ctx memory c = _ctx();
        _fill(c, c.protectedKey, _relayHash());
    }

    function backrunControl() external {
        Ctx memory c = _ctx();
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        c.botControl.backrun(c.plainKey, false);
        vm.stopBroadcast();
        console2.log("attacker P&L control ", c.botControl.pnl());
    }

    function backrunProtected() external {
        Ctx memory c = _ctx();
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        c.botProtected.backrun(c.protectedKey, false);
        vm.stopBroadcast();
        console2.log("attacker P&L Landfall", c.botProtected.pnl());
    }

    // =======================================================================================

    function _fill(Ctx memory c, PoolKey memory key, bytes32 relayHash) internal {
        LandfallHandler.Instruction memory ix = LandfallHandler.Instruction({
            relayHash: relayHash,
            key: key,
            zeroForOne: true,
            recipient: vm.envAddress("RECIPIENT"),
            minAmountOut: 0,
            fallbackRecipient: vm.envAddress("RECIPIENT")
        });
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        c.spoke.fillRelay(relayHash, address(c.handler), address(c.usdc), NOTIONAL, abi.encode(ix));
        vm.stopBroadcast();
    }

    function _swap(Ctx memory c, PoolKey memory key, bool zeroForOne, uint256 amountIn) internal {
        c.swapRouter.swap(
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

    function _relayHash() internal pure returns (bytes32) {
        return keccak256("landfall-demo-arrival");
    }

    function _orderedTokens() internal returns (MockERC20 usdc, MockERC20 weth) {
        uint256 salt;
        while (true) {
            address a = address(new MockERC20{salt: bytes32(salt)}("USD Coin", "USDC", 6));
            address b = address(new MockERC20{salt: bytes32(salt + 1)}("Wrapped Ether", "WETH", 18));
            if (a < b) return (MockERC20(a), MockERC20(b));
            salt += 2;
        }
    }

    function _startingSqrtPrice() internal pure returns (uint160) {
        uint256 ratio = FullMath.mulDiv(1e18, 1 << 192, USDC_PER_ETH * 1e6);
        return uint160(PremiumMath.sqrt(ratio));
    }

    function _ctx() internal view returns (Ctx memory c) {
        string memory j = vm.readFile(STATE);
        c.manager = PoolManager(vm.parseJsonAddress(j, ".poolManager"));
        c.swapRouter = PoolSwapTest(vm.parseJsonAddress(j, ".swapRouter"));
        c.usdc = MockERC20(vm.parseJsonAddress(j, ".token0"));
        c.weth = MockERC20(vm.parseJsonAddress(j, ".token1"));
        c.hook = LandfallHook(payable(vm.parseJsonAddress(j, ".hook")));
        c.reserve = LandfallReserve(payable(vm.parseJsonAddress(j, ".reserve")));
        c.handler = LandfallHandler(vm.parseJsonAddress(j, ".handler"));
        c.spoke = MockSpokePool(vm.parseJsonAddress(j, ".spokePool"));
        c.botControl = SandwichBot(vm.parseJsonAddress(j, ".botControl"));
        c.botProtected = SandwichBot(vm.parseJsonAddress(j, ".botProtected"));
        Currency c0 = Currency.wrap(address(c.usdc));
        Currency c1 = Currency.wrap(address(c.weth));
        c.protectedKey = PoolKey(c0, c1, FEE, TICK_SPACING, IHooks(address(c.hook)));
        c.plainKey = PoolKey(c0, c1, FEE, TICK_SPACING, IHooks(address(0)));
    }

    function _persist() internal {
        string memory o = "landfall-demo";
        vm.serializeUint(o, "chainId", block.chainid);
        vm.serializeAddress(o, "poolManager", _manager);
        vm.serializeAddress(o, "hook", _hook);
        vm.serializeAddress(o, "reserve", _reserve);
        vm.serializeAddress(o, "handler", _handler);
        vm.serializeAddress(o, "spokePool", _spoke);
        vm.serializeAddress(o, "token0", _token0);
        vm.serializeAddress(o, "token1", _token1);
        vm.serializeAddress(o, "swapRouter", _swapRouter);
        vm.serializeAddress(o, "botControl", _botControl);
        vm.serializeAddress(o, "botProtected", _botProtected);
        vm.serializeUint(o, "fee", uint256(FEE));
        vm.serializeUint(o, "tickSpacing", uint256(int256(TICK_SPACING)));
        vm.serializeBytes32(o, "poolId", _poolId);
        vm.serializeBytes32(o, "plainPoolId", _plainPoolId);
        vm.serializeString(o, "token0Symbol", "USDC");
        vm.serializeString(o, "token1Symbol", "WETH");
        vm.serializeUint(o, "token0Decimals", 6);
        string memory out = vm.serializeUint(o, "token1Decimals", 18);
        vm.writeJson(out, STATE);
    }
}
