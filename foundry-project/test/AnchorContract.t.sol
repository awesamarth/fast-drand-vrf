// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {Test} from "forge-std/Test.sol";
import {AnchorContract} from "../src/AnchorContract.sol";
import {BLS2} from "bls-solidity/libraries/BLS2.sol";

/// @notice Tests for AnchorContract.
/// Real drand quicknet vectors (round 20791007).
/// Real VRF vectors generated via backend/test-scripts/genvectors.ts with fixed test SK.
contract AnchorContractTest is Test {
    AnchorContract anchor;

    address owner = address(this);
    address sequencer = address(0xBEEF);
    address stranger = address(0xDEAD);

    // -------------------------------------------------------------------------
    // Real drand quicknet vectors (round 20791007)
    // -------------------------------------------------------------------------

    uint64 constant DRAND_ROUND = 20791007;

    bytes constant DRAND_SIG_UNCOMPRESSED =
        hex"0d2c8bbc37170dbacc5e280a21d4e195cff5f32a19fd6a58633fa4e4670478b5fb39bc13dd8f8c4372c5a76191198ac50823ff37364b4060af65c7ec4dde05a428e4a444713680d95c34a4b109f112af1792643c742b75d85940c4bdcfdfbfa1";

    bytes constant DRAND_SIG_COMPRESSED =
        hex"8d2c8bbc37170dbacc5e280a21d4e195cff5f32a19fd6a58633fa4e4670478b5fb39bc13dd8f8c4372c5a76191198ac5";

    uint64 constant DRAND_ROUND_TWO = 20905307;
    bytes constant DRAND_SIG_TWO_UNCOMPRESSED =
        hex"0a60486975062d9f06633c284cf1a7b46fb343f56f329f180530ca40a9e86320244f4fbfc37ae866cf25ef499665a31f08c61b5471ed86344d6b347d1b0e1a4146877a57c28507448678d8249521d91be74cd5a44fb6fce5f869b235e085ebe6";

    // -------------------------------------------------------------------------
    // Real VRF vectors (generated with genvectors.ts, fixed test SK)
    // VRF input: DRAND_SIG_UNCOMPRESSED || blockNumber
    // -------------------------------------------------------------------------

    BLS2.PointG2 testVrfPubKey = BLS2.PointG2({
        x1_hi: 0x06c7468834785e7b83fcf140ddf26c34,
        x1_lo: 0x8a16adcf0b3bc1fe5aa2daf7d32175257a8b83335486532f36786f271360e059,
        x0_hi: 0x0460179e06b1d17c1bc0dc9dbc27b107,
        x0_lo: 0xa52c9907e88e6856892cade7ce1ff7a09ec4caf0ea6c9f39a8c7057c5ba56695,
        y1_hi: 0x15a0a1bae250e8cc64d7e3c5bcd4c9eb,
        y1_lo: 0x47d6c489a24816df4ac52886964035e892ea63c8b4eec405f93cf1d325dc0786,
        y0_hi: 0x191379c0c4a561348798f7598ee8a935,
        y0_lo: 0xecad1f19ca837f1ad79218cf15098b93ebd5f167ed3a7ed622b73d7d83f3682a
    });

    bytes constant PROOF_BLOCK_100 =
        hex"14fbcc818d6e72ec2d9e8583331857dd43eaa03121ed34e77a96af0bd604fffde86a27405875cedf56e98949c109d1f509558eb1c6838d268da087aceeb18611a46c30f71def0b91419e7c85788868d84065199f1bfae56141c66a4a292bbc01";
    bytes32 constant SEED_BLOCK_100 = 0xbde708aebdd1479656c4842ca3b2e24d7d7f5328a838b0d83fa9a9146d4e40aa;

    bytes constant PROOF_BLOCK_999 =
        hex"0816d4488c1ab5467bfa86e9af42e98c8d84c81697094ebaba1dd52996f9d1e4a3a972e9c3b6b501cdbf8299a29b11940f0db9c5163ecb25cea48b075ac12f3ace89c60885b9ac10be6bb4c30b5deb1eebd67fa20d68a924fe52e2dd9c525eff";
    bytes32 constant SEED_BLOCK_999 = 0x0fed27503c1a04ef0764c448fc9964ecf15da5dbc474f5b9255fa3ae4f08f6b3;

    // -------------------------------------------------------------------------
    // Setup & helpers
    // -------------------------------------------------------------------------

    function setUp() public {
        anchor = new AnchorContract(sequencer, testVrfPubKey, 1_000_000, 1000);
    }

    function _postDrandAnchor(uint64 round, bytes memory sig) internal {
        uint256 roundTs = 1692803367 + uint256(round) * 3;
        vm.warp(roundTs + 1);
        vm.roll(100_000);
        vm.prank(sequencer);
        anchor.postDrandAnchor(round, sig);
    }

    function _postBlockRandomness(uint256 blockNum, bytes memory proof, bytes32 seed) internal {
        vm.roll(blockNum);
        vm.prank(sequencer);
        anchor.postBlockRandomness(blockNum, proof, seed);
    }

    // -------------------------------------------------------------------------
    // Construction
    // -------------------------------------------------------------------------

    function test_constructor_setsState() public view {
        assertEq(anchor.sequencer(), sequencer);
        assertEq(anchor.deadlineBlocks(), 1_000_000);
        assertEq(anchor.owner(), owner);
    }

    // -------------------------------------------------------------------------
    // postDrandAnchor
    // -------------------------------------------------------------------------

    function test_postDrandAnchor_revertsIfNotSequencer() public {
        uint256 roundTs = 1692803367 + uint256(DRAND_ROUND) * 3;
        vm.warp(roundTs + 1);
        vm.prank(stranger);
        vm.expectRevert(AnchorContract.NotSequencer.selector);
        anchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
    }

    function test_postDrandAnchor_revertsOnDuplicateRound() public {
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        vm.prank(sequencer);
        vm.expectRevert(abi.encodeWithSelector(AnchorContract.DrandRoundAlreadyAnchored.selector, DRAND_ROUND));
        anchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
    }

    function test_postDrandAnchor_revertsOnOldRound() public {
        _postDrandAnchor(DRAND_ROUND_TWO, DRAND_SIG_TWO_UNCOMPRESSED);
        uint256 roundTs = 1692803367 + uint256(DRAND_ROUND) * 3;
        vm.warp(roundTs + 1);
        vm.prank(sequencer);
        vm.expectRevert(
            abi.encodeWithSelector(AnchorContract.DrandRoundTooOld.selector, DRAND_ROUND, DRAND_ROUND_TWO)
        );
        anchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
    }

    function test_postDrandAnchor_acceptsCompressedAndUncompressedSig() public {
        // Both compressed and uncompressed forms of the same sig should be accepted
        assertTrue(anchor.verifyDrand(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED));
        assertTrue(anchor.verifyDrand(DRAND_ROUND, DRAND_SIG_COMPRESSED));

        // Post with uncompressed — should work
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        assertEq(anchor.latestDrandRound(), DRAND_ROUND);
    }

    function test_postDrandAnchor_revertsOnInvalidSig() public {
        uint256 roundTs = 1692803367 + uint256(DRAND_ROUND) * 3;
        vm.warp(roundTs + 1);
        vm.roll(100_000);
        vm.prank(sequencer);
        vm.expectRevert(AnchorContract.DrandVerificationFailed.selector);
        anchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_TWO_UNCOMPRESSED);
    }

    function test_postDrandAnchor_revertsOnWrongRoundForSig() public {
        uint256 roundTs = 1692803367 + uint256(DRAND_ROUND + 1) * 3;
        vm.warp(roundTs + 1);
        vm.roll(100_000);
        vm.prank(sequencer);
        vm.expectRevert(AnchorContract.DrandVerificationFailed.selector);
        anchor.postDrandAnchor(DRAND_ROUND + 1, DRAND_SIG_UNCOMPRESSED);
    }

    function test_postDrandAnchor_revertsIfDeadlineExceeded() public {
        AnchorContract strictAnchor = new AnchorContract(sequencer, testVrfPubKey, 0, 1000);
        uint256 roundTs = 1692803367 + uint256(DRAND_ROUND) * 3;
        vm.warp(roundTs + 2);
        vm.roll(200_000);
        vm.prank(sequencer);
        vm.expectRevert();
        strictAnchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
    }

    function test_postDrandAnchor_passesWithinNormalDeadline() public {
        AnchorContract normalAnchor = new AnchorContract(sequencer, testVrfPubKey, 500_000, 1000);
        uint256 roundTs = 1692803367 + uint256(DRAND_ROUND) * 3;
        vm.warp(roundTs + 1);
        vm.roll(100_000);
        vm.prank(sequencer);
        normalAnchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        assertEq(normalAnchor.latestDrandRound(), DRAND_ROUND);
    }

    // -------------------------------------------------------------------------
    // postBlockRandomness
    // -------------------------------------------------------------------------

    function test_postBlockRandomness_revertsIfNotSequencer() public {
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        vm.roll(100);
        vm.prank(stranger);
        vm.expectRevert(AnchorContract.NotSequencer.selector);
        anchor.postBlockRandomness(100, PROOF_BLOCK_100, SEED_BLOCK_100);
    }

    function test_postBlockRandomness_revertsIfNoDrandAnchor() public {
        vm.roll(100);
        vm.prank(sequencer);
        vm.expectRevert(AnchorContract.NoDrandAnchor.selector);
        anchor.postBlockRandomness(100, PROOF_BLOCK_100, SEED_BLOCK_100);
    }

    function test_postBlockRandomness_revertsIfWrongBlock() public {
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        vm.roll(100);
        vm.prank(sequencer);
        vm.expectRevert();
        anchor.postBlockRandomness(101, PROOF_BLOCK_100, SEED_BLOCK_100);
    }

    function test_postBlockRandomness_revertsIfAlreadyPosted() public {
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        _postBlockRandomness(100, PROOF_BLOCK_100, SEED_BLOCK_100);
        vm.roll(100);
        vm.prank(sequencer);
        vm.expectRevert(abi.encodeWithSelector(AnchorContract.BlockAlreadyPosted.selector, 100));
        anchor.postBlockRandomness(100, PROOF_BLOCK_100, SEED_BLOCK_100);
    }

    function test_postBlockRandomness_acceptsValidProof() public {
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        _postBlockRandomness(100, PROOF_BLOCK_100, SEED_BLOCK_100);
        assertEq(anchor.getBlockSeed(100), SEED_BLOCK_100);
    }

    function test_postBlockRandomness_differentBlocksDifferentSeeds() public {
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        _postBlockRandomness(100, PROOF_BLOCK_100, SEED_BLOCK_100);
        _postBlockRandomness(999, PROOF_BLOCK_999, SEED_BLOCK_999);
        assertNotEq(anchor.getBlockSeed(100), anchor.getBlockSeed(999));
    }

    function test_postBlockRandomness_revertsOnWrongSeed() public {
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        vm.roll(100);
        vm.prank(sequencer);
        vm.expectRevert(AnchorContract.VRFVerificationFailed.selector);
        anchor.postBlockRandomness(100, PROOF_BLOCK_100, bytes32(uint256(SEED_BLOCK_100) ^ 1));
    }

    function test_postBlockRandomness_revertsOnWrongProof() public {
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        vm.roll(100);
        vm.prank(sequencer);
        vm.expectRevert(AnchorContract.VRFVerificationFailed.selector);
        anchor.postBlockRandomness(100, PROOF_BLOCK_999, keccak256(PROOF_BLOCK_999));
    }

    function testFuzz_postBlockRandomness_revertsOnRandomProof(bytes memory randomProof) public {
        vm.assume(randomProof.length != 96 || keccak256(randomProof) != SEED_BLOCK_100);
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        vm.roll(100);
        vm.prank(sequencer);
        vm.expectRevert();
        anchor.postBlockRandomness(100, randomProof, keccak256(randomProof));
    }

    function testFuzz_postBlockRandomness_revertsOnRandomSeed(bytes32 randomSeed) public {
        vm.assume(randomSeed != SEED_BLOCK_100);
        _postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        vm.roll(100);
        vm.prank(sequencer);
        vm.expectRevert(AnchorContract.VRFVerificationFailed.selector);
        anchor.postBlockRandomness(100, PROOF_BLOCK_100, randomSeed);
    }

    // -------------------------------------------------------------------------
    // getBlockSeed
    // -------------------------------------------------------------------------

    function test_getBlockSeed_revertsIfNotPosted() public {
        vm.expectRevert("No randomness posted for this block");
        anchor.getBlockSeed(42);
    }

    // -------------------------------------------------------------------------
    // verifyDrand & verifyVRF (public utilities)
    // -------------------------------------------------------------------------

    function test_verifyDrand_returnsTrueForValidSig() public view {
        assertTrue(anchor.verifyDrand(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED));
        assertTrue(anchor.verifyDrand(DRAND_ROUND, DRAND_SIG_COMPRESSED));
    }

    function test_verifyDrand_returnsFalseForInvalidInput() public view {
        assertFalse(anchor.verifyDrand(DRAND_ROUND + 1, DRAND_SIG_UNCOMPRESSED));
        assertFalse(anchor.verifyDrand(DRAND_ROUND, DRAND_SIG_TWO_UNCOMPRESSED));
    }

    function test_verifyVRF_returnsTrueForValidProof() public view {
        assertTrue(anchor.verifyVRF(DRAND_SIG_UNCOMPRESSED, 100, PROOF_BLOCK_100, SEED_BLOCK_100));
    }

    function test_verifyVRF_returnsFalseForInvalidInput() public view {
        assertFalse(anchor.verifyVRF(DRAND_SIG_UNCOMPRESSED, 100, PROOF_BLOCK_100, bytes32(0)));
        assertFalse(anchor.verifyVRF(DRAND_SIG_UNCOMPRESSED, 101, PROOF_BLOCK_100, SEED_BLOCK_100));
        assertFalse(anchor.verifyVRF(DRAND_SIG_UNCOMPRESSED, 100, PROOF_BLOCK_999, keccak256(PROOF_BLOCK_999)));
    }

    // -------------------------------------------------------------------------
    // Admin
    // -------------------------------------------------------------------------

    function test_rotateVRFKey_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        anchor.rotateVRFKey(testVrfPubKey);
    }

    function test_rotateVRFKey_invalidatesOldProofs() public {
        BLS2.PointG2 memory newKey = testVrfPubKey;
        newKey.x1_hi = 0x1111111111111111111111111111111;
        anchor.rotateVRFKey(newKey);
        assertFalse(anchor.verifyVRF(DRAND_SIG_UNCOMPRESSED, 100, PROOF_BLOCK_100, SEED_BLOCK_100));
    }

    function test_setSequencer_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        anchor.setSequencer(stranger);
    }

    function test_setSequencer_newCanPostOldCannot() public {
        anchor.setSequencer(stranger);
        uint256 roundTs = 1692803367 + uint256(DRAND_ROUND) * 3;
        vm.warp(roundTs + 1);
        vm.roll(100_000);

        vm.prank(sequencer);
        vm.expectRevert(AnchorContract.NotSequencer.selector);
        anchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);

        vm.prank(stranger);
        anchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
        assertEq(anchor.latestDrandRound(), DRAND_ROUND);
    }

    function test_setDeadlineBlocks_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        anchor.setDeadlineBlocks(999);
    }
}
