// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {CallbackConsumer} from "./CallbackConsumer.sol";

/// @title ExampleCallback
/// @notice Example dice game using next-block randomness via callback pattern.
///
/// User calls rollDice() in block N.
/// Sequencer fulfills in block N+1 with seed[N+1].
/// Result is emitted — frontend listens for DiceResult event.
contract ExampleCallback is CallbackConsumer {
    mapping(uint256 => uint256) public results; // requestId → dice result (1-6)

    event DiceResult(uint256 indexed requestId, address indexed player, uint256 result);

    constructor(address _anchorContract, address _sequencer)
        CallbackConsumer(_anchorContract, _sequencer)
    {}

    /// @notice Request a dice roll. Result delivered next block via callback.
    /// @return requestId Use this to look up your result after fulfillment.
    function rollDice() external returns (uint256 requestId) {
        requestId = requestRandomness();
    }

    /// @dev Called by CallbackConsumer when sequencer fulfills the request.
    function _onFulfill(uint256 requestId, address requester, bytes32 randomness) internal override {
        uint256 result = (uint256(randomness) % 6) + 1;
        results[requestId] = result;
        emit DiceResult(requestId, requester, result);
    }
}
