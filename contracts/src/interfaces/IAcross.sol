// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice The destination-side callback Across invokes after a fill.
/// @dev Across requires the relayer to reproduce `message` verbatim in the fill in order to be
///      repaid, which is precisely why the destination swap is public on the origin chain before
///      it executes (PRD §2.1). This interface is the seam Landfall attaches to.
interface AcrossMessageHandler {
    function handleV3AcrossMessage(address tokenSent, uint256 amount, address relayer, bytes memory message)
        external;
}

/// @notice The subset of `SpokePool` Landfall's demo scripts touch.
interface ISpokePool {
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
    ) external payable;
}
