// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20Minimal} from "v4-core/src/interfaces/external/IERC20Minimal.sol";
import {AcrossMessageHandler} from "../../src/interfaces/IAcross.sol";

/// @title MockSpokePool
/// @notice A faithful stand-in for the two Across behaviours Landfall depends on: the origin
///         deposit publishes the destination message, and the destination fill must reproduce
///         that message verbatim before the handler is invoked.
/// @dev This is NOT a general Across mock. It exists to prove one property from PRD §2.1 —
///      that the destination swap is public on the origin chain before it executes — and to
///      drive the handler on a chain where the real `SpokePool` is not deployed. Fork tests in
///      `test/fork` run the same flow against the live testnet `SpokePool`; see DECISIONS.md D-002.
contract MockSpokePool {
    error MessageMismatch();
    error AlreadyFilled();

    event V3FundsDeposited(
        address indexed inputToken,
        address indexed outputToken,
        uint256 inputAmount,
        uint256 outputAmount,
        uint256 indexed destinationChainId,
        uint32 depositId,
        uint32 quoteTimestamp,
        uint32 fillDeadline,
        uint32 exclusivityDeadline,
        address depositor,
        address recipient,
        address exclusiveRelayer,
        bytes message
    );

    event FilledV3Relay(bytes32 indexed relayHash, address indexed relayer, address recipient, uint256 outputAmount);

    /// @notice relayHash → the message committed at deposit time. The relayer cannot deviate.
    mapping(bytes32 => bytes32) public committedMessageHash;
    mapping(bytes32 => bool) public filled;

    uint32 public depositCount;

    /// @notice Origin leg. Publishes the message that the attacker reads (PRD §2.1).
    function depositV3(
        address depositor,
        address recipient,
        address inputToken,
        address outputToken,
        uint256 inputAmount,
        uint256 outputAmount,
        uint256 destinationChainId,
        address exclusiveRelayer,
        uint32 quoteTimestamp,
        uint32 fillDeadline,
        uint32 exclusivityDeadline,
        bytes calldata message
    ) external returns (bytes32 relayHash) {
        uint32 id = depositCount++;
        relayHash = keccak256(abi.encode(depositor, recipient, inputToken, inputAmount, destinationChainId, id));
        committedMessageHash[relayHash] = keccak256(message);
        emit V3FundsDeposited(
            inputToken,
            outputToken,
            inputAmount,
            outputAmount,
            destinationChainId,
            id,
            quoteTimestamp,
            fillDeadline,
            exclusivityDeadline,
            depositor,
            recipient,
            exclusiveRelayer,
            message
        );
    }

    /// @notice Destination leg. Reverts unless the relayer reproduces the committed message.
    function fillRelay(bytes32 relayHash, address handler, address outputToken, uint256 outputAmount, bytes calldata message)
        external
    {
        if (filled[relayHash]) revert AlreadyFilled();
        if (committedMessageHash[relayHash] != bytes32(0) && committedMessageHash[relayHash] != keccak256(message)) {
            revert MessageMismatch();
        }
        filled[relayHash] = true;

        // The relayer fronts the output token to the handler, exactly as Across does.
        IERC20Minimal(outputToken).transferFrom(msg.sender, handler, outputAmount);
        AcrossMessageHandler(handler).handleV3AcrossMessage(outputToken, outputAmount, msg.sender, message);

        emit FilledV3Relay(relayHash, msg.sender, handler, outputAmount);
    }
}
