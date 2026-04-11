// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {AnchorContract} from "../AnchorContract.sol";

/// @title RandomnessConsumer
/// @notice Example contract showing how to consume per-block randomness.
///
/// Pattern:
///   - The sequencer posts a fresh VRF seed for every block that needs randomness.
///   - Consumers call getBlockSeed(blockNumber) to get the seed for a specific block.
///   - Derive application-specific randomness as keccak256(seed, extraEntropy).
///
/// Security note:
///   The seed for block N is only known once the sequencer posts it (in block N).
///   A user's tx in block N uses the seed posted IN that same block by the sequencer.
///   The sequencer knows the seed before including user txs — this is the residual
///   trust assumption. Mitigated by: sequencer cannot choose a different seed
///   (VRF is deterministic), only withhold.
contract RandomnessConsumer {
    AnchorContract public immutable anchorContract;
    uint256 public constant ROLL_FEE = 0.00001 ether;

    event DiceRolled(address indexed player, uint256 blockNumber, uint256 result);

    constructor(address _anchorContract) {
        anchorContract = AnchorContract(_anchorContract);
    }

    /// @notice Get the raw randomness seed for a given block.
    /// @param blockNumber The block to get the seed for.
    function getBlockSeed(uint256 blockNumber) external view returns (bytes32) {
        return anchorContract.getBlockSeed(blockNumber);
    }

    /// @notice Roll a dice (1-6) using the randomness seed from the current block.
    /// @dev Requires ROLL_FEE to be sent. Uses msg.sender as extra entropy so two
    ///      players in the same block get different results.
    function rollDice() external payable returns (uint256 result) {
        require(msg.value == ROLL_FEE, "Wrong fee: send 0.00001 ether");
        bytes32 seed = anchorContract.getBlockSeed(block.number);
        result = (uint256(keccak256(abi.encodePacked(seed, msg.sender))) % 6) + 1;
        emit DiceRolled(msg.sender, block.number, result);
    }

    /// @notice Withdraw accumulated fees.
    function withdraw(address to) external {
        (bool ok,) = to.call{value: address(this).balance}("");
        require(ok, "withdraw failed");
    }
}
