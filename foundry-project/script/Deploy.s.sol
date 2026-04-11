// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {Script, console} from "forge-std/Script.sol";
import {BLS2} from "bls-solidity/libraries/BLS2.sol";
import {AnchorContract} from "../src/AnchorContract.sol";

/// @notice Deploys AnchorContract.
///
/// Required env vars:
///   SEQUENCER_ADDRESS   — address that will call postDrandAnchor / postBlockRandomness
///   DEADLINE_BLOCKS     — max blocks after drand round before anchor is rejected (e.g. 500000)
///   BLOCKS_PER_SECOND   — chain-specific block rate (e.g. 1000 for ~1ms blocks, 1 for 1s blocks)
///
/// VRF pubkey: paste the output of `bun run keygen` below before deploying.
///
/// Usage:
///   forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --private-key $DEPLOYER_KEY
contract Deploy is Script {
    function run() external {
        address sequencer = vm.envAddress("SEQUENCER_ADDRESS");
        uint64 deadlineBlocks = uint64(vm.envUint("DEADLINE_BLOCKS"));
        uint256 blocksPerSecond = vm.envUint("BLOCKS_PER_SECOND");

        // --- Paste keygen.ts output here ---
        BLS2.PointG2 memory vrfPubKey = BLS2.PointG2({
            x1_hi: uint128(vm.envUint("VRF_X1_HI")),
            x1_lo: vm.envUint("VRF_X1_LO"),
            x0_hi: uint128(vm.envUint("VRF_X0_HI")),
            x0_lo: vm.envUint("VRF_X0_LO"),
            y1_hi: uint128(vm.envUint("VRF_Y1_HI")),
            y1_lo: vm.envUint("VRF_Y1_LO"),
            y0_hi: uint128(vm.envUint("VRF_Y0_HI")),
            y0_lo: vm.envUint("VRF_Y0_LO")
        });

        vm.startBroadcast();
        AnchorContract anchor = new AnchorContract(sequencer, vrfPubKey, deadlineBlocks, blocksPerSecond);
        vm.stopBroadcast();

        console.log("AnchorContract deployed at:", address(anchor));
        console.log("Sequencer:", sequencer);
        console.log("Deadline blocks:", deadlineBlocks);
    }
}
