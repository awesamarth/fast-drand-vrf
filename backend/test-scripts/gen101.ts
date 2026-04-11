import { bls12_381 } from "@noble/curves/bls12-381.js";
import { keccak256, toHex } from "viem";

const VRF_DST = new TextEncoder().encode("VRF_BLS12381G1_XMD:SHA-256_SSWU_RO_NUL_FAST_DRAND");
const SK = Uint8Array.from(Buffer.from("1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef", "hex"));
const DRAND_SIG = Uint8Array.from(Buffer.from("0d2c8bbc37170dbacc5e280a21d4e195cff5f32a19fd6a58633fa4e4670478b5fb39bc13dd8f8c4372c5a76191198ac50823ff37364b4060af65c7ec4dde05a428e4a444713680d95c34a4b109f112af1792643c742b75d85940c4bdcfdfbfa1", "hex"));

function sign(blockNumber: bigint) {
  const blockBytes = new Uint8Array(32);
  let bn = blockNumber;
  for (let i = 31; i >= 0; i--) { blockBytes[i] = Number(bn & 0xffn); bn >>= 8n; }
  const input = new Uint8Array(DRAND_SIG.length + 32);
  input.set(DRAND_SIG, 0); input.set(blockBytes, DRAND_SIG.length);
  const msgPoint = bls12_381.shortSignatures.hash(input, VRF_DST);
  const proofPoint = bls12_381.shortSignatures.sign(msgPoint, SK);
  const proof = proofPoint.toBytes(false);
  const proofHex = toHex(proof);
  return { proof: proofHex, seed: keccak256(proofHex) };
}

for (const n of [101n, 102n]) {
  const v = sign(n);
  console.log(`// block ${n}`);
  console.log(`bytes constant PROOF_BLOCK_${n} = hex"${v.proof.slice(2)}";`);
  console.log(`bytes32 constant SEED_BLOCK_${n} = ${v.seed};`);
  console.log();
}
