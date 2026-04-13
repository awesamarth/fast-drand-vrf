# fast-drand-vrf

<p align="center">
  <img src="assets/logo.png" alt="fast-drand-vrf" width="180" />
</p>

Per-block verifiable randomness for EVM chains.

Anchors to [drand](https://drand.love/) quicknet (real mainnet beacon, ~3s rounds) and derives a fresh, unpredictable, onchain-verifiable seed for every block via BLS VRF.

Works on:
- **Centralized-sequencer chains** (MegaETH, RISE, Abstract, etc.) — VRF runs inside or alongside the sequencer
- **Any EVM chain** — run the VRF backend as a standalone service independent of block production

---

## How it works

Two layers:

**Layer 1 — drand anchor (every ~3s)**
The VRF backend fetches the latest drand quicknet beacon and posts it onchain. The contract verifies the BLS12-381 signature using EIP-2537 precompiles — fully trustless, anyone can verify.

**Layer 2 — per-block VRF (every block)**
The VRF backend signs `drandSig || blockNumber` with its BLS private key and posts the proof onchain. The contract verifies the pairing and stores `seed = keccak256(proof)`.

```
proof = BLS.sign(vrfPrivKey, drandSig || blockNumber)
seed  = keccak256(proof)

onchain check: e(proof, G2_gen) == e(H(input), vrfPubKey)
```

The seed is unpredictable (requires the private key), deterministic (no grinding), and fully verifiable by anyone from onchain data alone.

> Requires EIP-2537 (BLS12-381 precompiles). Available on all Pectra+ chains and modern L2s.

---

## Two patterns

### Same-block

The seed for block N is posted *in* block N by the VRF backend. Requires the backend to be integrated into the sequencer so it can include the tx in the same block it targets. Consumers read the seed directly.

```solidity
bytes32 seed = anchorContract.getBlockSeed(block.number);
uint256 result = uint256(keccak256(abi.encodePacked(seed, msg.sender))) % 6;
```

- Zero latency
- VRF backend knows the seed before user txs in that block — **revert attack possible**. A user could submit a tx, observe the outcome, and revert if unfavorable.
- Use only for trusted consumers: protocol self-updates, cosmetic randomness, games where all actors are known-good
- **Requires sequencer integration** — only works on centralized-sequencer chains where the VRF backend controls tx ordering

### Callback (next-block)

User commits in block N. Seed for N+1 doesn't exist yet. VRF backend fulfills in block N+1 (or N+2 if running as a separate service).

```solidity
contract MyGame is CallbackConsumer {
    function _onFulfill(uint256 requestId, address requester, bytes32 randomness) internal override {
        // randomness = keccak256(seed[N+1], requestId, requester)
        // use it here
    }
}
```

- ~1 block delay (imperceptible on fast chains)
- No revert attacks — seed is unknown at commit time
- Good for: lotteries, dice games, any adversarial user scenario
- **Works on any EVM chain** — the VRF backend is independent of block production. Can run on decentralized-sequencer chains or as a standalone oracle service.
- Users don't need to trust the VRF provider — every proof is verified onchain, so the provider can post seeds but cannot manipulate them

| | Same-block | Callback |
|---|---|---|
| Latency | Instant | ~1 block |
| Revert attack | Possible | Not possible |
| Use case | Trusted protocols | Adversarial users |
| Chain requirement | Centralized sequencer | Any EVM chain |
| Integration | Must be in-sequencer | In-sequencer (`FULFILL_DELAY=1`) or standalone service (`FULFILL_DELAY=2`) |

---

## Quickstart

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation)
- [Bun](https://bun.sh/)

### 1. Install dependencies

```bash
cd foundry-project
forge install

cd ../backend
bun install
```

### 2. Generate VRF keypair

```bash
cd backend
bun run keygen
```

Output:
```
Private key (put in .env as VRF_PRIVATE_KEY):
0xabc123...

BLS2.PointG2({
  x1_hi: 0x...,
  x1_lo: 0x...,
  ...
})
```

Save the private key. You'll need all 8 coord values for deploy.

### 3. Fill `.env`

```bash
cp .env.example .env
```

```
RPC_URL=https://your-l2-rpc
SEQUENCER_KEY=0xYOUR_SECP256K1_KEY
VRF_PRIVATE_KEY=YOUR_BLS_KEY          # with or without 0x
ANCHOR_CONTRACT=                      # fill after deploy

SEQUENCER_ADDRESS=0xYOUR_SEQUENCER_ADDRESS
DEADLINE_BLOCKS=500000
BLOCKS_PER_SECOND=1000                # ~1ms blocks; adjust for your chain
DEPLOYER_KEY=0xYOUR_DEPLOYER_KEY
# FULFILL_DELAY=2                     # callback only: 1 if sequencer-integrated, 2 if separate backend
VRF_X1_HI=0x...
VRF_X1_LO=0x...
VRF_X0_HI=0x...
VRF_X0_LO=0x...
VRF_Y1_HI=0x...
VRF_Y1_LO=0x...
VRF_Y0_HI=0x...
VRF_Y0_LO=0x...
```

### 4. Deploy

```bash
cd foundry-project
source ../backend/.env
forge script script/Deploy.s.sol \
  --rpc-url $RPC_URL \
  --broadcast \
  --private-key $DEPLOYER_KEY
```

Copy the deployed `AnchorContract` address into `.env` as `ANCHOR_CONTRACT`.

### 5. Run the VRF backend

**Same-block:**
```bash
cd backend
bun run start:same-block
```

**Callback:**
```bash
cd backend
bun run start:callback
```

Healthy logs look like:
```
[drand] round 27675637 — posting anchor
[drand] round 27675637 tx 0x...
[block] 1042 seed posted tx 0x...
```

---

## Integration guide

### For chain teams and VRF operators

Two deployment options:

**Option A: Sequencer-integrated** — VRF logic runs inside the sequencer process. The sequencer includes `postBlockRandomness` and `fulfillRandomness` txs in each block it produces. Set `FULFILL_DELAY=1`. Ideal for centralized-sequencer chains: zero extra latency, guaranteed tx ordering. Also enables the same-block pattern.

**Option B: Standalone VRF service** — Run the VRF backend as an independent service that watches blocks and submits txs externally. Set `FULFILL_DELAY=2` (default). Works on any EVM chain regardless of sequencer architecture — the backend just needs an RPC endpoint. Only the callback pattern is available in this setup.

Both options use the same contracts. The only difference is `FULFILL_DELAY` and whether the backend controls tx ordering within blocks.

### For dapp developers

#### Same-block pattern

Just read the seed:

```solidity
import {AnchorContract} from "path/to/AnchorContract.sol";

contract MyContract {
    AnchorContract public immutable anchor;

    constructor(address _anchor) {
        anchor = AnchorContract(_anchor);
    }

    function doSomethingRandom() external {
        bytes32 seed = anchor.getBlockSeed(block.number);
        uint256 result = uint256(keccak256(abi.encodePacked(seed, msg.sender)));
        // use result
    }
}
```

> Add per-user entropy (`msg.sender`, nonce, etc.) so multiple users in the same block get different values.

> **Warning:** Same-block is only safe when the consumer is trusted (e.g. a protocol contract updating its own state). If end users can call your function directly and benefit from reverting, use the callback pattern instead.

#### Callback pattern

Inherit `CallbackConsumer` and override `_onFulfill`:

```solidity
import {CallbackConsumer} from "path/to/CallbackConsumer.sol";

contract MyGame is CallbackConsumer {
    mapping(uint256 => address) public requestToPlayer;

    constructor(address _anchor, address _sequencer)
        CallbackConsumer(_anchor, _sequencer) {}

    function play() external returns (uint256 requestId) {
        requestId = requestRandomness();
        requestToPlayer[requestId] = msg.sender;
    }

    function _onFulfill(uint256 requestId, address requester, bytes32 randomness) internal override {
        uint256 result = uint256(randomness) % 6 + 1;
        // handle result
    }
}
```

Flow:
1. User calls `play()` in block N → `RandomnessRequested` event emitted
2. Backend posts `seed[N+1]` when block N+1 arrives
3. Backend calls `fulfillRandomness(requestId)` after `FULFILL_DELAY` blocks
4. `_onFulfill` fires with `keccak256(seed[N+1], requestId, requester)`
5. `RandomnessFulfilled` event emitted — frontend can listen for this

### FULFILL_DELAY explained

| Value | When to use | Why |
|---|---|---|
| `1` | Backend IS the sequencer | Sequencer controls tx ordering — it includes `postBlockRandomness(N+1)` before `fulfillRandomness` in the same block. Seed is guaranteed available. |
| `2` | Backend is a standalone service | Backend submits `postBlockRandomness(N+1)` as an external tx. It needs one block to mine. By block N+2, seed for N+1 is onchain, so fulfill is safe. |

Default is `2`. On fast chains with 1–10ms blocks, the extra block delay is imperceptible to users.

---

## Public verification

Anyone can verify any block's randomness without trusting anyone:

```
1. Call blockRandomness(targetBlock) on AnchorContract → get seed, vrfProof, and drandRound
2. Call drandAnchors(drandRound) → get drandSig
3. Call anchorContract.verifyDrand(drandRound, drandSig)               → must return true
4. Call anchorContract.verifyVRF(drandSig, blockNumber, vrfProof, seed) → must return true
5. seed is confirmed genuine
```

All inputs are in contract storage — no tx calldata lookups needed.

> Use `blockRandomness(targetBlock).drandRound` to get the exact drand round used for that block — not `latestDrandRound`, which changes over time.

---

## Running tests

```bash
cd foundry-project
forge test
```

40 tests total — 29 for `AnchorContract`, 11 for `CallbackConsumer`. Test vectors use real drand quicknet signatures and real BLS VRF proofs.

---

## Local demo (Anvil)

> **Note:** Anvil's default hardfork is Prague — EIP-2537 precompiles are available. No `--hardfork` flag needed.
>
> **Before running:** `AnchorContract.sol` has a strict block check (`blockNumber != block.number`) that doesn't work on Anvil (backend txs mine one block late). Change it to `blockNumber > block.number` for local testing. **Do not ship this to production.**

### Quick steps

```bash
# 1. Start Anvil
anvil --block-time 2

# 2. Generate keys + fill .env (see Quickstart above)
cd backend && bun install && bun run keygen
cp .env.example .env  # fill in values

# 3. Deploy
cd ../foundry-project
source ../backend/.env
forge script script/Deploy.s.sol \
  --rpc-url http://127.0.0.1:8545 --broadcast \
  --private-key $DEPLOYER_KEY
# Copy ANCHOR_CONTRACT address into backend/.env

# 4. Start backend
cd ../backend
bun run start:callback

# 5. Deploy ExampleCallback
cd ../foundry-project
BYTECODE=$(forge inspect src/callback/ExampleCallback.sol:ExampleCallback bytecode)
CONSTRUCTOR=$(cast abi-encode "constructor(address,address)" $ANCHOR_CONTRACT 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 | cut -c3-)
cast send --rpc-url http://127.0.0.1:8545 \
  --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 \
  --create "${BYTECODE}${CONSTRUCTOR}"

# 6. Roll dice (use Anvil account #1, NOT account #0 which the backend uses)
cast send --rpc-url http://127.0.0.1:8545 \
  --private-key 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d \
  <EXAMPLE_CALLBACK> "rollDice()"

# 7. Check result (~4-6s later)
cast call <EXAMPLE_CALLBACK> "results(uint256)" 0 --rpc-url http://127.0.0.1:8545
# Returns 1-6
```

> **Anvil gotcha:** The backend and `cast send` must use **different accounts**. The backend uses account #0 for all its txs (anchors, seeds, fulfills). If you also send user txs from account #0, they'll collide on nonces and txs will be silently dropped. Use account #1 (`0x70997970...`, key `0x59c6995e...`) for user interactions.

---

## Security notes

| | |
|---|---|
| VRF private key | Keep in an HSM. Compromise means predictable seeds. Rotate via `rotateVRFKey(newPubKey)`. |
| VRF provider withholding | Provider can refuse to post anchors or seeds (liveness attack). Cannot produce false proofs — only valid proofs are accepted onchain. Mitigate with slashing/penalties or redundant providers. |
| Same-block revert attack | VRF backend knows seed before user txs. Use callback pattern for adversarial users. |
| Single VRF key | Permissioned but verifiable — provider can withhold but cannot manipulate. Acceptable when liveness guarantees exist. |
| Pectra dependency | EIP-2537 required. Verify your chain supports it before deploying. |
