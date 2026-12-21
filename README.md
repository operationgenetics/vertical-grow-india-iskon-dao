# Vertical Grow India ISKCON DAO

An off-grid, nonprofit DAO on **Arbitrum One** that holds OBS (18-decimal ERC20) in a vault and only releases
funds for ISKCON off-grid vertical-grow / battery / atmospheric-water / temple facilities. Funds stay locked
until the OBS bonding curve reports **5 BILLION DAI**, then a robot can disburse at most once every **60 days**
through an approved weighted-vote proposal.

## Production status

| Area | State |
|---|---|
| Contract | Compiles with optimizer + `viaIR`; runtime bytecode **22,087 bytes** (EIP-170 limit 24,576) |
| Hardhat tests | **28 passing** (`npm test`) |
| Foundry tests | **Not run in latest environment** (`forge` not installed); suite updated for the no-master model |
| End-to-end on-chain simulation | **Passing** (`npm run simulate`, Anvil JSON-RPC chain) |
| External security audit | **NOT DONE — required before mainnet** |

The code is testnet-ready and simulation-verified. Do not deploy with real funds before an independent audit
is complete. The Foundry suite could not be run in the latest environment (`forge` not installed); the
Hardhat suite and the Anvil simulation were run and pass.

## Security model (what is actually enforced)

Every treasury action requires **both** halves of a hybrid signature:

1. **Post-quantum (WOTS):** a Winternitz one-time signature (`w = 16`, `len = 67`, 2144-byte key) verified
   on-chain by `contracts/libraries/Wots.sol` over keccak256. Only a **32-byte commitment** to the public key
   is stored on-chain; no biometric data ever is.
2. **Classical (secp256k1):** an ECDSA `personal_sign` over the same digest, recovering to the configured
   robot address. `msg.sender` and the monotonic nonce are inside the signed message, so signatures cannot be
   front-run or replayed.

**One-time-key guarantee:** every signed payload publishes the *next* WOTS public key. The digest commits to
it, verification checks it, and the contract installs its hash after a successful action. Each WOTS key is
therefore used exactly once — rotating keys is automatic and continues even after the final immutable lock.

**Payload layout (6,497 bytes):** `WOTS sig (2144) || current pk (2144) || next pk (2144) || ECDSA (65)`.

Key-management controls:
- **No master controller and no admin role.** The only privileged address is `PQC_SETUP_CONTROLLER`, a
  hardcoded constant (`0xaF57…B8e`) that cannot be transferred or replaced. It may only set/rotate the
  robot/MCU address and WOTS keys, then revoke updates. It cannot admit members, pause spending, sweep ETH,
  or change itself.
- `revokeRobotConfigUpdates()` requires a **7-day delay** after the last config change and permanently locks
  the robot address and both WOTS keys.
- Membership is open (`joinDAO()`), with 100 LP per 30-day bucket. There is no pause and no ETH recovery.
- ETH is rejected and cannot be recovered if forced in via `selfdestruct`.
- The external `PqcwotsVerifier` at `0x5158…E4588` is **informational only** (`obsWotsVerifier()` /
  `isVerifierConnectedToOBS()`). Its `verify` endpoint reverts on Arbitrum for ordinary inputs, so it is
  deliberately **not** in the authorization path. The on-chain `Wots` library is the real verifier.

## Quick start

```bash
npm install
npm run compile
npm test                 # Hardhat: 28 tests
npm run test:forge       # Foundry tests (needs forge; foundry.toml is provided)
npm run simulate         # Full lifecycle on a local Anvil chain
npm run keys             # Generate a WOTS keypair for the robot / DAO / key chain
```

## Key generation and the key chain

`node scripts/gen-wots.mjs` prints a 2144-byte WOTS public key, its keccak256 commitment, the 32-byte seed
that derives all 67 secret chain elements, and a sample ECDSA robot wallet.

- Keep seeds and private keys **offline / in an HSM**; only public keys or their hashes go on-chain.
- Generate a **chain** of WOTS keypairs for the robot. `setupRoomieRobotAndLock()` installs the first key's
  hash; every disbursement consumes the current key and publishes the next. Pre-generate enough keys for the
  expected lifetime of the robot (one per disbursement; a disbursement can happen at most every 60 days).
- Same for the DAO attestation key: `updateDaoPqcPublicKey()` installs the first hash; each
  `executePqcSecuredDaoAction()` rotates it.

## Deployment (Arbitrum One, chainId 42161)

```bash
export DAO_WOTS_PUBKEY=0x...        # 2144-byte initial DAO WOTS public key (required)
export WALLETCONNECT_PROJECT_ID=... # optional; a public fallback project id is used
npm run deploy
```

