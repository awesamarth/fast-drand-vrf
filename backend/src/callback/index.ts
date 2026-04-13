/**
 * callback/index.ts — Sequencer backend for next-block callback randomness
 *
 * Single serialized block handler does everything:
 *   1. Read contract's current drand sig, compute + post VRF seed
 *   2. Fetch + post new drand anchor if available (for future blocks)
 *   3. Fulfill pending randomness callbacks
 *
 * All txs go through one serialized handler — no concurrent tx submission,
 * no nonce collisions, no race conditions.
 *
 * Env vars:
 *   RPC_URL               — HTTP RPC endpoint
 *   SEQUENCER_KEY         — secp256k1 private key (0x-prefixed)
 *   VRF_PRIVATE_KEY       — BLS12-381 private key (hex, no 0x) from keygen.ts
 *   ANCHOR_CONTRACT       — deployed AnchorContract address
 *   LAST_PROCESSED_BLOCK  — (optional) block to start scanning events from
 *   FULFILL_DELAY         — (optional) blocks to wait before fulfilling, default 2
 */

import { bls12_381 } from "@noble/curves/bls12-381.js";
import {
  createPublicClient,
  createWalletClient,
  http,
  parseAbi,
  parseAbiItem,
  keccak256,
  toHex,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";

// ---------------------------------------------------------------------------
// Config
// ---------------------------------------------------------------------------

const RPC_URL = process.env.RPC_URL!;
const SEQUENCER_KEY = process.env.SEQUENCER_KEY! as `0x${string}`;
const VRF_PRIVATE_KEY = process.env.VRF_PRIVATE_KEY!;
const ANCHOR_CONTRACT = process.env.ANCHOR_CONTRACT! as `0x${string}`;
const FULFILL_DELAY = BigInt(process.env.FULFILL_DELAY ?? "2");

const DRAND_BASE =
  "https://api.drand.sh/v2/chains/52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971/rounds";
const VRF_DST = new TextEncoder().encode("VRF_BLS12381G1_XMD:SHA-256_SSWU_RO_NUL_FAST_DRAND");

// ---------------------------------------------------------------------------
// ABIs
// ---------------------------------------------------------------------------

const ANCHOR_ABI = parseAbi([
  "function postDrandAnchor(uint64 round, bytes calldata drandSig) external",
  "function postBlockRandomness(uint256 blockNumber, bytes calldata vrfProof, bytes32 seed) external",
  "function latestDrandRound() external view returns (uint64)",
  "function drandAnchors(uint64 round) external view returns (bytes drandSig, uint256 postedAt, bool exists)",
]);

const CONSUMER_ABI = parseAbi([
  "function fulfillRandomness(uint256 requestId) external",
  "event RandomnessRequested(uint256 indexed requestId, address indexed requester, uint256 commitBlock)",
]);

// ---------------------------------------------------------------------------
// Pending requests
// ---------------------------------------------------------------------------

type PendingRequest = { requestId: bigint; contractAddress: `0x${string}` };
const pending = new Map<bigint, PendingRequest[]>();

function addPending(commitBlock: bigint, req: PendingRequest) {
  const list = pending.get(commitBlock) ?? [];
  list.push(req);
  pending.set(commitBlock, list);
}

// ---------------------------------------------------------------------------
// VRF
// ---------------------------------------------------------------------------

function vrfSign(drandSig: Uint8Array, blockNumber: bigint): { proof: `0x${string}`; seed: `0x${string}` } {
  const sk = Uint8Array.from(Buffer.from(VRF_PRIVATE_KEY.replace(/^0x/, ""), "hex"));
  const blockBytes = new Uint8Array(32);
  let bn = blockNumber;
  for (let i = 31; i >= 0; i--) {
    blockBytes[i] = Number(bn & 0xffn);
    bn >>= 8n;
  }
  const input = new Uint8Array(drandSig.length + 32);
  input.set(drandSig, 0);
  input.set(blockBytes, drandSig.length);

  const msgPoint = bls12_381.shortSignatures.hash(input, VRF_DST);
  const proofPoint = bls12_381.shortSignatures.sign(msgPoint, sk);
  const proofUncompressed = proofPoint.toBytes(false);
  const proofHex = toHex(proofUncompressed);
  return { proof: proofHex, seed: keccak256(proofHex) };
}

// ---------------------------------------------------------------------------
// Drand
// ---------------------------------------------------------------------------

async function fetchDrand(round: "latest" | number): Promise<{ round: number; signature: Uint8Array } | null> {
  try {
    const res = await fetch(`${DRAND_BASE}/${round}`);
    if (!res.ok) return null;
    const json = await res.json() as { round: number; signature: string };
    return { round: json.round, signature: Uint8Array.from(Buffer.from(json.signature, "hex")) };
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------------------
// State — only used for drand dedup, NOT for VRF computation
// ---------------------------------------------------------------------------

let lastPostedRound = 0;

// ---------------------------------------------------------------------------
// Block handler — everything serialized, single tx sender
// ---------------------------------------------------------------------------

async function onNewBlock(
  publicClient: ReturnType<typeof createPublicClient>,
  wallet: ReturnType<typeof createWalletClient>,
  blockNumber: bigint
) {
  // 1. Read contract's current drand round + sig for VRF
  const round = await publicClient.readContract({
    address: ANCHOR_CONTRACT,
    abi: ANCHOR_ABI,
    functionName: "latestDrandRound",
  });

  if (round === 0n) {
    // No anchor yet — try posting one before anything else
    const beacon = await fetchDrand("latest");
    if (beacon) {
      console.log(`[drand] round ${beacon.round} — posting first anchor`);
      try {
        const hash = await wallet.writeContract({
          address: ANCHOR_CONTRACT,
          abi: ANCHOR_ABI,
          functionName: "postDrandAnchor",
          args: [BigInt(beacon.round), toHex(beacon.signature)],
          account: wallet.account!,
          chain: wallet.chain,
        });
        lastPostedRound = beacon.round;
        console.log(`[drand] round ${beacon.round} tx ${hash}`);
      } catch (err: any) {
        console.error(`[drand] failed: ${err.shortMessage ?? err.message}`);
      }
    }
    console.warn(`[block] ${blockNumber} no drand anchor yet`);
    return;
  }

  const [drandSigHex] = await publicClient.readContract({
    address: ANCHOR_CONTRACT,
    abi: ANCHOR_ABI,
    functionName: "drandAnchors",
    args: [round],
  });
  const drandSig = Uint8Array.from(Buffer.from((drandSigHex as string).slice(2), "hex"));

  // 2. Fetch RandomnessRequested events for this block
  const logs = await publicClient.getLogs({
    event: parseAbiItem("event RandomnessRequested(uint256 indexed requestId, address indexed requester, uint256 commitBlock)"),
    fromBlock: blockNumber,
    toBlock: blockNumber,
  });
  for (const log of logs) {
    const { requestId, commitBlock: cb } = log.args as { requestId: bigint; commitBlock: bigint };
    const contractAddress = log.address as `0x${string}`;
    console.log(`[event] RandomnessRequested requestId=${requestId} block=${cb} contract=${contractAddress}`);
    addPending(cb, { requestId, contractAddress });
  }

  // 3. Post VRF seed for this block
  const { proof, seed } = vrfSign(drandSig, blockNumber);
  try {
    const hash = await wallet.writeContract({
      address: ANCHOR_CONTRACT,
      abi: ANCHOR_ABI,
      functionName: "postBlockRandomness",
      args: [blockNumber, proof, seed],
      account: wallet.account!,
      chain: wallet.chain,
    });
    console.log(`[block] ${blockNumber} seed posted tx ${hash}`);
  } catch (err: any) {
    console.error(`[block] ${blockNumber} postBlockRandomness failed: ${err.shortMessage ?? err.message}`);
  }

  // 4. Post new drand anchor if available (for future blocks, after seed is posted)
  const beacon = await fetchDrand("latest");
  if (beacon && beacon.round > lastPostedRound) {
    console.log(`[drand] round ${beacon.round} — posting anchor`);
    try {
      const hash = await wallet.writeContract({
        address: ANCHOR_CONTRACT,
        abi: ANCHOR_ABI,
        functionName: "postDrandAnchor",
        args: [BigInt(beacon.round), toHex(beacon.signature)],
        account: wallet.account!,
        chain: wallet.chain,
      });
      lastPostedRound = beacon.round;
      console.log(`[drand] round ${beacon.round} tx ${hash}`);
    } catch (err: any) {
      console.error(`[drand] failed: ${err.shortMessage ?? err.message}`);
    }
  }

  // 5. Fulfill pending requests from FULFILL_DELAY blocks ago
  const commitBlock = blockNumber - FULFILL_DELAY;
  const toFulfill = pending.get(commitBlock);
  if (!toFulfill?.length) return;

  console.log(`[callback] fulfilling ${toFulfill.length} request(s) from block ${commitBlock}`);
  const failed: PendingRequest[] = [];
  for (const req of toFulfill) {
    try {
      const hash = await wallet.writeContract({
        address: req.contractAddress,
        abi: CONSUMER_ABI,
        functionName: "fulfillRandomness",
        args: [req.requestId],
        account: wallet.account!,
        chain: wallet.chain,
      });
      console.log(`[callback] fulfilled requestId ${req.requestId} on ${req.contractAddress} tx ${hash}`);
    } catch (err: any) {
      console.error(`[callback] fulfill requestId ${req.requestId} failed: ${err.shortMessage ?? err.message}`);
      failed.push(req);
    }
  }
  if (failed.length > 0) {
    const retryKey = commitBlock + 1n;
    pending.set(retryKey, [...(pending.get(retryKey) ?? []), ...failed]);
  }
  pending.delete(commitBlock);
}

// ---------------------------------------------------------------------------
// Replay past events on startup
// ---------------------------------------------------------------------------

async function replayEvents(
  publicClient: ReturnType<typeof createPublicClient>,
  fromBlock: bigint,
  toBlock: bigint
) {
  const logs = await publicClient.getLogs({
    event: parseAbiItem("event RandomnessRequested(uint256 indexed requestId, address indexed requester, uint256 commitBlock)"),
    fromBlock,
    toBlock,
  });
  for (const log of logs) {
    const { requestId, commitBlock } = log.args as { requestId: bigint; commitBlock: bigint };
    const contractAddress = log.address as `0x${string}`;
    addPending(BigInt(commitBlock), { requestId: BigInt(requestId), contractAddress });
  }
  console.log(`[init] replayed ${logs.length} past RandomnessRequested events`);
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

async function main() {
  if (!RPC_URL || !SEQUENCER_KEY || !VRF_PRIVATE_KEY || !ANCHOR_CONTRACT) {
    console.error("Missing env vars: RPC_URL, SEQUENCER_KEY, VRF_PRIVATE_KEY, ANCHOR_CONTRACT");
    process.exit(1);
  }

  console.log(`Starting callback VRF backend — contract ${ANCHOR_CONTRACT}`);

  const account = privateKeyToAccount(SEQUENCER_KEY);
  const transport = http(RPC_URL);
  const publicClient = createPublicClient({ transport });
  const walletClient = createWalletClient({ account, transport });

  // Resume drand state from onchain
  const onchainRound = await publicClient.readContract({
    address: ANCHOR_CONTRACT,
    abi: ANCHOR_ABI,
    functionName: "latestDrandRound",
  });
  if (onchainRound > 0n) {
    lastPostedRound = Number(onchainRound);
    console.log(`[init] resumed from drand round ${lastPostedRound}`);
  }

  // Replay past unfulfilled requests
  const currentBlock = await publicClient.getBlockNumber();
  const fromBlock = process.env.LAST_PROCESSED_BLOCK
    ? BigInt(process.env.LAST_PROCESSED_BLOCK)
    : currentBlock > 1000n ? currentBlock - 1000n : 0n;
  await replayEvents(publicClient, fromBlock, currentBlock);

  // Single serialized block handler — all txs go through here
  let processing = Promise.resolve();
  publicClient.watchBlockNumber({
    pollingInterval: 500,
    onBlockNumber: (n) => {
      processing = processing.then(() => onNewBlock(publicClient, walletClient, n));
    },
    onError: (e) => console.error("[block watcher]", e),
  });
}

main().catch((e) => { console.error("Fatal:", e); process.exit(1); });
