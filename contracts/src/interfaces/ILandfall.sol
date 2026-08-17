// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolId} from "v4-core/src/types/PoolId.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

/// @notice Which of the three paths a landing took. PRD §4.4 / §4.5.
enum Path {
    PassThrough, // A - pool executes, hook trues up within bandBps
    Intercept, //   B - pool untouched, reserve fills at the locked price
    Decline //      C - Landfall stands down, ordinary v4 swap
}

/// @notice Why a landing declined. `None` unless `path == Decline`. PRD §4.5.
/// @dev Values 0–3 are exactly the PRD enum. `StaleOracle` is appended (append-only, so the
///      first four encodings are unchanged) because a 60 s TWAP that cannot be produced is a
///      real and distinct decline cause that the PRD's four values cannot express honestly.
///      See DECISIONS.md D-011.
enum DeclineReason {
    None,
    InsufficientReserve,
    FavourablePriceMove,
    HookDisabled,
    StaleOracle
}

/// @notice Arrival status machine. PRD §6.3. Only None → Registered → Landed | Expired.
enum Status {
    None,
    Registered,
    Landed,
    Expired
}

/// @notice PRD §6.3. Deliberately no `beneficiary` field — see PRD §6.4 and DECISIONS.md D-006.
/// @dev Storage layout, 5 slots:
///      0: poolId
///      1: registrant(160) | zeroForOne(8) | bandBps(16) | status(8) | registeredAt(32) | landBy(32)
///      2: notional(128) | exposure(128)
///      3: lockedSqrtPriceX96(160) | bond(96)
///      4: premium(128) | thetaBps(16)
struct Arrival {
    PoolId poolId;
    address registrant; // who posted the bond; the ONLY thing a registrant controls
    bool zeroForOne;
    uint16 bandBps; // per-arrival storage from day one (PRD section 13.3)
    Status status;
    uint32 registeredAt;
    uint32 landBy;
    uint128 notional; // expected amountIn, input-token units
    uint128 exposure; // committed reserve exposure, OUTPUT-token units (PRD section 5.5)
    uint160 lockedSqrtPriceX96;
    uint96 bond;
    uint128 premium;
    uint16 thetaBps; // theta resolved at registration; invariant theta < bandBps
}

struct RegisterParams {
    PoolKey key;
    bool zeroForOne;
    uint128 notional;
    uint32 landBy;
}

interface ILandfallEvents {
    /// @notice PRD §4.5 — one log line per landing, carrying the entire decision.
    event PathSelected(
        bytes32 indexed relayHash,
        Path path,
        DeclineReason reason,
        uint160 lockedSqrtPriceX96,
        uint160 fairSqrtPriceX96,
        uint160 spotSqrtPriceX96,
        int256 deviationBps
    );

    event ArrivalRegistered(
        bytes32 indexed relayHash,
        PoolId indexed poolId,
        address indexed registrant,
        bool zeroForOne,
        uint128 notional,
        uint160 lockedSqrtPriceX96,
        bool lockedFromTwap,
        uint128 premium,
        uint96 bond,
        uint16 bandBps,
        uint16 thetaBps,
        uint32 landBy
    );

    event ArrivalExpired(bytes32 indexed relayHash, uint96 bondForfeited);

    /// @notice Path A true-up, signed in OUTPUT-token units. Positive = reserve paid the user.
    event TrueUp(bytes32 indexed relayHash, int256 amount, uint256 lockedOut, uint256 realisedOut, bool cappedAtBand);

    event Intercepted(bytes32 indexed relayHash, uint256 amountIn, uint256 amountOut);

    event BondCredited(address indexed registrant, uint256 amount);
    event PremiumAccrued(PoolId indexed poolId, uint256 toReserve, uint256 toLps);
    event DonationFlushed(PoolId indexed poolId, uint256 amount0, uint256 amount1);
    event EmergencyDisabledSet(bool disabled);
}

interface ILandfallErrors {
    error NotOwner();
    error NotHook();
    error AlreadyRegistered();
    error UnknownPool();
    error ZeroNotional();
    error WindowTooLong();
    error WindowInPast();
    error InsufficientBond();
    error InsufficientReserveCapacity();
    error StaleOracle();
    error IllegalStatusTransition(Status from, Status to);
    error RegistrationRateLimited();
    error ExactInputOnly();
    error NotExpiredYet();
    error ReserveNotSet();
    error ZeroAddress();
    error TransferFailed();
    error InvalidBand();
}