The script compiles from source (never trusts committed artifacts), forces the wallet onto Arbitrum One,
sends the deploy transaction via WalletConnect/MetaMask mobile, waits for the receipt, runs
`verifyDeployment()` (addresses, fixed setup controller, WOTS params, verifier binding, locked funds, 5B goal),
and writes a record under `deployments/`. No private key is ever read from disk or printed.

Post-deploy steps, from the hardcoded `PQC_SETUP_CONTROLLER` wallet:
1. `setupRoomieRobotAndLock(robotAddress, firstWotsPubkey)` — stores only its hash.
2. Wait **7+ days**, then `revokeRobotConfigUpdates()`.
3. `checkAndUnlockFunds()` becomes callable by anyone once OBS `totalDaiCollected() >= 5e27`.
4. Any wallet can `joinDAO()`; members create proposals, and disbursements link to an approved proposal.

## Governance and disbursement rules (on-chain)

- Membership is **permissionless**: any wallet calls `joinDAO()` once and claims 100 LP per 30-day bucket.
  There is no approval step and no admin who can admit or remove members.
- **Sybil caveat:** because anyone can join and every wallet gets 100 LP per bucket, one person can create
  many wallets to influence votes. This is the accepted cost of having no gatekeeper; communicate it in the
  UI copy rather than promising one-person-one-vote.
- 100 LP issued per 30-day accounting bucket (not calendar month ends); 50 LP to propose; voting consumes the
  member's entire remaining monthly weight 1:1.
- Proposal must pass the mission keyword / allowed-ingredient check; a disbursement must link to a proposal
  whose vote passed, whose deadline elapsed, and whose budget covers the amount.
- Facility tag must be in the hardcoded off-grid allowlist; `missionLog` must reference mission keywords or
  an allowed ingredient. Exactly one disbursement per 60 days.

## Event topic layout (indexers / backend)

`indexed` flags are **not** part of an event's topic0 hash. `ProposalCreated` and `Voted` share their
signatures with the corral events, so an indexer that resolves a different ABI (different indexed flags)
will mis-decode them. Decode by **topic position**, using the same topic-layout approach as corral:

| Event | topic0 | topics[1] | topics[2] | data (`abi.encode`) |
|---|---|---|---|---|
| `ProposalCreated` | `0x6b04e3d1…` | `proposalId` (uint256) | `proposer` (address) | `string description, uint256 budget, uint256 deadline, uint256 costPaid` |
| `Voted` | `0x7c2de587…` | `proposalId` (uint256) | `voter` (address) | `bool support, uint256 weight` |

`scripts/decode-events.mjs` is a reference implementation (no ABI lookup by topic0):

```bash
npm run decode:events -- --self-test                                   # verify the two layouts
RPC_URL=https://arb1.arbitrum.io/rpc npm run decode:events -- <txHash> [daoAddress]
```

The `Voted` signature is identical to corral's. An `Unresolved_22e2e12d(uint256,uint256,uint256)` topic may
still show up in a shared log feed; it is **not** emitted by this contract (none of its 18 events have that
topic0), so the ISKCON indexer can skip it rather than forcing it into the proposal-creation ABI.

## Known limitations / remaining pre-mainnet work

- **Independent audit is mandatory.** Runtime bytecode is 22,087 bytes (2,489 bytes under the EIP-170 limit),
  so there is limited room to add features or fixes.
- **Residual privilege:** `PQC_SETUP_CONTROLLER` is a single hardcoded EOA that can rotate the MCU address and
  WOTS keys until `revokeRobotConfigUpdates()` is called. It has no other powers and cannot be replaced.
  After revoke, no one can recover a compromised robot key, but the WOTS key chain still rotates per action.
- **Sybil risk:** open membership plus equal LP grants means many wallets can be created by one person.
- **30-day buckets** approximate months; `getCurrentMonth()` documents this.
- The mission rules (dorms, pool, meditation, ingredients) are string constants enforced by keyword
  matching — they are commitments/attestations, not physical enforcement. Physical compliance relies on the
  robot and the ISKCON operators.
- `executePqcSecuredDaoAction()` records an authenticated, nonce-bound action hash (attestation only); it
  does not execute arbitrary calls or move funds.
- Verify the OBS token implementation at `0x57f7…Ec4A` and the verifier at `0x5158…E4588` again before
  deploy; the bonding-curve unlock depends on `totalDaiCollected()`.
- The existing deployment record (`deployments/arbitrumOne-1797712890016.json`) is historical: the already
  deployed instance still embeds the former token/verifier addresses. Redeploy for the addresses above.

## License

AGPL-3.0.
