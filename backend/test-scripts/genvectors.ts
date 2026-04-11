/**
 * genvectors.ts — generates real VRF test vectors for Foundry tests
 * Usage: bun run src/genvectors.ts
 */
import { bls12_381 } from "@noble/curves/bls12-381.js";
import { keccak256, toHex } from "viem";

const VRF_DST = new TextEncoder().encode("VRF_BLS12381G1_XMD:SHA-256_SSWU_RO_NUL_FAST_DRAND");

// Fixed test private key (deterministic)
const SK = Uint8Array.from(Buffer.from("1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef", "hex"));

// Real drand quicknet round 20791007 uncompressed sig
const DRAND_SIG_UNCOMPRESSED = Uint8Array.from(Buffer.from(
  "0d2c8bbc37170dbacc5e280a21d4e195cff5f32a19fd6a58633fa4e4670478b5fb39bc13dd8f8c4372c5a76191198ac50823ff37364b4060af65c7ec4dde05a428e4a444713680d95c34a4b109f112af1792643c742b75d85940c4bdcfdfbfa1",
  "hex"
));

// Real drand quicknet round 20791007 compressed sig
const DRAND_SIG_COMPRESSED = Uint8Array.from(Buffer.from(
  "8d2c8bbc37170dbacc5e280a21d4e195cff5f32a19fd6a58633fa4e4670478b5fb39bc13dd8f8c4372c5a76191198ac5",
  "hex"
));

function vrfSign(drandSig: Uint8Array, blockNumber: bigint) {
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
  const proofPoint = bls12_381.shortSignatures.sign(msgPoint, SK);
  const proofUncompressed = proofPoint.toBytes(false);
  const proofHex = toHex(proofUncompressed);
  const seed = keccak256(proofHex);
  return { proof: proofHex, seed };
}

// Get pubkey
const pkPoint = bls12_381.shortSignatures.getPublicKey(SK).toAffine();

function splitFp(n: bigint) {
  return { hi: n >> 256n, lo: n & ((1n << 256n) - 1n) };
}

const x1 = splitFp(pkPoint.x.c1);
const x0 = splitFp(pkPoint.x.c0);
const y1 = splitFp(pkPoint.y.c1);
const y0 = splitFp(pkPoint.y.c0);

console.log("=== VRF TEST VECTORS ===\n");
console.log("// Test SK (fixed):", Buffer.from(SK).toString("hex"));
console.log();
console.log("// G2 PubKey:");
console.log(`uint128 constant PK_X1_HI = 0x${x1.hi.toString(16).padStart(32,"0")};`);
console.log(`uint256 constant PK_X1_LO = 0x${x1.lo.toString(16).padStart(64,"0")};`);
console.log(`uint128 constant PK_X0_HI = 0x${x0.hi.toString(16).padStart(32,"0")};`);
console.log(`uint256 constant PK_X0_LO = 0x${x0.lo.toString(16).padStart(64,"0")};`);
console.log(`uint128 constant PK_Y1_HI = 0x${y1.hi.toString(16).padStart(32,"0")};`);
console.log(`uint256 constant PK_Y1_LO = 0x${y1.lo.toString(16).padStart(64,"0")};`);
console.log(`uint128 constant PK_Y0_HI = 0x${y0.hi.toString(16).padStart(32,"0")};`);
console.log(`uint256 constant PK_Y0_LO = 0x${y0.lo.toString(16).padStart(64,"0")};`);
console.log();

// Vector 1: uncompressed drand sig, block 100
const v1 = vrfSign(DRAND_SIG_UNCOMPRESSED, 100n);
console.log("// Vector 1: uncompressed drand sig, block 100");
console.log(`bytes constant PROOF_1 = hex"${v1.proof.slice(2)}";`);
console.log(`bytes32 constant SEED_1 = ${v1.seed};`);
console.log();

// Vector 2: compressed drand sig, block 100 (should give same result since we normalise)
const v2 = vrfSign(DRAND_SIG_COMPRESSED, 100n);
console.log("// Vector 2: compressed drand sig, block 100");
console.log(`bytes constant PROOF_2 = hex"${v2.proof.slice(2)}";`);
console.log(`bytes32 constant SEED_2 = ${v2.seed};`);
console.log();

// Vector 3: uncompressed drand sig, block 999
const v3 = vrfSign(DRAND_SIG_UNCOMPRESSED, 999n);
console.log("// Vector 3: uncompressed drand sig, block 999 (different block = different proof)");
console.log(`bytes constant PROOF_3 = hex"${v3.proof.slice(2)}";`);
console.log(`bytes32 constant SEED_3 = ${v3.seed};`);
