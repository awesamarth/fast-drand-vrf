# Fast-Drand VRF — Verifiable Randomness for Fast EVM Chains

Per-block randomness system for EVM chains. Anchors to drand's public beacon every ~3s, derives per-block randomness via BLS VRF. Fully onchain verifiable.

Works on centralized-sequencer chains (MegaETH, RISE, Abstract, etc.) and any EVM chain running a standalone VRF service.

---

## Quickstart

### 1. Generate VRF Keypair

```bash
cd backend
bun install
bun run keygen
```

Save the private key as `VRF_PRIVATE_KEY` in `.env`. Copy the `BLS2.PointG2` output for the deploy step.

### 2. Deploy AnchorContract

Fill in `.env` (see `backend/.env.example`) with all `VRF_*` vars from keygen output, plus:
- `SEQUENCER_ADDRESS` — address that will send postAnchor txs
- `DEADLINE_BLOCKS` — e.g. `500000` (generous for fast chains)
- `BLOCKS_PER_SECOND` — chain-specific block rate, e.g. `1000` for ~1ms blocks
- `RPC_URL`, `DEPLOYER_KEY`

```bash
cd foundry-project
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --private-key $DEPLOYER_KEY
```

Copy the deployed `AnchorContract` address into `.env` as `ANCHOR_CONTRACT`.

### 3. Run the VRF Backend

**Same-block randomness** (low-stakes, instant):
```bash
cd backend
bun run start:same-block
```

**Callback randomness** (next-block, revert-attack resistant):
```bash
cd backend
bun run start:callback
```

---

## Architecture

### Two Keypairs

| Keypair | Curve | Purpose |
|---|---|---|
| VRF backend tx key | secp256k1 | Signs `postDrandAnchor` / `postBlockRandomness` txs |
| VRF key | BLS12-381 | Computes VRF proof — **keep secret** |

### Two-Layer Design

```
Layer 1 — drand anchor (every ~3s):
  drand quicknet beacon → VRF backend calls postDrandAnchor(round, drandSig)
  Contract verifies BLS12-381 signature onchain (Zodomo library)

Layer 2 — per-block randomness (every block):
  proof = BLS.sign(vrfPrivKey, drandSig || blockNumber)
  seed  = keccak256(proof)
  VRF backend calls postBlockRandomness(blockNumber, proof, seed)
  Contract verifies BLS pairing: e(proof, G2_gen) == e(H(input), vrfPubKey)
```

### Why Per-Block BLS Sign (not keccak derivation)

Deriving `seed = keccak256(anchorSeed, blockNumber)` would make all block seeds predictable once the anchor is posted. Instead, each block gets a fresh BLS signature — unpredictable without the private key, deterministic (no grinding), verifiable by anyone.

---

## Contracts

```
foundry-project/src/
  AnchorContract.sol          — core: stores vrfPubKey, verifies drand + VRF, stores seeds
  BLSVRFVerifier.sol          — library: BLS12-381 VRF proof verification
  same-block/
    Example.sol               — example consumer (same-block pattern)
  callback/
    CallbackConsumer.sol      — base contract for next-block callback pattern
    ExampleCallback.sol       — example dice game using callback pattern
```

### AnchorContract

Key functions:
- `postDrandAnchor(round, drandSig)` — sequencer only, verifies + stores drand beacon
- `postBlockRandomness(blockNumber, vrfProof, seed)` — sequencer only, verifies + stores per-block seed
- `getBlockSeed(blockNumber)` — read seed for any posted block
- `verifyDrand(round, drandSig)` — public utility, anyone can verify a drand sig
- `verifyVRF(drandSig, blockNumber, vrfProof, seed)` — public utility, anyone can verify a VRF proof
- `rotateVRFKey(newPubKey)` — owner only
- `setSequencer(addr)` — owner only

### CallbackConsumer (next-block pattern)

Inherit and override `_onFulfill(requestId, requester, randomness)`:
```solidity
contract MyGame is CallbackConsumer {
    function _onFulfill(uint256 requestId, address requester, bytes32 randomness) internal override {
        // use randomness here
    }
}
```

Flow:
1. User calls `requestRandomness()` in block N → emits `RandomnessRequested`
2. VRF backend calls `fulfillRandomness(requestId)` after posting seed for block N+1
3. `_onFulfill` called with `keccak256(seed[N+1], requestId, requester)`
4. `RandomnessFulfilled` event emitted — frontend listens for this

Works on any EVM chain — the VRF backend is independent of block production. Users don't need to trust the VRF provider: every proof is verified onchain, so invalid seeds are rejected. The only risk is liveness (provider withholding), not manipulation.

---

## Backend

```
backend/src/
  keygen.ts                   — one-time keypair generator
  same-block/
    index.ts                  — same-block VRF server
  callback/
    index.ts                  — callback VRF server (also handles fulfillRandomness)
```

### Env vars

