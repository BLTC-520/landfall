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

/// @notice The single fact the reserve needs from the hook: how much of each currency is already
///         promised to active arrivals (PRD section 5.5).
interface ILandfallCommitments {
    function committedExposure(Currency currency) external view returns (uint256);
}

/// @title LandfallReserve
/// @notice Two-sided inventory that funds Path B interception fills and Path A true-ups, and
///         receives premium retention and forfeited bonds.
///
/// @dev Fillable inventory is held as ERC-6909 claim tokens inside the `PoolManager`, not as loose
///      ERC20. Two consequences, both of which the design needs:
///
///      1. A Path A true-up becomes a single `burn` against the manager's own accounting instead
///         of sync -> ERC20 transfer -> settle. That is most of what makes the PRD section 9
///         budget of 60k reachable.
///      2. Path B stops depending on the manager happening to hold enough of the INPUT token at
///         the instant of the fill. With claims there is no outbound ERC20 transfer to fail.
///
///      `inventory()` reports the claim balance - the capital that can actually answer a fill.
///      Idle ERC20 sitting here (retained premium, stray transfers) is reported by
///      `idleBalance()` and only counts once someone calls `convertToClaims`. Measuring solvency
///      against claims alone is the conservative direction. See DECISIONS.md D-013.
///
///      PRD section 10 item 2: the reserve is SEEDED AT DEPLOY. No ERC-4626 vault, no deposit
///      queue, no LP share accounting. That boundary is stated rather than half-built.
///
///      PRD section 13.8: unwind is manual and operator-gated. `swapOnPool` is the honest version
///      of a rebalancer - auditable, synchronous, and incapable of making the solvency invariant
///      depend on an asynchronous cross-chain leg (standing constraint section 15.2).
contract LandfallReserve is IUnlockCallback {
    using CurrencySettler for Currency;

    error NotOwner();
    error ZeroAddress();
    error TransferFailed();
    error NotPoolManager();
    error WouldBreakSolvency(address currency, uint256 leaving, uint256 held, uint256 committed);
    error Slippage(uint256 got, uint256 want);

    event OwnerSet(address indexed owner);
    event HookSet(address indexed hook);
    event Seeded(address indexed currency, uint256 amount);
    event Withdrawn(address indexed currency, address indexed to, uint256 amount);
    event PremiumRetained(address indexed currency, uint256 amount);
    event BondForfeited(uint256 amount);
    event Unwound(address indexed currencyIn, uint256 amountIn, uint256 amountOut);

    enum Action {
        Deposit,
        Withdraw,
        Unwind
    }

    address public owner;
    address public hook;
    IPoolManager public immutable poolManager;

    /// @notice Lifetime premium retained by the reserve, per currency. Reporting only.
    mapping(Currency => uint256) public premiumRetained;
    /// @notice Lifetime forfeited bonds, in wei.
    uint256 public bondsForfeited;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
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

    /// @notice Fillable inventory of `currency`, held as ERC-6909 claims inside the manager.
    ///         This is the right-hand side of the PRD section 5.5 solvency invariant.
    function inventory(Currency currency) public view returns (uint256) {
        return poolManager.balanceOf(address(this), currency.toId());
    }

    /// @notice Loose ERC20 held here that has not yet been folded into claims.
    function idleBalance(Currency currency) public view returns (uint256) {
        return currency.balanceOf(address(this));
    }

    // ---------------------------------------------------------------------------------------
    // hook-facing
    // ---------------------------------------------------------------------------------------

    /// @notice Record premium retained by the reserve. Tokens are transferred in by the hook.
    /// @dev Deliberately not converted to claims here - conversion needs its own unlock, and
    ///      registration is not the place to pay for one.
    function recordPremium(Currency currency, uint256 amount) external {
        if (msg.sender != hook) revert NotOwner();
        premiumRetained[currency] += amount;
        emit PremiumRetained(Currency.unwrap(currency), amount);
    }

    /// @notice Receive a forfeited bond, in native currency.
    function receiveBond() external payable {
        if (msg.sender != hook) revert NotOwner();
        bondsForfeited += msg.value;
        emit BondForfeited(msg.value);
    }

    // ---------------------------------------------------------------------------------------
    // owner / operator
    // ---------------------------------------------------------------------------------------

    /// @notice Authorise the hook and let it move this contract's claims inside the manager.
    /// @dev The operator grant is scoped to the manager's own ERC-6909 accounting: the hook can
    ///      move claims, and can do nothing else with anything held here.
    function setHook(address _hook) external onlyOwner {
        if (_hook == address(0)) revert ZeroAddress();
        if (hook != address(0)) poolManager.setOperator(hook, false);
        hook = _hook;
        poolManager.setOperator(_hook, true);
        emit HookSet(_hook);
    }

    function setOwner(address _owner) external onlyOwner {
        if (_owner == address(0)) revert ZeroAddress();
        owner = _owner;
        emit OwnerSet(_owner);
    }

    /// @notice Seed inventory at deploy. Converts straight into claims.
    function seed(Currency currency, uint256 amount) external onlyOwner {
        if (!IERC20Minimal(Currency.unwrap(currency)).transferFrom(msg.sender, address(this), amount)) {
            revert TransferFailed();
        }
        poolManager.unlock(abi.encode(Action.Deposit, currency, amount, address(0)));
        emit Seeded(Currency.unwrap(currency), amount);
    }

    /// @notice Fold idle ERC20 into fillable claims. Permissionless - it can only ever increase
    ///         inventory, so there is nothing to gate.
    function convertToClaims(Currency currency) external returns (uint256 amount) {
        amount = idleBalance(currency);
        if (amount == 0) return 0;
        poolManager.unlock(abi.encode(Action.Deposit, currency, amount, address(0)));
        emit Seeded(Currency.unwrap(currency), amount);
    }

    /// @notice Operator withdrawal, refused if it would break the PRD section 5.5 invariant.
    /// @dev The invariant suite (section 8.4) includes `withdrawReserve` as a handler action and
    ///      still asserts solvency at every step. That is only true if the reserve refuses to
    ///      withdraw capital it has already promised to active arrivals - so it does.
    function withdraw(Currency currency, address to, uint256 amount) external onlyOwner {
        _assertRemainsSolvent(currency, amount);
        poolManager.unlock(abi.encode(Action.Withdraw, currency, amount, to));
        emit Withdrawn(Currency.unwrap(currency), to, amount);
    }

    function withdrawNative(address payable to, uint256 amount) external onlyOwner {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    /// @notice Operator unwind of the directional inventory Path B leaves behind (PRD 13.8).
    function swapOnPool(PoolKey calldata key, bool zeroForOne, uint256 amountIn, uint256 minAmountOut)
        external
        onlyOwner
        returns (uint256 amountOut)
    {
        _assertRemainsSolvent(zeroForOne ? key.currency0 : key.currency1, amountIn);
        bytes memory res = poolManager.unlock(abi.encode(Action.Unwind, key, zeroForOne, amountIn, minAmountOut));
        amountOut = abi.decode(res, (uint256));
        emit Unwound(Currency.unwrap(zeroForOne ? key.currency0 : key.currency1), amountIn, amountOut);
    }

    function unlockCallback(bytes calldata data) external override returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        Action action = abi.decode(data[0:32], (Action));

        if (action == Action.Deposit) {
            (, Currency currency, uint256 amount,) = abi.decode(data, (Action, Currency, uint256, address));
            currency.settleTo(poolManager, address(this), amount);
            poolManager.mint(address(this), currency.toId(), amount);
            return "";
        }

        if (action == Action.Withdraw) {
            (, Currency currency, uint256 amount, address to) = abi.decode(data, (Action, Currency, uint256, address));
            poolManager.burn(address(this), currency.toId(), amount);
            poolManager.take(currency, to, amount);
            return "";
        }

        return _unwind(data);
    }

    function _unwind(bytes calldata data) internal returns (bytes memory) {
        (, PoolKey memory key, bool zeroForOne, uint256 amountIn, uint256 minAmountOut) =
            abi.decode(data, (Action, PoolKey, bool, uint256, uint256));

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
        uint256 amountOut = outAmt > 0 ? uint256(uint128(outAmt)) : 0;
        if (amountOut < minAmountOut) revert Slippage(amountOut, minAmountOut);

        poolManager.burn(address(this), cIn.toId(), amountIn);
        poolManager.mint(address(this), cOut.toId(), amountOut);

        return abi.encode(amountOut);
    }

    function _assertRemainsSolvent(Currency currency, uint256 leaving) internal view {
        if (hook == address(0)) return;
        uint256 held = inventory(currency);
        uint256 committed = ILandfallCommitments(hook).committedExposure(currency);
        if (held < leaving || held - leaving < committed) {
            revert WouldBreakSolvency(Currency.unwrap(currency), leaving, held, committed);
        }
    }

    receive() external payable {}
}
