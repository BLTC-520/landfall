// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IERC20Minimal} from "v4-core/src/interfaces/external/IERC20Minimal.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {CurrencySettler} from "./libraries/CurrencySettler.sol";
import {AcrossMessageHandler} from "./interfaces/IAcross.sol";

/// @title LandfallHandler
/// @notice Destination-chain entry point. Implements `handleV3AcrossMessage`, performs the swap
///         against the Landfall pool, and forwards the proceeds.
///
/// @dev PRD §6.4 is the whole point of this contract. The hook pays the Path A true-up and the
///      Path B interception fill into THIS contract's swap delta, and this contract forwards to
///      `instruction.recipient` — the recipient decoded from the Across message it was invoked
///      with. Nothing a registrant asserted at registration time can redirect a payout, because
///      registration never carried a recipient in the first place.
///
///      The hook, symmetrically, only honours a relay hash presented by a handler it trusts
///      (`LandfallHook.isTrustedHandler`). Those two facts together close the redirection attack.
contract LandfallHandler is AcrossMessageHandler, IUnlockCallback {
    using CurrencySettler for Currency;

    error NotSpokePool();
    error NotSelf();
    error NotPoolManager();
    error NotOwner();
    error WrongInputToken();
    error Slippage(uint256 got, uint256 want);
    error ZeroAddress();

    /// @notice The destination swap Landfall was asked to perform, decoded from the Across message.
    struct Instruction {
        bytes32 relayHash;
        PoolKey key;
        bool zeroForOne;
        address recipient; // the ONLY payout target - see contract docs
        uint256 minAmountOut;
        address fallbackRecipient;
    }

    event Landed(bytes32 indexed relayHash, address indexed recipient, uint256 amountIn, uint256 amountOut);
    event FellBack(bytes32 indexed relayHash, address indexed fallbackRecipient, uint256 amount, bytes reason);
    event SpokePoolSet(address indexed spokePool);

    IPoolManager public immutable poolManager;
    address public owner;
    address public spokePool;

    constructor(IPoolManager _poolManager, address _owner) {
        if (_owner == address(0)) revert ZeroAddress();
        poolManager = _poolManager;
        owner = _owner;
    }

    function setSpokePool(address _spokePool) external {
        if (msg.sender != owner) revert NotOwner();
        spokePool = _spokePool;
        emit SpokePoolSet(_spokePool);
    }

    function setOwner(address _owner) external {
        if (msg.sender != owner) revert NotOwner();
        if (_owner == address(0)) revert ZeroAddress();
        owner = _owner;
    }

    /// @inheritdoc AcrossMessageHandler
    /// @dev Mirrors `MulticallHandler`'s posture: a failed destination action must never strand
    ///      the user's funds inside the handler. On any revert the bridged token goes to the
    ///      fallback recipient and the fill still succeeds, so the relayer is still repaid.
    function handleV3AcrossMessage(address tokenSent, uint256 amount, address, bytes memory message) external {
        if (msg.sender != spokePool) revert NotSpokePool();
        Instruction memory ix = abi.decode(message, (Instruction));

        try this.executeSwap(tokenSent, amount, ix) returns (uint256 amountOut) {
            emit Landed(ix.relayHash, ix.recipient, amount, amountOut);
        } catch (bytes memory reason) {
            address to = ix.fallbackRecipient == address(0) ? ix.recipient : ix.fallbackRecipient;
            IERC20Minimal(tokenSent).transfer(to, amount);
            emit FellBack(ix.relayHash, to, amount, reason);
        }
    }

    /// @notice External only so `handleV3AcrossMessage` can wrap it in try/catch. Self-call gated.
    function executeSwap(address tokenSent, uint256 amount, Instruction memory ix)
        external
        returns (uint256 amountOut)
    {
        if (msg.sender != address(this)) revert NotSelf();
        Currency cIn = ix.zeroForOne ? ix.key.currency0 : ix.key.currency1;
        if (Currency.unwrap(cIn) != tokenSent) revert WrongInputToken();

        bytes memory res = poolManager.unlock(abi.encode(ix, amount));
        amountOut = abi.decode(res, (uint256));
        if (amountOut < ix.minAmountOut) revert Slippage(amountOut, ix.minAmountOut);

        Currency cOut = ix.zeroForOne ? ix.key.currency1 : ix.key.currency0;
        IERC20Minimal(Currency.unwrap(cOut)).transfer(ix.recipient, amountOut);
    }

    function unlockCallback(bytes calldata data) external override returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (Instruction memory ix, uint256 amount) = abi.decode(data, (Instruction, uint256));

        // hookData carries only the relay hash. Everything else the hook needs it already holds,
        // and everything else the payout needs stays here in the handler.
        BalanceDelta delta = poolManager.swap(
            ix.key,
            SwapParams({
                zeroForOne: ix.zeroForOne,
                amountSpecified: -int256(amount),
                sqrtPriceLimitX96: ix.zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            abi.encode(ix.relayHash)
        );

        Currency cIn = ix.zeroForOne ? ix.key.currency0 : ix.key.currency1;
        Currency cOut = ix.zeroForOne ? ix.key.currency1 : ix.key.currency0;

        int128 inDelta = ix.zeroForOne ? delta.amount0() : delta.amount1();
        int128 outDelta = ix.zeroForOne ? delta.amount1() : delta.amount0();

        uint256 owed = inDelta < 0 ? uint256(uint128(-inDelta)) : 0;
        uint256 amountOut = outDelta > 0 ? uint256(uint128(outDelta)) : 0;

        cIn.settleTo(poolManager, address(this), owed);
        cOut.takeTo(poolManager, address(this), amountOut);

        return abi.encode(amountOut);
    }
}
