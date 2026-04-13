// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {BLS2} from "bls-solidity/libraries/BLS2.sol";
import {DrandVerifierQuicknet} from "DrandVerifier/verifiers/DrandVerifierQuicknet.sol";
import {BLSVRFVerifier} from "./BLSVRFVerifier.sol";

/// @title AnchorContract
/// @notice Core contract for the per-block randomness system.
///
/// Two-layer design:
///
/// Layer 1 — drand anchor (every ~3s):
///   Sequencer fetches drand quicknet beacon and registers it onchain.
///   This gives a publicly verifiable, unpredictable input for the VRF.
///   postDrandAnchor(round, drandSig)
///
/// Layer 2 — per-block randomness 
///   Sequencer computes: proof = BLS.sign(vrfPrivKey, drandSig || blockNumber)
///                       seed  = keccak256(proof)
///   Sequencer posts:    postBlockRandomness(blockNumber, vrfProof, seed)
///   Contract verifies the proof against the active drand anchor and registered vrfPubKey.
///
/// Why this is unpredictable:
///   vrfPrivKey is secret — even though drandSig is public, nobody can compute
///   BLS.sign(vrfPrivKey, drandSig || blockNumber) without the private key.
///   Sequencer cannot grind — BLS signing is deterministic (same input = same output).
contract AnchorContract is Ownable {
    // -------------------------------------------------------------------------
    // Types
    // -------------------------------------------------------------------------

    struct DrandAnchor {
        bytes drandSig; // raw drand signature (VRF input base)
        uint256 postedAt; // block number when this anchor was posted
        bool exists;
    }

    struct BlockRandomness {
        bytes32 seed;       // keccak256(vrfProof)
        bytes vrfProof;     // BLS.sign(vrfPrivKey, drandSig || blockNumber), 96 bytes uncompressed G1
        uint64 drandRound;  // which drand round was used as VRF input base
        bool exists;
    }

    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    /// @notice The sequencer's registered BLS12-381 VRF public key (G2 point).
    BLS2.PointG2 public vrfPubKey;

    /// @notice Authorized sequencer address.
    address public sequencer;

    /// @notice Max blocks allowed between drand round timestamp and anchor posting.
    uint64 public deadlineBlocks;

    /// @notice Chain-specific blocks per second, used for timestamp → block conversion.
    uint256 public blocksPerSecond;

    /// @notice drand round → anchor data.
    mapping(uint64 => DrandAnchor) public drandAnchors;

    /// @notice Latest posted drand round.
    uint64 public latestDrandRound;

    /// @notice block number → per-block randomness seed.
    mapping(uint256 => BlockRandomness) public blockRandomness;

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event DrandAnchorPosted(uint64 indexed round, uint256 blockNumber);
    event BlockRandomnessPosted(uint256 indexed blockNumber, bytes32 seed);
    event VRFKeyRotated(BLS2.PointG2 newPubKey);
    event SequencerUpdated(address newSequencer);
    event DeadlineUpdated(uint64 newDeadlineBlocks);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error NotSequencer();
    error DrandRoundAlreadyAnchored(uint64 round);
    error DrandRoundTooOld(uint64 round, uint64 latestRound);
    error DeadlineExceeded(uint256 blockNumber, uint256 deadline);
    error DrandVerificationFailed();
    error VRFVerificationFailed();
    error NoDrandAnchor();
    error BlockAlreadyPosted(uint256 blockNumber);
    error WrongBlock(uint256 expected, uint256 actual);

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(address _sequencer, BLS2.PointG2 memory _vrfPubKey, uint64 _deadlineBlocks, uint256 _blocksPerSecond)
        Ownable(msg.sender)
    {
        sequencer = _sequencer;
        vrfPubKey = _vrfPubKey;
        deadlineBlocks = _deadlineBlocks;
        blocksPerSecond = _blocksPerSecond;
    }

    // -------------------------------------------------------------------------
    // Layer 1: drand anchor (~every 3s)
    // -------------------------------------------------------------------------

    /// @notice Post a verified drand quicknet beacon onchain.
    /// @param round The drand quicknet round number.
    /// @param drandSig The drand BLS signature (48 compressed or 96 uncompressed bytes).
    function postDrandAnchor(uint64 round, bytes calldata drandSig) external {
        if (msg.sender != sequencer) revert NotSequencer();
        if (drandAnchors[round].exists) revert DrandRoundAlreadyAnchored(round);
        if (round < latestDrandRound) revert DrandRoundTooOld(round, latestDrandRound);

        // Enforce posting deadline
        uint256 roundTimestamp = uint256(DrandVerifierQuicknet.GENESIS_TIMESTAMP)
            + uint256(round) * uint256(DrandVerifierQuicknet.PERIOD_SECONDS);
        uint256 expectedBlock = _timestampToBlock(roundTimestamp);
        if (block.number > expectedBlock + deadlineBlocks) {
            revert DeadlineExceeded(block.number, expectedBlock + deadlineBlocks);
        }

        // Verify drand signature onchain via BLS12-381 precompiles
        if (!DrandVerifierQuicknet.verify(round, drandSig)) revert DrandVerificationFailed();

        drandAnchors[round] = DrandAnchor({drandSig: drandSig, postedAt: block.number, exists: true});
        latestDrandRound = round;

        emit DrandAnchorPosted(round, block.number);
    }

    // -------------------------------------------------------------------------
    // Layer 2: per-block randomness
    // -------------------------------------------------------------------------

    /// @notice Post per-block randomness for the current block.
    /// @dev Must be called in the same block it targets (block.number == blockNumber).
    ///      Uses the latest drand anchor as the VRF input base.
    /// @param blockNumber The block number this randomness is for (must equal block.number).
    /// @param vrfProof The VRF proof: BLS.sign(vrfPrivKey, drandSig || blockNumber), 96 bytes uncompressed G1.
    /// @param seed keccak256(vrfProof).
    function postBlockRandomness(uint256 blockNumber, bytes calldata vrfProof, bytes32 seed) external {
        if (msg.sender != sequencer) revert NotSequencer();
        if (blockNumber > block.number) revert WrongBlock(block.number, blockNumber);
        if (blockRandomness[blockNumber].exists) revert BlockAlreadyPosted(blockNumber);

        // Must have a drand anchor to use as VRF input
        if (latestDrandRound == 0 || !drandAnchors[latestDrandRound].exists) revert NoDrandAnchor();

        bytes memory drandSig = drandAnchors[latestDrandRound].drandSig;

        // Verify VRF proof: proof = BLS.sign(vrfPrivKey, drandSig || blockNumber)
        if (!BLSVRFVerifier.verify(vrfPubKey, drandSig, blockNumber, vrfProof, seed)) {
            revert VRFVerificationFailed();
        }

        blockRandomness[blockNumber] = BlockRandomness({seed: seed, vrfProof: vrfProof, drandRound: latestDrandRound, exists: true});

        emit BlockRandomnessPosted(blockNumber, seed);
    }

    // -------------------------------------------------------------------------
    // Read
    // -------------------------------------------------------------------------

    /// @notice Get the randomness seed for a specific block.
    /// @param blockNumber The block number to query.
    /// @return seed The randomness seed for that block.
    function getBlockSeed(uint256 blockNumber) external view returns (bytes32 seed) {
        BlockRandomness storage br = blockRandomness[blockNumber];
        require(br.exists, "No randomness posted for this block");
        return br.seed;
    }

    /// @notice Verify a drand signature (public utility — anyone can call).
    function verifyDrand(uint64 round, bytes calldata drandSig) external view returns (bool) {
        return DrandVerifierQuicknet.verify(round, drandSig);
    }

    /// @notice Verify a VRF proof against the registered pubkey (public utility — anyone can call).
    /// @param drandSig The drand signature used as VRF input base.
    /// @param blockNumber The block number used as VRF input.
    /// @param vrfProof The VRF proof (96 bytes uncompressed G1).
    /// @param seed The claimed seed (keccak256 of proof).
    function verifyVRF(bytes calldata drandSig, uint256 blockNumber, bytes calldata vrfProof, bytes32 seed)
        external
        view 
        returns (bool)
    {
        return BLSVRFVerifier.verify(vrfPubKey, drandSig, blockNumber, vrfProof, seed);
    }

    // -------------------------------------------------------------------------
    // Admin
    // -------------------------------------------------------------------------

    /// @notice Rotate the sequencer VRF public key.
    function rotateVRFKey(BLS2.PointG2 calldata newPubKey) external onlyOwner {
        vrfPubKey = newPubKey;
        emit VRFKeyRotated(newPubKey);
    }

    /// @notice Update the authorized sequencer address.
    function setSequencer(address newSequencer) external onlyOwner {
        sequencer = newSequencer;
        emit SequencerUpdated(newSequencer);
    }

    /// @notice Update the drand anchor posting deadline.
    function setDeadlineBlocks(uint64 newDeadline) external onlyOwner {
        deadlineBlocks = newDeadline;
        emit DeadlineUpdated(newDeadline);
    }

    // -------------------------------------------------------------------------
    // Internal
    // -------------------------------------------------------------------------

    /// @dev Approximate conversion from Unix timestamp to block number.
    ///      On fast chains (~1ms blocks) this is approximate — set deadlineBlocks generously.
    function _timestampToBlock(uint256 timestamp) internal view returns (uint256) {
        if (timestamp >= block.timestamp) return block.number;
        uint256 secondsAgo = block.timestamp - timestamp;
        uint256 blocksAgo = secondsAgo * blocksPerSecond;
        if (blocksAgo >= block.number) return 0;
        return block.number - blocksAgo;
    }
}
