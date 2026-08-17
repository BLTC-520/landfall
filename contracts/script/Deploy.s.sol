// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {IERC20Minimal} from "v4-core/src/interfaces/external/IERC20Minimal.sol";

import {LandfallHook} from "../src/LandfallHook.sol";
import {LandfallReserve} from "../src/LandfallReserve.sol";
import {LandfallHandler} from "../src/LandfallHandler.sol";
import {HookMiner} from "../src/libraries/HookMiner.sol";

/// @title Deploy
/// @notice Deploys Landfall against an existing v4 `PoolManager`.
///
/// @dev Chain-agnostic: every address comes from the environment, so the same script serves
///      Sepolia, Base Sepolia and a local Anvil fork. Required environment:
///
///        PRIVATE_KEY        deployer key
///        POOL_MANAGER       v4 PoolManager on the target chain
///        SPOKE_POOL         Across SpokePool on the target chain (0 to skip wiring)
///        TOKEN0 / TOKEN1    pool currencies, ascending by address
///        SEED0 / SEED1      reserve seed amounts (PRD section 10 item 2)
///        FEE / TICK_SPACING optional, default 500 / 10
///        INIT_SQRT_PRICE    optional; when set and the pool is uninitialised, initialise it
///
///      The CREATE2 salt is mined against the canonical deterministic deployer
///      (0x4e59...4956C), which is present on every chain Foundry targets, so the hook lands on
///      the SAME address on both chains when the constructor args match.
contract Deploy is Script {
    /// @dev Deterministic CREATE2 factory, deployed at the same address on every EVM chain.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    /// @dev PRD section 6.2 bitmap.
    uint160 internal constant FLAGS = 0x10CC;

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(pk);
        IPoolManager manager = IPoolManager(vm.envAddress("POOL_MANAGER"));
        address spokePool = vm.envOr("SPOKE_POOL", address(0));
        Currency c0 = Currency.wrap(vm.envAddress("TOKEN0"));
        Currency c1 = Currency.wrap(vm.envAddress("TOKEN1"));
        uint24 fee = uint24(vm.envOr("FEE", uint256(500)));
        int24 tickSpacing = int24(int256(vm.envOr("TICK_SPACING", uint256(10))));

        require(Currency.unwrap(c0) < Currency.unwrap(c1), "TOKEN0 must sort below TOKEN1");

        vm.startBroadcast(pk);

        LandfallReserve reserve = new LandfallReserve(manager, deployer);

        (address hookAddr, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(LandfallHook).creationCode, abi.encode(manager, deployer));
        LandfallHook hook = new LandfallHook{salt: salt}(manager, deployer);
        require(address(hook) == hookAddr, "mined address mismatch");
        require(uint160(address(hook)) & 0x3FFF == FLAGS, "permission bitmap mismatch");

        LandfallHandler handler = new LandfallHandler(manager, deployer);
        if (spokePool != address(0)) handler.setSpokePool(spokePool);

        reserve.setHook(address(hook));
        hook.setReserve(reserve);
        hook.setTrustedHandler(address(handler), true);

        PoolKey memory key = PoolKey(c0, c1, fee, tickSpacing, IHooks(address(hook)));
        PoolId id = key.toId();

        uint256 initPrice = vm.envOr("INIT_SQRT_PRICE", uint256(0));
        if (initPrice != 0) {
            manager.initialize(key, uint160(initPrice));
        }

        // Prime the oracle ring buffer so the first 256 swaps do not each carry a 17k
        // zero-to-nonzero SSTORE surcharge. Batched to keep each transaction under the block
        // gas limit. See VolEMA.grow.
        for (uint16 i; i < 256; i += 32) {
            hook.growBuffer(id, i, i + 32);
        }

        uint256 seed0 = vm.envOr("SEED0", uint256(0));
        uint256 seed1 = vm.envOr("SEED1", uint256(0));
        if (seed0 > 0) {
            IERC20Minimal(Currency.unwrap(c0)).approve(address(reserve), seed0);
            reserve.seed(c0, seed0);
        }
        if (seed1 > 0) {
            IERC20Minimal(Currency.unwrap(c1)).approve(address(reserve), seed1);
            reserve.seed(c1, seed1);
        }

        vm.stopBroadcast();

        console2.log("chainId        ", block.chainid);
        console2.log("PoolManager    ", address(manager));
        console2.log("LandfallHook   ", address(hook));
        console2.log("  salt         ", vm.toString(salt));
        console2.log("  flags (low14)", uint256(uint160(address(hook)) & 0x3FFF));
        console2.log("LandfallReserve", address(reserve));
        console2.log("LandfallHandler", address(handler));
        console2.log("SpokePool      ", spokePool);
        console2.log("poolId         ", vm.toString(PoolId.unwrap(id)));

        string memory json = string.concat(
            '{"chainId":',
            vm.toString(block.chainid),
            ',"poolManager":"',
            vm.toString(address(manager)),
            '","hook":"',
            vm.toString(address(hook)),
            '","reserve":"',
            vm.toString(address(reserve)),
            '","handler":"',
            vm.toString(address(handler)),
            '","spokePool":"',
            vm.toString(spokePool),
            '","token0":"',
            vm.toString(Currency.unwrap(c0)),
            '","token1":"',
            vm.toString(Currency.unwrap(c1)),
            '","fee":',
            vm.toString(uint256(fee)),
            ',"tickSpacing":',
            vm.toString(uint256(int256(tickSpacing))),
            ',"poolId":"',
            vm.toString(PoolId.unwrap(id)),
            '","salt":"',
            vm.toString(salt),
            '"}'
        );
        vm.writeFile(string.concat("../frontend/public/deployments/", vm.toString(block.chainid), ".json"), json);
    }
}
