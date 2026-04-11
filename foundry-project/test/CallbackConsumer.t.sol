// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {Test} from "forge-std/Test.sol";
import {AnchorContract} from "../src/AnchorContract.sol";
import {CallbackConsumer} from "../src/callback/CallbackConsumer.sol";
import {ExampleCallback} from "../src/callback/ExampleCallback.sol";
import {BLS2} from "bls-solidity/libraries/BLS2.sol";

/// @notice Tests for CallbackConsumer and ExampleCallback.
/// Real drand quicknet vectors (round 20791007).
/// Real VRF vectors generated via backend/test-scripts/genvectors.ts and gen101.ts.
contract CallbackConsumerTest is Test {
    AnchorContract anchor;
    ExampleCallback game;

    address sequencer = address(0xBEEF);
    address stranger = address(0xDEAD);
    address user = address(0xCAFE);

    // -------------------------------------------------------------------------
    // Real drand quicknet vectors (round 20791007)
    // -------------------------------------------------------------------------

    uint64 constant DRAND_ROUND = 20791007;
    bytes constant DRAND_SIG_UNCOMPRESSED =
        hex"0d2c8bbc37170dbacc5e280a21d4e195cff5f32a19fd6a58633fa4e4670478b5fb39bc13dd8f8c4372c5a76191198ac50823ff37364b4060af65c7ec4dde05a428e4a444713680d95c34a4b109f112af1792643c742b75d85940c4bdcfdfbfa1";

    // -------------------------------------------------------------------------
    // Real VRF vectors (fixed test SK, same as AnchorContract.t.sol)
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

    // block 100 — used as commit block
    bytes constant PROOF_BLOCK_100 =
        hex"14fbcc818d6e72ec2d9e8583331857dd43eaa03121ed34e77a96af0bd604fffde86a27405875cedf56e98949c109d1f509558eb1c6838d268da087aceeb18611a46c30f71def0b91419e7c85788868d84065199f1bfae56141c66a4a292bbc01";
    bytes32 constant SEED_BLOCK_100 = 0xbde708aebdd1479656c4842ca3b2e24d7d7f5328a838b0d83fa9a9146d4e40aa;

    // block 101 — used as seed block when user commits at block 100
    bytes constant PROOF_BLOCK_101 =
        hex"0265460d54442d61150dcfac9ea382d6e4f1c2d76b2d1783c78248cf49c8de7edeb6f8c508cbe843590330af2c75d1c00626d1e05b991941c70c5413bcce67d7a68bf8d72a0bfeae38e97981f633065e9d420a26092e0dc38309704a87913883";
    bytes32 constant SEED_BLOCK_101 = 0x93faac5e12de1b2c9d0b84c0f476079ab6d4ad9610dcadda0ad4447b3bc5ad82;

    // block 102 — used for two-request test
    bytes constant PROOF_BLOCK_102 =
        hex"06ad0cd811cef609c9a7da239d12d838c7563d3b50a6487d6337f30fbbc874e8073dd69b60bffd7763cc9ce7ca9be920004500fb4afc5b8bb45cc509b0ff1effd274d060a9a28d9ed6520af07915a2df9dc4d97044e07c020c1cc1444cf8c124";
    bytes32 constant SEED_BLOCK_102 = 0x1075c1da3f0c83244566794423d7283fb833371acb75800f4f9a5d12125b81cb;

    // -------------------------------------------------------------------------
    // Setup & helpers
    // -------------------------------------------------------------------------

    function setUp() public {
        anchor = new AnchorContract(sequencer, testVrfPubKey, 1_000_000, 1000);
        game = new ExampleCallback(address(anchor), sequencer);
    }

    function _postDrandAnchor() internal {
        uint256 roundTs = 1692803367 + uint256(DRAND_ROUND) * 3;
        vm.warp(roundTs + 1);
        vm.roll(100_000);
        vm.prank(sequencer);
        anchor.postDrandAnchor(DRAND_ROUND, DRAND_SIG_UNCOMPRESSED);
    }

    function _postBlockRandomness(uint256 blockNum, bytes memory proof, bytes32 seed) internal {
        vm.roll(blockNum);
        vm.prank(sequencer);
        anchor.postBlockRandomness(blockNum, proof, seed);
    }

    // -------------------------------------------------------------------------
    // requestRandomness
    // -------------------------------------------------------------------------

    function test_requestRandomness_storesRequest() public {
        vm.roll(100);
        vm.prank(user);
        uint256 requestId = game.rollDice();

        (address requester, uint256 commitBlock, bool fulfilled) = game.requests(requestId);
        assertEq(requester, user);
        assertEq(commitBlock, 100);
        assertFalse(fulfilled);
    }

    function test_requestRandomness_emitsEvent() public {
        vm.roll(100);
        vm.expectEmit(true, true, false, true);
        emit CallbackConsumer.RandomnessRequested(0, user, 100);
        vm.prank(user);
        game.rollDice();
    }

    function test_requestRandomness_incrementsRequestId() public {
        vm.roll(100);
        vm.prank(user);
        uint256 id1 = game.rollDice();
        vm.prank(user);
        uint256 id2 = game.rollDice();
        assertEq(id2, id1 + 1);
    }

    // -------------------------------------------------------------------------
    // fulfillRandomness — access control & guards
    // -------------------------------------------------------------------------

    function test_fulfillRandomness_revertsIfNotSequencer() public {
        _postDrandAnchor();
        vm.roll(100);
        vm.prank(user);
        game.rollDice();

        _postBlockRandomness(101, PROOF_BLOCK_101, SEED_BLOCK_101);

        vm.prank(stranger);
        vm.expectRevert(CallbackConsumer.NotSequencer.selector);
        game.fulfillRandomness(0);
    }

    function test_fulfillRandomness_revertsIfRequestNotFound() public {
        _postDrandAnchor();
        _postBlockRandomness(101, PROOF_BLOCK_101, SEED_BLOCK_101);

        vm.roll(101);
        vm.prank(sequencer);
        vm.expectRevert(abi.encodeWithSelector(CallbackConsumer.RequestNotFound.selector, 99));
        game.fulfillRandomness(99);
    }

    function test_fulfillRandomness_revertsIfSeedNotPosted() public {
        _postDrandAnchor();

        vm.roll(100);
        vm.prank(user);
        game.rollDice(); // requestId = 0, commitBlock = 100

        // seed for block 101 not posted yet
        vm.roll(101);
        vm.prank(sequencer);
        vm.expectRevert("No randomness posted for this block");
        game.fulfillRandomness(0);
    }

    function test_fulfillRandomness_revertsIfAlreadyFulfilled() public {
        _postDrandAnchor();

        vm.roll(100);
        vm.prank(user);
        game.rollDice();

        _postBlockRandomness(101, PROOF_BLOCK_101, SEED_BLOCK_101);

        vm.roll(101);
        vm.prank(sequencer);
        game.fulfillRandomness(0);

        vm.prank(sequencer);
        vm.expectRevert(abi.encodeWithSelector(CallbackConsumer.AlreadyFulfilled.selector, 0));
        game.fulfillRandomness(0);
    }

    // -------------------------------------------------------------------------
    // fulfillRandomness — correctness
    // -------------------------------------------------------------------------

    function test_fulfillRandomness_setsResultAndEmitsEvent() public {
        _postDrandAnchor();

        vm.roll(100);
        vm.prank(user);
        game.rollDice(); // requestId = 0, commitBlock = 100

        _postBlockRandomness(101, PROOF_BLOCK_101, SEED_BLOCK_101);

        // Expected: keccak256(seed[101], requestId=0, requester=user)
        bytes32 expectedRandomness = keccak256(abi.encodePacked(SEED_BLOCK_101, uint256(0), user));
        uint256 expectedResult = (uint256(expectedRandomness) % 6) + 1;

        vm.roll(101);
        vm.expectEmit(true, true, false, true);
        emit CallbackConsumer.RandomnessFulfilled(0, user, expectedRandomness);
        vm.prank(sequencer);
        game.fulfillRandomness(0);

        assertEq(game.results(0), expectedResult);
        assertTrue(game.results(0) >= 1 && game.results(0) <= 6);

        (,, bool fulfilled) = game.requests(0);
        assertTrue(fulfilled);
    }

    function test_fulfillRandomness_differentRequestersDifferentResults() public {
        _postDrandAnchor();

        vm.roll(100);
        vm.prank(user);
        game.rollDice(); // requestId = 0

        vm.prank(stranger);
        game.rollDice(); // requestId = 1

        _postBlockRandomness(101, PROOF_BLOCK_101, SEED_BLOCK_101);

        vm.roll(101);
        vm.prank(sequencer);
        game.fulfillRandomness(0);
        vm.prank(sequencer);
        game.fulfillRandomness(1);

        // Different requestId + different requester → different randomness
        assertNotEq(game.results(0), game.results(1));
    }

    // -------------------------------------------------------------------------
    // Next-block guarantee
    // -------------------------------------------------------------------------

    function test_seedDidNotExistAtCommitTime() public {
        _postDrandAnchor();

        // At commit time (block 100), seed for block 101 doesn't exist
        vm.roll(100);
        vm.expectRevert("No randomness posted for this block");
        anchor.getBlockSeed(101);

        // User commits
        vm.prank(user);
        game.rollDice();

        // Sequencer posts seed for block 101 in block 101
        _postBlockRandomness(101, PROOF_BLOCK_101, SEED_BLOCK_101);

        // Now fulfillable
        vm.roll(101);
        vm.prank(sequencer);
        game.fulfillRandomness(0);
        assertTrue(game.results(0) >= 1 && game.results(0) <= 6);
    }

    function test_twoConsecutiveCommits() public {
        _postDrandAnchor();

        // User commits at block 100 and 101
        vm.roll(100);
        vm.prank(user);
        game.rollDice(); // requestId = 0, uses seed[101]

        _postBlockRandomness(101, PROOF_BLOCK_101, SEED_BLOCK_101);

        vm.roll(101);
        vm.prank(user);
        game.rollDice(); // requestId = 1, uses seed[102]

        _postBlockRandomness(102, PROOF_BLOCK_102, SEED_BLOCK_102);

        vm.roll(102);
        vm.prank(sequencer);
        game.fulfillRandomness(0);
        vm.prank(sequencer);
        game.fulfillRandomness(1);

        // Both fulfilled, different seeds → likely different results
        assertTrue(game.results(0) >= 1 && game.results(0) <= 6);
        assertTrue(game.results(1) >= 1 && game.results(1) <= 6);
    }
}