```
RPC_URL               HTTP RPC endpoint
SEQUENCER_KEY         secp256k1 private key (0x-prefixed)
VRF_PRIVATE_KEY       BLS12-381 private key (hex, with or without 0x) — from keygen
ANCHOR_CONTRACT       deployed AnchorContract address
LAST_PROCESSED_BLOCK  (callback only, optional) block to replay events from on restart
FULFILL_DELAY         (callback only, optional) blocks to wait before fulfilling — default 2
```

### Callback backend design

The callback backend runs a single serialized block handler (`onNewBlock`) — all tx submission goes through one sequential path, eliminating nonce collisions and race conditions.

Per block:
1. **Read drand sig from contract** — calls `latestDrandRound()` + `drandAnchors(round)` to get the exact sig the contract will verify against. No cached state for VRF — eliminates drand round transition bugs.
2. **Fetch `RandomnessRequested` events** for this block via `getLogs`.
3. **Post `postBlockRandomness(N)`** — VRF proof computed with the sig from step 1.
4. **Post new drand anchor** if a new round is available (after seed, so no nonce collision).
5. **Fulfill** all pending requests from `N - FULFILL_DELAY` blocks ago.

On restart: replays `RandomnessRequested` events from `LAST_PROCESSED_BLOCK` (default: last 1000 blocks) to rebuild pending queue.

### Same-block backend design

The same-block backend runs two independent loops:
1. **Drand loop** (`setInterval` ~3s) — fetches latest beacon, posts `postDrandAnchor`.
2. **Block watcher** (`watchBlockNumber`) — computes VRF proof using cached `lastDrandSig`, posts `postBlockRandomness`.

This is simpler because there's no callback fulfillment. The cached sig approach works here because same-block consumers tolerate occasional missed blocks during drand transitions — the seed just won't be available for that block.

**Caveat:** The same-block pattern is vulnerable to revert attacks. The VRF backend knows the seed before user txs in that block, so a malicious user could submit a tx, see the outcome, and revert if unfavorable. Use same-block only when consumers are trusted (e.g. a protocol updating its own state, cosmetic randomness). For adversarial users (lotteries, dice, games with real stakes), use the callback pattern.

**Also note:** Same-block requires sequencer integration — the backend must control tx ordering within a block to guarantee the seed is posted before user txs. This pattern is only viable on centralized-sequencer chains.

### FULFILL_DELAY

Controls how many blocks after a request's `commitBlock` the backend waits before calling `fulfillRandomness`. The contract always uses `seed[commitBlock + 1]` regardless of this setting.

| Value | Use case |
|---|---|
| `1` | Backend is integrated into the sequencer — controls tx ordering within a block, so seed for block N+1 is guaranteed posted before the fulfill tx in that same block. |
| `2` | Backend is a standalone service — it posts `postBlockRandomness(N+1)` as an external tx which mines in block N+1 or later. By block N+2, that seed is guaranteed onchain, so `fulfillRandomness` can safely read it. Works on any chain. |

Default is `2`. On fast chains (1–10ms blocks), the extra block delay is imperceptible.

---

## VRF Construction

```
input  = drandSig || blockNumber (big-endian uint256)
proof  = vrfPrivKey * H(input)   (BLS12-381 G1 point, 96 bytes uncompressed)
seed   = keccak256(proof)

verification onchain:
  e(proof, G2_generator) == e(H(input), vrfPubKey)
  seed == keccak256(proof)
```

DST: `VRF_BLS12381G1_XMD:SHA-256_SSWU_RO_NUL_FAST_DRAND`

Requires EIP-2537 (BLS12-381 precompiles, Pectra). Confirm chain support before deploying.

---

## Two Randomness Patterns

| | Same-block | Callback (next-block) |
|---|---|---|
| Latency | Instant | ~1 block delay |
| Revert attack | Possible (VRF backend knows seed before user txs) | Not possible (seed unknown at commit time) |
| Use case | Trusted contracts, protocol self-updates, cosmetic | Adversarial users, lotteries, high-stakes games |
| Chain requirement | Centralized sequencer only | Any EVM chain |
| Consumer | Read `getBlockSeed(block.number)` directly | Inherit `CallbackConsumer`, override `_onFulfill` |
| Integration | Sequencer-integrated only (`FULFILL_DELAY=1`) | Sequencer-integrated (`FULFILL_DELAY=1`) or standalone service (`FULFILL_DELAY=2`) |

---

## Public Verification

Anyone can verify any block's randomness:

```
1. Call blockRandomness(targetBlock) on AnchorContract → get seed, vrfProof, and drandRound
2. Call drandAnchors(drandRound) → get drandSig
3. Call anchorContract.verifyDrand(drandRound, drandSig) → must be true
4. Call anchorContract.verifyVRF(drandSig, blockNumber, vrfProof, seed) → must be true
5. seed is confirmed genuine
```

All inputs are in contract storage. No offchain data or tx calldata lookups needed.

---

## Tests

```bash
cd foundry-project
forge test
```

- `test/AnchorContract.t.sol` — 29 tests (core contract + fuzz)
- `test/CallbackConsumer.t.sol` — 11 tests (callback pattern)

Test vectors use real drand quicknet round 20791007 signatures and real BLS VRF proofs generated via `backend/test-scripts/genvectors.ts`.

