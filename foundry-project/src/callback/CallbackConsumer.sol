// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {AnchorContract} from "../AnchorContract.sol";

/// @title CallbackConsumer
/// @notice Base contract for next-block randomness with sequencer callback.
///
/// Flow:
///   Block N:   User calls requestRandomness() → emits RandomnessRequested(requestId, blockN)
///   Block N+1: Sequencer calls fulfillRandomness(requestId)
///              → reads seed from AnchorContract for block N+1
///              → calls _onFulfill(requestId, randomness) hook
///              → emits RandomnessFulfilled(requestId, randomness)
///
/// Why revert attacks don't work:
///   User committed in block N. Seed for N+1 didn't exist yet.
///   By the time seed is known (block N+1), commitment is locked.
///
/// Usage: inherit this contract and override _onFulfill().
abstract contract CallbackConsumer {
    AnchorContract public immutable anchorContract;
    address public immutable sequencer;

    struct Request {
        address requester;
        uint256 commitBlock; // block in which request was made
        bool fulfilled;
    }

    mapping(uint256 => Request) public requests;
    uint256 public nextRequestId;

    event RandomnessRequested(uint256 indexed requestId, address indexed requester, uint256 commitBlock);
    event RandomnessFulfilled(uint256 indexed requestId, address indexed requester, bytes32 randomness);

    error NotSequencer();
    error RequestNotFound(uint256 requestId);
    error AlreadyFulfilled(uint256 requestId);
    error SeedNotYetPosted(uint256 blockNumber);

    constructor(address _anchorContract, address _sequencer) {
        anchorContract = AnchorContract(_anchorContract);
        sequencer = _sequencer;
    }

    /// @notice Request randomness. Sequencer will fulfill in the next block.
    /// @return requestId The ID of this request.
    function requestRandomness() public returns (uint256 requestId) {
        requestId = nextRequestId++;
        requests[requestId] = Request({
            requester: msg.sender,
            commitBlock: block.number,
            fulfilled: false
        });
        emit RandomnessRequested(requestId, msg.sender, block.number);
    }

    /// @notice Called by sequencer in block N+1 to fulfill a pending request.
    /// @param requestId The request to fulfill.
    function fulfillRandomness(uint256 requestId) external {
        if (msg.sender != sequencer) revert NotSequencer();

        Request storage req = requests[requestId];
        if (req.requester == address(0)) revert RequestNotFound(requestId);
        if (req.fulfilled) revert AlreadyFulfilled(requestId);

        // Seed for commitBlock+1 must already be posted by sequencer
        // (sequencer posts postBlockRandomness before calling this)
        uint256 seedBlock = req.commitBlock + 1;
        bytes32 seed = anchorContract.getBlockSeed(seedBlock); // reverts if not posted

        req.fulfilled = true;

        bytes32 randomness = keccak256(abi.encodePacked(seed, requestId, req.requester));

        emit RandomnessFulfilled(requestId, req.requester, randomness);

        _onFulfill(requestId, req.requester, randomness);
    }

    /// @notice Override this in your contract to handle the fulfilled randomness.
    /// @param requestId The fulfilled request ID.
    /// @param requester The address that made the request.
    /// @param randomness The derived random value.
    function _onFulfill(uint256 requestId, address requester, bytes32 randomness) internal virtual;
}
