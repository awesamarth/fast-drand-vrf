// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {BLS2} from "bls-solidity/libraries/BLS2.sol";

/// @title BLSVRFVerifier
/// @notice Verifies BLS12-381 VRF proofs from the sequencer.
/// @dev The VRF construction is a simple BLS signature:
///      proof = vrfPrivKey * H(input)
///      Verification: e(proof, G2_gen) == e(H(input), vrfPubKey)
///
///      Per-block VRF input: abi.encodePacked(drandSig, blockNumber)
///      This means each block gets a fresh, unpredictable seed — even if the
///      drand signature is public, blockNumber makes each input unique and
///      vrfPrivKey keeps the output unpredictable until the sequencer posts it.
library BLSVRFVerifier {
    /// @dev Domain separation tag for the sequencer VRF (distinct from drand's DST).
    string internal constant VRF_DST = "VRF_BLS12381G1_XMD:SHA-256_SSWU_RO_NUL_FAST_DRAND";

    /// @notice Verifies a BLS VRF proof for a specific block.
    /// @param vrfPubKey The sequencer's registered BLS12-381 public key (G2 point).
    /// @param drandSig The drand signature for the current anchor round (VRF input component).
    /// @param blockNumber The block number (VRF input component).
    /// @param proof The VRF proof (G1 point encoded as 96 uncompressed bytes).
    /// @param seed The claimed seed — must equal keccak256(proof).
    /// @return True if proof is valid and seed matches.
    function verify(
        BLS2.PointG2 memory vrfPubKey,
        bytes memory drandSig,
        uint256 blockNumber,
        bytes memory proof,
        bytes32 seed
    ) internal view returns (bool) {
        // Seed must be keccak256 of the proof bytes
        if (keccak256(proof) != seed) return false;

        // Proof must be an uncompressed G1 point (96 bytes)
        if (proof.length != 96) return false;

        BLS2.PointG1 memory proofPoint = BLS2.g1Unmarshal(proof);

        // VRF input: drandSig || blockNumber
        bytes memory input = abi.encodePacked(drandSig, blockNumber);

        // H(input) — hash the VRF input to a G1 point
        BLS2.PointG1 memory messagePoint = BLS2.hashToPoint(bytes(VRF_DST), input);

        // Pairing check: e(proof, G2_gen) == e(H(input), vrfPubKey)
        (bool pairingSuccess, bool callSuccess) = BLS2.verifySingle(proofPoint, vrfPubKey, messagePoint);
        return pairingSuccess && callSuccess;
    }

    /// @notice Derives the seed from a proof.
    /// @param proof The VRF proof bytes (96 bytes uncompressed G1).
    /// @return keccak256(proof)
    function deriveSeed(bytes memory proof) internal pure returns (bytes32) {
        return keccak256(proof);
    }
}
