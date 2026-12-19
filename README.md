# Vertical Grow India ISKCON DAO

An off-grid, nonprofit DAO on **Arbitrum One** that holds OBS (18-decimal ERC20) in a vault and only releases
funds for ISKCON off-grid vertical-grow / battery / atmospheric-water / temple facilities. Funds stay locked
until the OBS bonding curve reports **5 BILLION DAI**, then a robot can disburse at most once every **60 days**
through an approved weighted-vote proposal.

## Production status

| Area | State |
|---|---|
| Contract | Compiles with optimizer + `viaIR`; runtime bytecode **24,103 bytes** (EIP-170 limit 24,576) |
| Hardhat tests | **28 passing** (`npm test`) |
| Foundry tests | **12 passing** (`npm run test:forge`) |
| End-to-end on-chain simulation | **Passing** (`npm run simulate`, Anvil JSON-RPC chain) |
| External security audit | **NOT DONE — required before mainnet** |

The code is testnet-ready and simulation-verified. Do not deploy with real funds before an independent audit
and the operational controls below are in place.

## Security model (what is actually enforced)

Every treasury action requires **both** halves of a hybrid signature:

1. **Post-quantum (WOTS):** a Winternitz one-time signature (`w = 16`, `len = 67`, 2144-byte key) verified
   on-chain by `contracts/libraries/Wots.sol` over keccak256. Only a **32-byte commitment** to the public key
   is stored on-chain; no biometric data ever is.
2. **Classical (secp256k1):** an ECDSA `personal_sign` over the same digest, recovering to the configured
   robot address (or master controller for DAO attestations). `msg.sender` and the monotonic nonce are inside
   the signed message, so signatures cannot be front-run or replayed.

**One-time-key guarantee:** every signed payload publishes the *next* WOTS public key. The digest commits to
it, verification checks it, and the contract installs its hash after a successful action. Each WOTS key is
therefore used exactly once — rotating keys is automatic and continues even after the final immutable lock.

**Payload layout (6,497 bytes):** `WOTS sig (2144) || current pk (2144) || next pk (2144) || ECDSA (65)`.

Key-management controls:
- Master controller can be a multisig Safe (injected at deploy) and supports a **delayed two-step transfer**
  (queue → 2-day delay → accept) for lost/compromised-key recovery.
- `revokeRobotConfigUpdates()` requires a **7-day delay** after the last config change before the contract
  becomes irreversible.
- `setDisbursementsPaused(true)` lets the master halt spending while config is still updatable.
- ETH is rejected; `sweepETH()` recovers ETH forced in via `selfdestruct`.
- The external `PqcwotsVerifier` at `0x13C5…0c92` is **informational only** (`obsWotsVerifier()` /
  `isVerifierConnectedToOBS()`). Its `verify` endpoint reverts on Arbitrum for ordinary inputs, so it is
  deliberately **not** in the authorization path. The on-chain `Wots` library is the real verifier.

## Quick start

```bash
npm install
npm run compile
npm test                 # Hardhat: 28 tests
npm run test:forge       # Foundry: 12 tests (needs forge; foundry.toml is provided)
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
export MASTER_CONTROLLER=0x...      # optional; defaults to 0xaF57...B8e (use a Safe in production)
export WALLETCONNECT_PROJECT_ID=... # optional; a public fallback project id is used
npm run deploy
```

The script compiles from source (never trusts committed artifacts), forces the wallet onto Arbitrum One,
sends the deploy transaction via WalletConnect/MetaMask mobile, waits for the receipt, runs
`verifyDeployment()` (addresses, master, WOTS params, verifier binding, locked funds, 5B goal), and writes a
record under `deployments/`. No private key is ever read from disk or printed.

Post-deploy steps, from the master controller:
1. `setupRoomieRobotAndLock(robotAddress, firstWotsPubkey)` — stores only its hash.
2. Wait **7+ days**, then `revokeRobotConfigUpdates()`.
3. `checkAndUnlockFunds()` becomes callable by anyone once OBS `totalDaiCollected() >= 5e27`.
4. Members (master-approved) create proposals; disbursements link to an approved, executed proposal.

## Governance and disbursement rules (on-chain)

- Membership is closed by default; master approves each address (`approveMember`), or may open it with
  `setMembershipOpen(true)` (not recommended).
- 100 LP issued per 30-day accounting bucket (not calendar month ends); 50 LP to propose; voting consumes the
  member's entire remaining monthly weight 1:1.
- Proposal must pass the mission keyword / allowed-ingredient check; a disbursement must link to a proposal
  whose vote passed, whose deadline elapsed, and whose budget covers the amount.
- Facility tag must be in the hardcoded off-grid allowlist; `missionLog` must reference mission keywords or
  an allowed ingredient. Exactly one disbursement per 60 days.

## Known limitations / remaining pre-mainnet work

- **Independent audit is mandatory.** Bytecode is close to the EIP-170 ceiling; further features may not fit.
- **Master centralization:** the master controls membership, keys and pause. Deploy it as a multisig Safe;
  after the final revoke, membership/pause can no longer be changed and the master cannot recover a
  compromised robot key — but the WOTS key chain still rotates automatically.
- **30-day buckets** approximate months; `getCurrentMonth()` documents this.
- **Governance is deliberately permissioned** (501(c)(7) club model), not a fully open DAO.
- The mission rules (dorms, pool, meditation, ingredients) are string constants enforced by keyword
  matching — they are commitments/attestations, not physical enforcement. Physical compliance relies on the
  robot and the ISKCON operators.
- `executePqcSecuredDaoAction()` records an authenticated, nonce-bound action hash (attestation only); it
  does not execute arbitrary calls or move funds.
- Verify the OBS token implementation at `0x0EBa…9eAc8` and the verifier at `0x13C5…0c92` again before
  deploy; the bonding-curve unlock depends on `totalDaiCollected()`.

## License

AGPL-3.0.
