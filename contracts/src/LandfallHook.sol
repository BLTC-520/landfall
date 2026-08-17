// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IUnlockCallback} from "v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IERC20Minimal} from "v4-core/src/interfaces/external/IERC20Minimal.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {SafeCast} from "v4-core/src/libraries/SafeCast.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary, toBeforeSwapDelta} from "v4-core/src/types/BeforeSwapDelta.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {BaseHook} from "./libraries/BaseHook.sol";
import {PriceMath} from "./libraries/PriceMath.sol";
import {PremiumMath} from "./PremiumMath.sol";
import {VolEMA} from "./VolEMA.sol";
import {LandfallReserve} from "./LandfallReserve.sol";
import {
    Arrival,
    RegisterParams,
    Path,
    DeclineReason,
    Status,
    ILandfallEvents,
    ILandfallErrors
} from "./interfaces/ILandfall.sol";

/// @title LandfallHook
/// @notice A Uniswap v4 hook that gives announced cross-chain arrivals a locked execution price,
///         and takes the trade away from the pool when the pool has been manipulated.
///
/// @dev Standing constraint (PRD section 15.3): Landfall can under-protect; it cannot brick the
///      pool. Every guard on the swap path falls through to an ordinary v4 swap rather than
///      reverting. The only reverts live on the registration path, which is not in the hot path
///      and where reverting is the correct answer.
contract LandfallHook is BaseHook, IUnlockCallback, ILandfallEvents, ILandfallErrors {
    using StateLibrary for IPoolManager;
    using VolEMA for VolEMA.State;
    using SafeCast for uint256;

    // -------------------------------------------------------------------------------------
    // constants
    // -------------------------------------------------------------------------------------

    uint256 internal constant BPS = 10_000;
    uint256 internal constant WAD = 1e18;
    uint256 internal constant PIPS = 1_000_000; // LP fee denominator

    /// @notice PRD section 5.3 floor for the variable-theta clamp.
    uint16 public constant MIN_THETA_BPS = 8;

    /// @notice PRD section 5.4 - DECLINE_TOLERANCE = 3 x bandBps, fixed, deliberately wide.
    uint256 public constant DECLINE_TOLERANCE_MULTIPLE = 3;

    /// @notice Anti-burst registration cap (PRD section 7 attack 4).
    uint8 public constant MAX_REGISTRATIONS_PER_BLOCK = 8;

    /// @dev Gas units assumed for a landing, used only to size the anti-grief bond.
    uint256 public constant BOND_GAS_UNITS = 250_000;

    /// @notice Everything registration derives from pool state, so a registrant can price the
    ///         call before making it and tests can assert the derivation in one place.
    struct Quote {
        uint160 locked;
        bool fromTwap;
        uint16 band;
        uint16 theta;
        uint128 exposure;
        uint128 premium;
        uint96 bond;
    }

    // Transient-storage slots (EVM: cancun). Path A context handed from beforeSwap to afterSwap.
    bytes32 private constant T_RELAY_HASH = keccak256("landfall.transient.relayHash");
    bytes32 private constant T_LOCKED_OUT = keccak256("landfall.transient.lockedOut");
    bytes32 private constant T_AVAILABLE = keccak256("landfall.transient.available");

    // -------------------------------------------------------------------------------------
    // storage
    // -------------------------------------------------------------------------------------

    address public owner;
    LandfallReserve public reserve;

    /// @notice Kill switch. PRD section 7 attack 9 - forces every path to plain v4 behaviour.
    bool public emergencyDisabled;

    /// @notice PRD section 6.4 - only a trusted handler may claim an arrival on behalf of a user.
    ///         This, not a registrant-supplied address, is what binds the payout.
    mapping(address => bool) public isTrustedHandler;

    mapping(bytes32 relayHash => Arrival) public arrivals;
    mapping(PoolId => PoolKey) public poolKeys;
    mapping(PoolId => VolEMA.State) internal _oracle;

    /// @notice Per-pool band, 0 means `defaultBandBps`. PRD section 13.3: the MVP writes the pool
    ///         default into each arrival, but the storage and the weighted maths are per-arrival
    ///         from the first commit so the upgrade needs no migration.
    mapping(PoolId => uint16) public poolBandBps;

    /// @notice PRD section 13.7 - per-pool K_THETA, 0 means `defaultKThetaBps`.
    mapping(PoolId => uint16) public kThetaBps;

    /// @notice Sum over active arrivals of (locked output x bandBps / 10 000), per OUTPUT
    ///         currency. The left-hand side of the solvency invariant, PRD section 5.5.
    mapping(Currency => uint256) public committedExposure;

    /// @notice Premium earmarked for LPs, awaiting `flushDonations`.
    mapping(PoolId => mapping(Currency => uint256)) public pendingDonation;

    mapping(bytes32 => uint8) private _regsInBlock;

    // --- governance parameters -------------------------------------------------------------

    uint16 public defaultBandBps = 50; // PRD section 5.3
    uint16 public interceptThresholdBps = 15; // PRD section 5.3, fixed for MVP
    bool public useVariableTheta; // PRD section 13.1 - clamp scaffolded, off by default
    uint16 public defaultKThetaBps = 7000; // 0.70, expressed in bps of WAD (see _kThetaWad)
    uint32 public maxWindowSeconds = 600; // PRD section 5.3
    uint256 public kWad = 0.40e18; // PRD section 5.1 risk load
    uint16 public minPremiumBps = 3; // PRD section 5.1 floor
    uint256 public minBond = 0.001 ether; // PRD section 5.2
    uint16 public premiumLpShareBps = 7000; // PRD section 5.1 - 70% to LPs

    // -------------------------------------------------------------------------------------

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(IPoolManager _poolManager, address _owner) BaseHook(_poolManager) {
        if (_owner == address(0)) revert ZeroAddress();
        owner = _owner;
    }

    /// @notice PRD section 6.2. The CREATE2 salt is mined so the low 14 bits of this address are
    ///         AFTER_INITIALIZE | BEFORE_SWAP | AFTER_SWAP | BEFORE_SWAP_RETURNS_DELTA |
    ///         AFTER_SWAP_RETURNS_DELTA = 0x10CC.
    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: true,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: true,
            afterSwapReturnDelta: true,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    // =======================================================================================
    // hook callbacks
    // =======================================================================================

    function afterInitialize(address, PoolKey calldata key, uint160, int24 tick)
        external
        override
        onlyPoolManager
        returns (bytes4)
    {
        PoolId id = key.toId();
        poolKeys[id] = key;
        _oracle[id].initialize(tick, uint32(block.timestamp));
        return IHooks.afterInitialize.selector;
    }

    function beforeSwap(address sender, PoolKey calldata key, SwapParams calldata params, bytes calldata hookData)
        external
        override
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId id = key.toId();
        (uint160 spot, int24 tick,, uint24 lpFee) = poolManager.getSlot0(id);

        // The oracle is maintained for EVERY swap, protected or not. This is the only write point
        // the section 6.2 bitmap allows, so skipping it on unprotected flow would starve the
        // buffer exactly when the pool is busiest. Measured cost: ~8k on an ordinary swap.
        _oracle[id].write(tick, uint32(block.timestamp));

        _clearTransient();

        bytes32 relayHash = _identifyLanding(sender, id, params, hookData);
        if (relayHash == bytes32(0)) {
            return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        return _land(relayHash, key, id, params, spot, tick, lpFee);
    }

    function afterSwap(address, PoolKey calldata key, SwapParams calldata params, BalanceDelta delta, bytes calldata)
        external
        override
        onlyPoolManager
        returns (bytes4, int128)
    {
        bytes32 relayHash = bytes32(_tload(T_RELAY_HASH));
        if (relayHash == bytes32(0)) return (IHooks.afterSwap.selector, int128(0));

        uint256 lockedOut = _tload(T_LOCKED_OUT);
        int128 realisedSigned = params.zeroForOne ? delta.amount1() : delta.amount0();
        int128 hookDelta = _trueUp(
            relayHash,
            params.zeroForOne ? key.currency1 : key.currency0,
            lockedOut,
            realisedSigned > 0 ? uint256(uint128(realisedSigned)) : 0
        );
        _clearTransient();
        return (IHooks.afterSwap.selector, hookDelta);
    }

    /// @dev PRD section 4.4 Path A. Symmetric and capped at `bandBps`: the reserve pays a
    ///      shortfall and captures a surplus, both bounded. Anything beyond the band accrues to
    ///      the user rather than being swallowed. An asymmetric version of this is exactly the
    ///      free short-dated option section 4.6 exists to prevent.
    function _trueUp(bytes32 relayHash, Currency outC, uint256 lockedOut, uint256 realisedOut)
        internal
        returns (int128 hookDelta)
    {
        uint256 band = (lockedOut * arrivals[relayHash].bandBps) / BPS;

        if (realisedOut < lockedOut) {
            uint256 shortfall = lockedOut - realisedOut;
            bool capped = shortfall > band;
            if (capped) shortfall = band;

            uint256 avail = _tload(T_AVAILABLE);
            if (shortfall > avail) shortfall = avail; // cannot pay what is not held

            if (shortfall > 0) {
                // Burning the reserve's claims credits this hook inside the manager's own
                // accounting. No ERC20 transfer, no second sync/settle pair.
                poolManager.burn(address(reserve), outC.toId(), shortfall);
                hookDelta = -(shortfall.toInt128());
            }
            emit TrueUp(relayHash, int256(shortfall), lockedOut, realisedOut, capped);
        } else if (realisedOut > lockedOut) {
            uint256 surplus = realisedOut - lockedOut;
            bool capped = surplus > band;
            if (capped) surplus = band;
            if (surplus > 0) {
                poolManager.mint(address(reserve), outC.toId(), surplus);
                hookDelta = surplus.toInt128();
            }
            emit TrueUp(relayHash, -int256(surplus), lockedOut, realisedOut, capped);
        } else {
            emit TrueUp(relayHash, int256(0), lockedOut, realisedOut, false);
        }
    }

    // =======================================================================================
    // landing
    // =======================================================================================

    /// @dev Returns the relay hash when this swap is a valid landing, or bytes32(0) when it is
    ///      ordinary flow. Never reverts: unrecognised flow is a plain v4 swap.
    function _identifyLanding(address sender, PoolId id, SwapParams calldata params, bytes calldata hookData)
        internal
        view
        returns (bytes32)
    {
        if (hookData.length < 32) return bytes32(0);
        // PRD section 6.4: the payout follows the handler's decoded Across recipient, so only a
        // handler this hook trusts may claim an arrival. Anyone else calling `swap` with a
        // borrowed relay hash gets an ordinary swap and none of the reserve's money.
        if (!isTrustedHandler[sender]) return bytes32(0);
        if (params.amountSpecified >= 0) return bytes32(0); // exactInput only, PRD section 6.6

        bytes32 relayHash = abi.decode(hookData[0:32], (bytes32));
        Arrival storage a = arrivals[relayHash];
        if (a.status != Status.Registered) return bytes32(0);
        if (PoolId.unwrap(a.poolId) != PoolId.unwrap(id)) return bytes32(0);
        if (a.zeroForOne != params.zeroForOne) return bytes32(0);
        if (block.timestamp > a.landBy) return bytes32(0); // late fill is ordinary flow (7.7)
        return relayHash;
    }

    function _land(
        bytes32 relayHash,
        PoolKey calldata key,
        PoolId id,
        SwapParams calldata params,
        uint160 spot,
        int24 tick,
        uint24 lpFee
    ) internal returns (bytes4, BeforeSwapDelta, uint24) {
        Arrival storage a = arrivals[relayHash];
        Currency outC = params.zeroForOne ? key.currency1 : key.currency0;

        if (emergencyDisabled) {
            _finalise(relayHash, a, outC, Path.Decline, DeclineReason.HookDisabled, a.lockedSqrtPriceX96, spot, spot);
            return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        (uint160 fair,, bool fresh) = _oracle[id].consultSqrtPrice(tick, uint32(block.timestamp));
        if (!fresh) {
            _finalise(relayHash, a, outC, Path.Decline, DeclineReason.StaleOracle, a.lockedSqrtPriceX96, spot, spot);
            return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        uint256 amountIn = uint256(-params.amountSpecified);
        uint256 lockedOut = _lockedOut(amountIn, a.lockedSqrtPriceX96, a.zeroForOne, lpFee);

        (Path path, DeclineReason reason, uint256 available) = _resolve(a, outC, spot, fair, amountIn, lockedOut);

        _finalise(relayHash, a, outC, path, reason, a.lockedSqrtPriceX96, fair, spot);

        if (path == Path.Intercept) {
            return (IHooks.beforeSwap.selector, _intercept(relayHash, key, params, amountIn, lockedOut), 0);
        }

        if (path == Path.PassThrough) {
            _tstore(T_RELAY_HASH, uint256(relayHash));
            _tstore(T_LOCKED_OUT, lockedOut);
            _tstore(T_AVAILABLE, available);
        }

        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    /// @notice PRD section 4.4 evaluation order: C (cannot fill) -> C (absurd lock) -> A -> B.
    /// @dev The first decline test is applied at the requirement of the path being considered:
    ///      Path A needs the band covered, Path B needs the whole fill covered. Testing B's
    ///      requirement before A would decline clean-pool arrivals the reserve could easily have
    ///      trued up. See DECISIONS.md D-012.
    function _resolve(
        Arrival storage a,
        Currency outC,
        uint160 spot,
        uint160 fair,
        uint256 amountIn,
        uint256 lockedOut
    ) internal view returns (Path, DeclineReason, uint256) {
        // The arrival is only provisioned up to its registered notional.
        if (amountIn > a.notional) return (Path.Decline, DeclineReason.InsufficientReserve, 0);

        uint256 available = _availableFor(outC, a.exposure);
        uint256 band = (lockedOut * a.bandBps) / BPS;

        // C1 - the reserve cannot even honour a Path A true-up.
        if (available < band) return (Path.Decline, DeclineReason.InsufficientReserve, available);

        // C2 - the lock has become absurd. A circuit breaker, not a favourable-move opt-out.
        int256 favourable = PriceMath.favourableBps(spot, a.lockedSqrtPriceX96, a.zeroForOne);
        if (favourable > int256(DECLINE_TOLERANCE_MULTIPLE * uint256(a.bandBps))) {
            return (Path.Decline, DeclineReason.FavourablePriceMove, available);
        }

        // A - inside theta, measured against the FAIR price, never against the lock (PRD 13.6).
        int256 adverse = PriceMath.adverseBps(spot, fair, a.zeroForOne);
        if (adverse <= int256(uint256(a.thetaBps))) return (Path.PassThrough, DeclineReason.None, available);

        // B - interception, but only if it can be funded without breaking solvency for the other
        // active arrivals. Gating on `available` rather than raw inventory is what keeps the
        // section 5.5 invariant true across an interception, which drains far more than one band.
        if (lockedOut > available) return (Path.Decline, DeclineReason.InsufficientReserve, available);
        return (Path.Intercept, DeclineReason.None, available);
    }

    /// @dev PRD section 4.4 Path B. NoOp custom-curve pattern: the returned specified delta
    ///      cancels the swap amount exactly, so `PoolManager` performs no swap at all.
    ///
    ///      Both legs move as ERC-6909 claims. That removes the one failure mode a
    ///      transfer-based interception has - needing the manager to hold enough of the input
    ///      token at the instant of the fill - and keeps the whole interception inside one
    ///      unlock cycle with nothing left unsettled (PRD section 6.6).
    function _intercept(
        bytes32 relayHash,
        PoolKey calldata key,
        SwapParams calldata params,
        uint256 amountIn,
        uint256 amountOut
    ) internal returns (BeforeSwapDelta) {
        Currency inC = params.zeroForOne ? key.currency0 : key.currency1;
        Currency outC = params.zeroForOne ? key.currency1 : key.currency0;

        // The hook owes the output: burn it out of the reserve's claims.
        poolManager.burn(address(reserve), outC.toId(), amountOut);
        // The hook is owed the input: mint it into the reserve's claims. Two-sided inventory.
        poolManager.mint(address(reserve), inC.toId(), amountIn);

        emit Intercepted(relayHash, amountIn, amountOut);

        // specified = +amountIn (hook is owed the input), unspecified = -amountOut (hook owes it)
        return toBeforeSwapDelta(int128(int256(amountIn)), -int128(int256(amountOut)));
    }

    /// @dev Every landing ends here, so this is deliberately the cheapest thing that can still
    ///      tell the whole story: one status write, one exposure release, one log line. The bond
    ///      refund is NOT credited here - see `claimBond`.
    function _finalise(
        bytes32 relayHash,
        Arrival storage a,
        Currency outC,
        Path path,
        DeclineReason reason,
        uint160 locked,
        uint160 fair,
        uint160 spot
    ) internal {
        a.status = Status.Landed;
        uint256 exposure = a.exposure;
        uint256 committed = committedExposure[outC];
        committedExposure[outC] = committed > exposure ? committed - exposure : 0;

        emit PathSelected(relayHash, path, reason, locked, fair, spot, PriceMath.deviationBps(spot, fair));
    }

    // =======================================================================================
    // registration
    // =======================================================================================

    /// @notice Register an arrival during bridge flight. Permissionless.
    /// @dev PRD sections 6.4 / 13.4: `msg.sender` posts the bond and premium, and that is the
    ///      ONLY thing they control. The payout at landing follows the handler's decoded Across
    ///      recipient, so there is no registrant-supplied address to redirect.
    function register(bytes32 relayHash, RegisterParams calldata p)
        public
        payable
        returns (uint128 premiumCharged, uint96 bondPosted)
    {
        if (address(reserve) == address(0)) revert ReserveNotSet();
        if (arrivals[relayHash].status != Status.None) revert AlreadyRegistered();
        if (p.notional == 0) revert ZeroNotional();
        if (p.landBy <= block.timestamp) revert WindowInPast();
        if (p.landBy - block.timestamp > maxWindowSeconds) revert WindowTooLong();

        PoolId id = p.key.toId();
        if (Currency.unwrap(poolKeys[id].currency0) == address(0) && poolKeys[id].tickSpacing == 0) {
            revert UnknownPool();
        }

        // rate limit - PRD section 7 attack 4, burst case
        bytes32 rlKey = keccak256(abi.encodePacked(msg.sender, block.number));
        if (++_regsInBlock[rlKey] > MAX_REGISTRATIONS_PER_BLOCK) revert RegistrationRateLimited();

        Quote memory q = _quote(id, p);

        if (msg.value < q.bond) revert InsufficientBond();
        bondPosted = uint96(msg.value);

        {
            Currency outC = p.zeroForOne ? p.key.currency1 : p.key.currency0;
            if (committedExposure[outC] + q.exposure > reserve.inventory(outC)) {
                revert InsufficientReserveCapacity();
            }
            committedExposure[outC] += q.exposure;
        }

        _collectPremium(id, p.zeroForOne ? p.key.currency0 : p.key.currency1, q.premium);

        arrivals[relayHash] = Arrival({
            poolId: id,
            registrant: msg.sender,
            zeroForOne: p.zeroForOne,
            bandBps: q.band,
            status: Status.Registered,
            registeredAt: uint32(block.timestamp),
            landBy: p.landBy,
            notional: p.notional,
            exposure: q.exposure,
            lockedSqrtPriceX96: q.locked,
            bond: bondPosted,
            premium: q.premium,
            thetaBps: q.theta
        });

        _emitRegistered(relayHash, id, p, q, bondPosted);
        premiumCharged = q.premium;
    }

    function _emitRegistered(bytes32 relayHash, PoolId id, RegisterParams calldata p, Quote memory q, uint96 bondPosted)
        internal
    {
        emit ArrivalRegistered(
            relayHash,
            id,
            msg.sender,
            p.zeroForOne,
            p.notional,
            q.locked,
            q.fromTwap,
            q.premium,
            bondPosted,
            q.band,
            q.theta,
            p.landBy
        );
    }

    /// @notice PRD section 13.4 relayer-facing alias. Identical semantics - registration was
    ///         already permissionless, and the registrant supplies no recipient, so there is
    ///         nothing extra to authorise. Named so the integration path reads clearly.
    function registerFor(bytes32 relayHash, RegisterParams calldata p) external payable returns (uint128, uint96) {
        return register(relayHash, p);
    }

    /// @notice Off-chain quote so a registrant can size `msg.value` and the premium approval.
    function quoteRegistration(RegisterParams calldata p) external view returns (Quote memory) {
        return _quote(p.key.toId(), p);
    }

    function _quote(PoolId id, RegisterParams calldata p) internal view returns (Quote memory q) {
        (uint160 spot, int24 tick,, uint24 lpFee) = poolManager.getSlot0(id);
        (uint160 twap,, bool fresh) = _oracle[id].consultSqrtPrice(tick, uint32(block.timestamp));
        if (!fresh) revert StaleOracle();

        // PRD section 6.5 - the snapshot takes whichever of spot and TWAP60 is better for the
        // user, so a pre-registration push makes the lock BETTER for them. Self-defeating.
        (q.locked, q.fromTwap) = PriceMath.favourableSnapshot(spot, twap, p.zeroForOne);

        q.band = poolBandBps[id];
        if (q.band == 0) q.band = defaultBandBps;
        if (q.band == 0) revert InvalidBand();

        uint256 t = uint256(p.landBy) - block.timestamp;
        uint256 sigma = _oracle[id].sigmaWad();

        q.theta = useVariableTheta
            ? PremiumMath.thetaBps(sigma, t, _kThetaWad(id), q.band, MIN_THETA_BPS)
            : PremiumMath.clampTheta(interceptThresholdBps, q.band, MIN_THETA_BPS);

        q.premium = PremiumMath.premium(p.notional, sigma, t, kWad, minPremiumBps).toUint128();
        q.exposure = ((_lockedOut(p.notional, q.locked, p.zeroForOne, lpFee) * q.band) / BPS).toUint128();

        uint256 gasBond = block.basefee * BOND_GAS_UNITS * 3;
        q.bond = uint96(gasBond > minBond ? gasBond : minBond);
    }

    function _collectPremium(PoolId id, Currency inC, uint128 premium_) internal {
        if (premium_ == 0) return;
        if (!IERC20Minimal(Currency.unwrap(inC)).transferFrom(msg.sender, address(this), premium_)) {
            revert TransferFailed();
        }
        uint256 toLps = (uint256(premium_) * premiumLpShareBps) / BPS;
        uint256 toReserve = premium_ - toLps;

        if (toReserve > 0) {
            if (!IERC20Minimal(Currency.unwrap(inC)).transfer(address(reserve), toReserve)) revert TransferFailed();
            reserve.recordPremium(inC, toReserve);
        }
        pendingDonation[id][inC] += toLps;
        emit PremiumAccrued(id, toReserve, toLps);
    }

    /// @notice Expire an arrival that never landed. Permissionless. PRD section 5.2.
    function expire(bytes32 relayHash) external {
        Arrival storage a = arrivals[relayHash];
        if (a.status != Status.Registered) revert IllegalStatusTransition(a.status, Status.Expired);
        if (block.timestamp <= a.landBy) revert NotExpiredYet();

        a.status = Status.Expired;
        Currency outC = _outCurrency(a);
        uint256 committed = committedExposure[outC];
        committedExposure[outC] = committed > a.exposure ? committed - a.exposure : 0;

        uint96 bond = a.bond;
        a.bond = 0;
        if (bond > 0) reserve.receiveBond{value: bond}();
        emit ArrivalExpired(relayHash, bond);
    }

    /// @notice Pull a refunded bond after a successful land. PRD section 5.2.
    /// @dev Deliberately NOT credited during the landing. Writing a fresh non-zero storage slot
    ///      inside `beforeSwap` costs 22 100 gas - more than a third of the entire Path A budget -
    ///      and it buys nothing, because the bond is already recoverable from the arrival record.
    ///      Zeroing `bond` here is both the refund and the replay guard.
    function claimBond(bytes32 relayHash) external returns (uint256 amount) {
        Arrival storage a = arrivals[relayHash];
        if (a.status != Status.Landed) revert IllegalStatusTransition(a.status, Status.Landed);
        if (msg.sender != a.registrant) revert NotOwner();
        amount = a.bond;
        if (amount == 0) return 0;
        a.bond = 0;
        emit BondCredited(a.registrant, amount);
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    // =======================================================================================
    // LP donation (PRD section 5.1 - 70% of premium)
    // =======================================================================================

    /// @notice Donate accrued premium to the pool's LPs. Permissionless.
    /// @dev Deliberately not in the landing hot path: `donate` needs its own delta settlement and
    ///      Path A has a 60k budget (PRD section 9). Accrue at registration, flush out of band.
    function flushDonations(PoolKey calldata key) external returns (uint256 amount0, uint256 amount1) {
        PoolId id = key.toId();
        if (poolManager.getLiquidity(id) == 0) return (0, 0);
        amount0 = pendingDonation[id][key.currency0];
        amount1 = pendingDonation[id][key.currency1];
        if (amount0 == 0 && amount1 == 0) return (0, 0);
        pendingDonation[id][key.currency0] = 0;
        pendingDonation[id][key.currency1] = 0;
        poolManager.unlock(abi.encode(key, amount0, amount1));
        emit DonationFlushed(id, amount0, amount1);
    }

    function unlockCallback(bytes calldata data) external override returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (PoolKey memory key, uint256 amount0, uint256 amount1) = abi.decode(data, (PoolKey, uint256, uint256));
        poolManager.donate(key, amount0, amount1, "");
        if (amount0 > 0) {
            poolManager.sync(key.currency0);
            IERC20Minimal(Currency.unwrap(key.currency0)).transfer(address(poolManager), amount0);
            poolManager.settle();
        }
        if (amount1 > 0) {
            poolManager.sync(key.currency1);
            IERC20Minimal(Currency.unwrap(key.currency1)).transfer(address(poolManager), amount1);
            poolManager.settle();
        }
        return "";
    }

    // =======================================================================================
    // views
    // =======================================================================================

    /// @notice PRD section 4.4 - the path a landing would take, callable by the handler before
    ///         it commits.
    function selectPath(bytes32 relayHash, uint160 spotSqrtPriceX96, uint160 fairSqrtPriceX96, uint128)
        public
        view
        returns (Path)
    {
        Arrival storage a = arrivals[relayHash];
        if (a.status != Status.Registered) return Path.Decline;
        if (emergencyDisabled) return Path.Decline;
        (,,, uint24 lpFee) = poolManager.getSlot0(a.poolId);
        uint256 lockedOut = _lockedOut(a.notional, a.lockedSqrtPriceX96, a.zeroForOne, lpFee);
        (Path p,,) = _resolve(a, _outCurrency(a), spotSqrtPriceX96, fairSqrtPriceX96, a.notional, lockedOut);
        return p;
    }

    /// @notice Full path decision including the reason. Powers the frontend dry-run.
    function selectPathDetailed(bytes32 relayHash, uint256 amountIn)
        external
        view
        returns (Path path, DeclineReason reason, uint160 spot, uint160 fair, int256 deviationBps, uint256 lockedOut)
    {
        Arrival storage a = arrivals[relayHash];
        int24 tick;
        uint24 lpFee;
        (spot, tick,, lpFee) = poolManager.getSlot0(a.poolId);
        bool fresh;
        (fair,, fresh) = _oracle[a.poolId].consultSqrtPrice(tick, uint32(block.timestamp));
        deviationBps = PriceMath.deviationBps(spot, fair);
        lockedOut = _lockedOut(amountIn, a.lockedSqrtPriceX96, a.zeroForOne, lpFee);
        if (a.status != Status.Registered) {
            return (Path.Decline, DeclineReason.None, spot, fair, deviationBps, lockedOut);
        }
        if (emergencyDisabled) return (Path.Decline, DeclineReason.HookDisabled, spot, fair, deviationBps, lockedOut);
        if (!fresh) return (Path.Decline, DeclineReason.StaleOracle, spot, fair, deviationBps, lockedOut);
        (path, reason,) = _resolve(a, _outCurrency(a), spot, fair, amountIn, lockedOut);
    }

    function getArrival(bytes32 relayHash) external view returns (Arrival memory) {
        return arrivals[relayHash];
    }

    /// @notice Everything the Mechanism Inspector needs about a pool in one call.
    function poolState(PoolId id)
        external
        view
        returns (
            uint160 spotSqrtPriceX96,
            uint160 twapSqrtPriceX96,
            uint32 twapWindow,
            bool fresh,
            uint256 sigmaWad,
            uint16 bandBps,
            uint16 thetaBps
        )
    {
        int24 tick;
        (spotSqrtPriceX96, tick,,) = poolManager.getSlot0(id);
        (twapSqrtPriceX96, twapWindow, fresh) = _oracle[id].consultSqrtPrice(tick, uint32(block.timestamp));
        sigmaWad = _oracle[id].sigmaWad();
        bandBps = poolBandBps[id] == 0 ? defaultBandBps : poolBandBps[id];
        thetaBps = PremiumMath.clampTheta(interceptThresholdBps, bandBps, MIN_THETA_BPS);
    }

    /// @notice Solvency panel source: committed exposure vs live inventory (PRD section 5.5).
    function solvency(Currency currency) external view returns (uint256 committed, uint256 held) {
        committed = committedExposure[currency];
        held = address(reserve) == address(0) ? 0 : reserve.inventory(currency);
    }

    function oracleCardinality(PoolId id) external view returns (uint16 index, uint16 cardinality) {
        return (_oracle[id].index, _oracle[id].cardinality);
    }

    /// @notice Prime ring-buffer slots so later observation writes are cheap. Permissionless.
    /// @dev Called in batches by the deploy script. See `VolEMA.grow`.
    function growBuffer(PoolId id, uint16 from, uint16 to) external returns (uint16 primed) {
        return _oracle[id].grow(from, to);
    }

    // =======================================================================================
    // admin
    // =======================================================================================

    function setOwner(address o) external onlyOwner {
        if (o == address(0)) revert ZeroAddress();
        owner = o;
    }

    function setReserve(LandfallReserve r) external onlyOwner {
        if (address(r) == address(0)) revert ZeroAddress();
        reserve = r;
    }

    function setTrustedHandler(address handler, bool trusted) external onlyOwner {
        isTrustedHandler[handler] = trusted;
    }

    /// @notice PRD section 7 attack 9 - forces every path to plain v4 behaviour.
    function emergencyDisable() external onlyOwner {
        emergencyDisabled = true;
        emit EmergencyDisabledSet(true);
    }

    function emergencyEnable() external onlyOwner {
        emergencyDisabled = false;
        emit EmergencyDisabledSet(false);
    }

    function setPoolBand(PoolId id, uint16 bps) external onlyOwner {
        poolBandBps[id] = bps;
    }

    /// @notice PRD section 13.7 - per-pool K_THETA so fee tier can calibrate the noise floor
    ///         without a migration. Stored now, calibrated post-hackathon.
    function setKTheta(PoolId id, uint16 bps) external onlyOwner {
        kThetaBps[id] = bps;
    }

    function setParams(
        uint16 _defaultBandBps,
        uint16 _interceptThresholdBps,
        bool _useVariableTheta,
        uint32 _maxWindowSeconds,
        uint256 _kWad,
        uint16 _minPremiumBps,
        uint256 _minBond,
        uint16 _premiumLpShareBps
    ) external onlyOwner {
        if (_defaultBandBps == 0) revert InvalidBand();
        if (_premiumLpShareBps > BPS) revert InvalidBand();
        defaultBandBps = _defaultBandBps;
        interceptThresholdBps = _interceptThresholdBps;
        useVariableTheta = _useVariableTheta;
        maxWindowSeconds = _maxWindowSeconds;
        kWad = _kWad;
        minPremiumBps = _minPremiumBps;
        minBond = _minBond;
        premiumLpShareBps = _premiumLpShareBps;
    }

    // =======================================================================================
    // internals
    // =======================================================================================

    /// @dev The locked quote is NET OF THE POOL'S LP FEE. A pure price conversion would make the
    ///      reserve pay the fee on every clean-pool arrival, so expected reserve P&L would be
    ///      structurally negative rather than the ~zero PRD section 4.6 claims. DECISIONS.md D-009.
    function _lockedOut(uint256 amountIn, uint160 lockedSqrtPriceX96, bool zeroForOne, uint24 lpFee)
        internal
        pure
        returns (uint256)
    {
        uint256 netIn = (amountIn * (PIPS - lpFee)) / PIPS;
        return PriceMath.quote(netIn, lockedSqrtPriceX96, zeroForOne);
    }

    /// @dev Inventory available to THIS arrival, after honouring every other active arrival's
    ///      committed band.
    ///
    ///      Read straight from the manager's ERC-6909 ledger rather than through
    ///      `reserve.inventory()`. It is the same number, one cold account access cheaper, and
    ///      the hot path is where that matters.
    function _availableFor(Currency outC, uint256 ownExposure) internal view returns (uint256) {
        uint256 held = poolManager.balanceOf(address(reserve), outC.toId());
        uint256 othersCommitted = committedExposure[outC];
        othersCommitted = othersCommitted > ownExposure ? othersCommitted - ownExposure : 0;
        return held > othersCommitted ? held - othersCommitted : 0;
    }

    function _outCurrency(Arrival storage a) internal view returns (Currency) {
        PoolKey storage k = poolKeys[a.poolId];
        return a.zeroForOne ? k.currency1 : k.currency0;
    }

    function _kThetaWad(PoolId id) internal view returns (uint256) {
        uint16 bps = kThetaBps[id];
        if (bps == 0) bps = defaultKThetaBps;
        return (uint256(bps) * WAD) / BPS;
    }

    function _tstore(bytes32 slot, uint256 value) private {
        assembly ("memory-safe") {
            tstore(slot, value)
        }
    }

    function _tload(bytes32 slot) private view returns (uint256 value) {
        assembly ("memory-safe") {
            value := tload(slot)
        }
    }

    function _clearTransient() private {
        _tstore(T_RELAY_HASH, 0);
        _tstore(T_LOCKED_OUT, 0);
        _tstore(T_AVAILABLE, 0);
    }

    receive() external payable {}
}
