/**
 * index.ts — Sequencer VRF backend
 *
 * Runs two loops:
 *   1. Drand poller — every 3s, fetches new quicknet beacon, posts drand anchor onchain
 *   2. Block watcher — on every new block, computes VRF proof and posts block randomness
 *
 * Env vars (put in .env):
 *   RPC_URL          — HTTP RPC endpoint
 *   SEQUENCER_KEY    — secp256k1 private key (hex, 0x-prefixed) for sending txs
 *   VRF_PRIVATE_KEY  — BLS12-381 private key (hex, no 0x) from keygen.ts
 *   ANCHOR_CONTRACT  — deployed AnchorContract address
 */

import { bls12_381 } from "@noble/curves/bls12-381.js";
import { keccak256, toHex, createPublicClient, createWalletClient, http, parseAbi } from "viem";
import { privateKeyToAccount } from "viem/accounts";

// ---------------------------------------------------------------------------
// Config
// ---------------------------------------------------------------------------

const RPC_URL = process.env.RPC_URL!;
const SEQUENCER_KEY = process.env.SEQUENCER_KEY! as `0x${string}`;
const VRF_PRIVATE_KEY = process.env.VRF_PRIVATE_KEY!;
const ANCHOR_CONTRACT = process.env.ANCHOR_CONTRACT! as `0x${string}`;

const DRAND_BASE =
  "https://api.drand.sh/v2/chains/52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971/rounds";
const DRAND_PERIOD_MS = 3000;

// Domain separation tag — must match BLSVRFVerifier.sol
const VRF_DST = new TextEncoder().encode(
  "VRF_BLS12381G1_XMD:SHA-256_SSWU_RO_NUL_FAST_DRAND"
);

// ---------------------------------------------------------------------------
// ABI
// ---------------------------------------------------------------------------

const ABI = parseAbi([
  "function postDrandAnchor(uint64 round, bytes calldata drandSig) external",
  "function postBlockRandomness(uint256 blockNumber, bytes calldata vrfProof, bytes32 seed) external",
  "function latestDrandRound() external view returns (uint64)",
]);

// ---------------------------------------------------------------------------
// VRF
// ---------------------------------------------------------------------------

function vrfSign(
  drandSig: Uint8Array,
  blockNumber: bigint
): { proof: `0x${string}`; seed: `0x${string}` } {
  const sk = Uint8Array.from(Buffer.from(VRF_PRIVATE_KEY.replace(/^0x/, ""), "hex"));

  // VRF input: drandSig || blockNumber (big-endian uint256, 32 bytes)
  const blockBytes = new Uint8Array(32);
  let bn = blockNumber;
  for (let i = 31; i >= 0; i--) {
    blockBytes[i] = Number(bn & 0xffn);
    bn >>= 8n;
  }
  const input = new Uint8Array(drandSig.length + 32);
  input.set(drandSig, 0);
  input.set(blockBytes, drandSig.length);

  // Hash input to G1 point using custom DST, then BLS sign
  // shortSignatures: G1 sigs + G2 pubkeys (matches BLSVRFVerifier.sol)
  const msgPoint = bls12_381.shortSignatures.hash(input, VRF_DST);
  const proofPoint = bls12_381.shortSignatures.sign(msgPoint, sk);

  // Contract expects 96-byte uncompressed G1
  const proofUncompressed = proofPoint.toBytes(false); // false = uncompressed

  const proofHex = toHex(proofUncompressed);
  const seed = keccak256(proofHex);

  return { proof: proofHex, seed };
}

// ---------------------------------------------------------------------------
// Drand
// ---------------------------------------------------------------------------

async function fetchDrand(round: "latest" | number): Promise<{ round: number; signature: Uint8Array } | null> {
  try {
    const res = await fetch(`${DRAND_BASE}/${round}`);
    if (!res.ok) return null;
    const json = await res.json() as { round: number; signature: string };
    return {
      round: json.round,
      signature: Uint8Array.from(Buffer.from(json.signature, "hex")),
    };
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

const state = {
  lastPostedRound: 0,
  lastDrandSig: null as Uint8Array | null,
};

// ---------------------------------------------------------------------------
// Loops
// ---------------------------------------------------------------------------

async function drandLoop(wallet: ReturnType<typeof createWalletClient>) {
  const beacon = await fetchDrand("latest");
  if (!beacon) { console.error("[drand] fetch failed"); return; }
  if (beacon.round <= state.lastPostedRound) return;

  console.log(`[drand] round ${beacon.round} — posting anchor`);
  try {
    const hash = await wallet.writeContract({
      address: ANCHOR_CONTRACT,
      abi: ABI,
      functionName: "postDrandAnchor",
      args: [BigInt(beacon.round), toHex(beacon.signature)],
      account: wallet.account!,
      chain: wallet.chain,
    });
    console.log(`[drand] tx ${hash}`);
    state.lastPostedRound = beacon.round;
    state.lastDrandSig = beacon.signature;
  } catch (err: any) {
    console.error(`[drand] failed: ${err.shortMessage ?? err.message}`);
  }
}

async function onNewBlock(wallet: ReturnType<typeof createWalletClient>, blockNumber: bigint) {
  if (!state.lastDrandSig) { console.warn("[block] no drand anchor yet"); return; }

  const { proof, seed } = vrfSign(state.lastDrandSig, blockNumber);
  try {
    const hash = await wallet.writeContract({
      address: ANCHOR_CONTRACT,
      abi: ABI,
      functionName: "postBlockRandomness",
      args: [blockNumber, proof, seed],
      account: wallet.account!,
      chain: wallet.chain,
    });
    console.log(`[block] ${blockNumber} → seed ${seed.slice(0, 10)}... tx ${hash}`);
  } catch (err: any) {
    console.error(`[block] ${blockNumber} failed: ${err.shortMessage ?? err.message}`);
  }
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

async function main() {
  if (!RPC_URL || !SEQUENCER_KEY || !VRF_PRIVATE_KEY || !ANCHOR_CONTRACT) {
    console.error("Missing env vars: RPC_URL, SEQUENCER_KEY, VRF_PRIVATE_KEY, ANCHOR_CONTRACT");
    process.exit(1);
  }

  console.log(`Starting VRF backend — contract ${ANCHOR_CONTRACT}`);

  const account = privateKeyToAccount(SEQUENCER_KEY);
  const transport = http(RPC_URL);
  const publicClient = createPublicClient({ transport });
  const walletClient = createWalletClient({ account, transport });

  // Resume: read last posted round from contract, re-fetch its sig from drand
  const onchainRound = await publicClient.readContract({
    address: ANCHOR_CONTRACT,
    abi: ABI,
    functionName: "latestDrandRound",
  });
  if (onchainRound > 0n) {
    const beacon = await fetchDrand(Number(onchainRound));
    if (beacon) {
      state.lastPostedRound = beacon.round;
      state.lastDrandSig = beacon.signature;
      console.log(`[init] resumed from round ${beacon.round}`);
    }
  }

  // Drand loop
  drandLoop(walletClient);
  setInterval(() => drandLoop(walletClient), DRAND_PERIOD_MS);

  // Block watcher
  publicClient.watchBlockNumber({
    onBlockNumber: (n) => onNewBlock(walletClient, n),
    onError: (e) => console.error("[block watcher]", e),
  });
}

main().catch((e) => { console.error("Fatal:", e); process.exit(1); });
