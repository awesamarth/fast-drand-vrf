/**
 * keygen.ts — one-time BLS12-381 VRF keypair generator
 *
 * Generates a BLS12-381 keypair and prints:
 *   - Private key (hex) — keep secret, goes in .env as VRF_PRIVATE_KEY
 *   - G2 public key coordinates in the exact format AnchorContract constructor expects
 *
 * Usage: bun run src/keygen.ts
 */

import { bls12_381 } from "@noble/curves/bls12-381.js";
import { randomBytes } from "crypto";

const sk = randomBytes(32);
const pkPoint = bls12_381.shortSignatures.getPublicKey(sk).toAffine();

// Each G2 coordinate is an Fp2 element: { c0: bigint, c1: bigint }
// BLS2.sol PointG2 layout:
//   x1 = px.c1 (imaginary part of x)
//   x0 = px.c0 (real part of x)
//   y1 = py.c1 (imaginary part of y)
//   y0 = py.c0 (real part of y)
// Each 48-byte field element is split into uint128 hi (top 16 bytes) and uint256 lo (bottom 32 bytes)

function splitFp(n: bigint): { hi: bigint; lo: bigint } {
  const lo = n & ((1n << 256n) - 1n);
  const hi = n >> 256n;
  return { hi, lo };
}

const x1 = splitFp(pkPoint.x.c1);
const x0 = splitFp(pkPoint.x.c0);
const y1 = splitFp(pkPoint.y.c1);
const y0 = splitFp(pkPoint.y.c0);

console.log("=== BLS12-381 VRF Keypair ===\n");
console.log("Private key (put in .env as VRF_PRIVATE_KEY):");
console.log("0x" + sk.toString("hex"));
console.log();
console.log("G2 Public key — AnchorContract constructor arg (BLS2.PointG2):");
console.log("Copy this into your deploy script:\n");
console.log(`BLS2.PointG2({`);
console.log(`  x1_hi: 0x${x1.hi.toString(16).padStart(32, "0")},`);
console.log(`  x1_lo: 0x${x1.lo.toString(16).padStart(64, "0")},`);
console.log(`  x0_hi: 0x${x0.hi.toString(16).padStart(32, "0")},`);
console.log(`  x0_lo: 0x${x0.lo.toString(16).padStart(64, "0")},`);
console.log(`  y1_hi: 0x${y1.hi.toString(16).padStart(32, "0")},`);
console.log(`  y1_lo: 0x${y1.lo.toString(16).padStart(64, "0")},`);
console.log(`  y0_hi: 0x${y0.hi.toString(16).padStart(32, "0")},`);
console.log(`  y0_lo: 0x${y0.lo.toString(16).padStart(64, "0")}`);
console.log(`})`);
