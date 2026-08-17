// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/src/types/Currency.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IERC20Minimal} from "v4-core/src/interfaces/external/IERC20Minimal.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {CurrencySettler} from "./libraries/CurrencySettler.sol";

/// @title LandfallReserve
/// @notice Two-sided inventory that funds Path B interception fills and Path A true-ups, and
///         receives premium retention and forfeited bonds.
/// @dev PRD §10 item 2: the reserve is SEEDED AT DEPLOY. There is no ERC-4626 vault, no deposit
///      queue and no LP share accounting in the MVP — `seed` is owner-gated and withdrawal is
///      owner-gated. That boundary is stated rather than half-built.
///
///      PRD §13.8: unwind is manual and operator-gated for the hackathon. `swapOnPool` is the
///      honest version of a rebalancer — auditable, synchronous, and incapable of making the
///      solvency invariant depend on an asynchronous cross-chain leg (standing constraint §15.2).
contract LandfallReserve is IUnlockCallback {
    using CurrencySettler for Currency;

    error NotOwner();
    error NotHook();
    error ZeroAddress();
    error TransferFailed();
    error NotPoolManager();
    error InsufficientInventory(address currency, uint256 requested, uint256 held);

    event OwnerSet(address indexed owner);
    event HookSet(address indexed hook);
    event Seeded(address indexed currency, uint256 amount);
    event Withdrawn(address indexed currency, address indexed to, uint256 amount);
    event ReserveSettled(address indexed currency, address indexed to, uint256 amount, bytes32 indexed relayHash);
    event PremiumRetained(address indexed currency, uint256 amount);
    event BondForfeited(uint256 amount);
    event Unwound(address indexed currencyIn, uint256 amountIn, uint256 amountOut);

    address public owner;
    address public hook;
    IPoolManager public immutable poolManager;

    /// @notice Lifetime premium retained by the reserve, per currency. Reporting only.
    mapping(Currency => uint256) public premiumRetained;
    /// @notice Lifetime value paid out to fills and true-ups, per currency. Reporting only.
    mapping(Currency => uint256) public paidOut;
    /// @notice Lifetime forfeited bonds, in wei.
    uint256 public bondsForfeited;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyHook() {
        if (msg.sender != hook) revert NotHook();
        _;
    }

    constructor(IPoolManager _poolManager, address _owner) {
        if (_owner == address(0)) revert ZeroAddress();
        poolManager = _poolManager;
        owner = _owner;
        emit OwnerSet(_owner);
    }

    // ---------------------------------------------------------------------------------------
    // views
    // ---------------------------------------------------------------------------------------

    /// @notice Live inventory of `currency`. The truth the solvency invariant is measured against.
    function inventory(Currency currency) public view returns (uint256) {
        return currency.balanceOf(address(this));
    }

    // ---------------------------------------------------------------------------------------
    // hook-facing
    // ---------------------------------------------------------------------------------------

    /// @notice Move `amount` of `currency` out of the reserve to `to`.
    /// @dev Called by the hook inside the unlock cycle — either to the PoolManager (as the
    ///      transfer half of a sync/transfer/settle) or, never in the MVP, elsewhere.
    function push(Currency currency, address to, uint256 amount, bytes32 relayHash) external onlyHook {
        if (amount == 0) return;
        uint256 held = inventory(currency);
        if (held < amount) revert InsufficientInventory(Currency.unwrap(currency), amount, held);
        _transfer(currency, to, amount);
        paidOut[currency] += amount;
        emit ReserveSettled(Currency.unwrap(currency), to, amount, relayHash);
    }

    /// @notice Record premium retained by the reserve. Tokens are transferred in by the caller.
    function recordPremium(Currency currency, uint256 amount) external onlyHook {
        premiumRetained[currency] += amount;
        emit PremiumRetained(Currency.unwrap(currency), amount);
    }

    /// @notice Receive a forfeited bond, in native currency.
    function receiveBond() external payable onlyHook {
        bondsForfeited += msg.value;
        emit BondForfeited(msg.value);
    }

    // ---------------------------------------------------------------------------------------
    // owner / operator
    // ---------------------------------------------------------------------------------------

    function setHook(address _hook) external onlyOwner {
        if (_hook == address(0)) revert ZeroAddress();
        hook = _hook;
        emit HookSet(_hook);
    }

    function setOwner(address _owner) external onlyOwner {
        if (_owner == address(0)) revert ZeroAddress();
        owner = _owner;
        emit OwnerSet(_owner);
    }

    /// @notice Seed inventory at deploy (PRD §10 item 2).
    function seed(Currency currency, uint256 amount) external onlyOwner {
        if (!IERC20Minimal(Currency.unwrap(currency)).transferFrom(msg.sender, address(this), amount)) {
            revert TransferFailed();
        }
        emit Seeded(Currency.unwrap(currency), amount);
    }

    function withdraw(Currency currency, address to, uint256 amount) external onlyOwner {
        _transfer(currency, to, amount);
        emit Withdrawn(Currency.unwrap(currency), to, amount);
    }

    function withdrawNative(address payable to, uint256 amount) external onlyOwner {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    /// @notice Operator unwind of directional inventory left by Path B (PRD §13.8).
    /// @dev Deliberately a plain exact-input v4 swap owned by the operator. No allowance is
    ///      granted to any other contract and nothing here can be reached by the hook.
    function swapOnPool(PoolKey calldata key, bool zeroForOne, uint256 amountIn, uint256 minAmountOut)
        external
        onlyOwner
        returns (uint256 amountOut)
    {
        bytes memory res = poolManager.unlock(abi.encode(key, zeroForOne, amountIn, minAmountOut));
        amountOut = abi.decode(res, (uint256));
        emit Unwound(Currency.unwrap(zeroForOne ? key.currency0 : key.currency1), amountIn, amountOut);
    }

    function unlockCallback(bytes calldata data) external override returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (PoolKey memory key, bool zeroForOne, uint256 amountIn, uint256 minAmountOut) =
            abi.decode(data, (PoolKey, bool, uint256, uint256));

        BalanceDelta delta = poolManager.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );

        Currency cIn = zeroForOne ? key.currency0 : key.currency1;
        Currency cOut = zeroForOne ? key.currency1 : key.currency0;
        int128 outAmt = zeroForOne ? delta.amount1() : delta.amount0();
        uint256 amountOut = uint256(int256(outAmt));
        require(amountOut >= minAmountOut, "slippage");

        cIn.settleTo(poolManager, address(this), amountIn);
        cOut.takeTo(poolManager, address(this), amountOut);

        return abi.encode(amountOut);
    }

    function _transfer(Currency currency, address to, uint256 amount) private {
        if (amount == 0) return;
        if (!IERC20Minimal(Currency.unwrap(currency)).transfer(to, amount)) revert TransferFailed();
    }

    receive() external payable {}
}