---

## Local Demo (Anvil) — Complete Flow

> **Note:** Anvil's default hardfork (`latest`) is Prague — EIP-2537 precompiles are available. No `--hardfork` flag needed.
>
> **Before running:** apply the local-only code changes listed in the ⚠️ section below, or the backend will fail with `WrongBlock` errors.

### Step 1 — Start Anvil

```bash
anvil --block-time 2
```

Anvil's default account #0 will be used as VRF backend + deployer:
- Address: `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`
- Key: `0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80`

> **Important:** Make sure no other process (e.g. a previous bun VRF backend) is connected to port 8545 before starting Anvil. Leftover bun processes will send txs and consume nonces. Check with `lsof -i :8545` and kill any stale processes.

### Step 2 — Generate keypair + fill .env

```bash
cd backend
bun install
bun run keygen
cp .env.example .env
```

Fill `backend/.env` with the keygen output:
```
RPC_URL=http://127.0.0.1:8545
SEQUENCER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
VRF_PRIVATE_KEY=<from keygen, no 0x prefix>
ANCHOR_CONTRACT=                          # fill after step 3

SEQUENCER_ADDRESS=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
DEADLINE_BLOCKS=500000
BLOCKS_PER_SECOND=1000
DEPLOYER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
VRF_X1_HI=<from keygen>
VRF_X1_LO=<from keygen>
VRF_X0_HI=<from keygen>
VRF_X0_LO=<from keygen>
VRF_Y1_HI=<from keygen>
VRF_Y1_LO=<from keygen>
VRF_Y0_HI=<from keygen>
VRF_Y0_LO=<from keygen>
```

### Step 3 — Deploy AnchorContract

```bash
cd foundry-project
source ../backend/.env
forge script script/Deploy.s.sol \
  --rpc-url http://127.0.0.1:8545 \
  --broadcast \
  --private-key ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
```

Copy the printed `AnchorContract deployed at: 0x...` address into `backend/.env` as `ANCHOR_CONTRACT`.

### Step 4 — Run the callback backend

```bash
cd backend
bun run start:callback
```

Wait until you see drand + block logs:
```
[drand] round XXXXXXX — posting anchor
[drand] round XXXXXXX tx 0x...
[block] N seed posted tx 0x...
```

### Step 5 — Deploy ExampleCallback

```bash
cd foundry-project
BYTECODE=$(forge inspect src/callback/ExampleCallback.sol:ExampleCallback bytecode)
CONSTRUCTOR=$(cast abi-encode "constructor(address,address)" <ANCHOR_CONTRACT> 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 | cut -c3-)
cast send \
  --rpc-url http://127.0.0.1:8545 \
  --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 \
  --create "${BYTECODE}${CONSTRUCTOR}"
```

Note the `contractAddress` from the output — this is your `EXAMPLE_CALLBACK` address.

### Step 6 — Roll the dice

> **Important:** Use a **different account** than the VRF backend for user txs. The backend account (account #0) is used by the VRF backend — sending txs from it externally will cause nonce collisions. Use Anvil account #1:

```bash
cast send \
  --rpc-url http://127.0.0.1:8545 \
  --private-key 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d \
  <EXAMPLE_CALLBACK> "rollDice()"
```

Backend will pick up the event and fulfill after `FULFILL_DELAY` blocks:
```
[event] RandomnessRequested requestId=0 block=N contract=0x...
[block] N+1 seed posted tx 0x...
[callback] fulfilling 1 request(s) from block N
[callback] fulfilled requestId 0 on 0x... tx 0x...
```

### Step 7 — Check the result

```bash
cast call <EXAMPLE_CALLBACK> "results(uint256)" 0 --rpc-url http://127.0.0.1:8545
```

Returns a uint256 between 1 and 6.

---

## ⚠️ Local vs Production: Required Code Changes

### `AnchorContract.sol` — `postBlockRandomness` block check

**Production (correct):**
```solidity
if (blockNumber != block.number) revert WrongBlock(block.number, blockNumber);
```

**Local Anvil only — change to:**
```solidity
if (blockNumber > block.number) revert WrongBlock(block.number, blockNumber);
```

**Why:** On a real fast L2 with sequencer integration, `postBlockRandomness` is included in the same block it targets — `blockNumber == block.number` is always true. On Anvil, the backend tx is broadcast after the block is announced and mines in the *next* block, so `blockNumber != block.number`. The relaxed `>` check allows past blocks to be posted, which would be unsafe in production (VRF backend could backdate seeds).

**Do not ship the relaxed check to production.**

---

## Tradeoffs

| Tradeoff | Severity | Mitigation |
|---|---|---|
| VRF provider can withhold (liveness) | Medium | Slashing / penalty for missed rounds; redundant providers |
| VRF key compromise | High | Key rotation via `rotateVRFKey`, keep in HSM |
| Same-block revert attack | Medium | Use callback pattern for adversarial consumers |
| Pectra precompile dependency | Low | All modern L2s support EIP-2537 |
| Single VRF key | Medium | Permissioned but verifiable — provider can withhold but cannot produce false proofs |
