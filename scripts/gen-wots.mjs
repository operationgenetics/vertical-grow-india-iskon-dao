import { ethers } from "ethers";
import { generateWots } from "../test/helpers/wots.mjs";

// Generates a WOTS keypair for the DAO (hybrid PQC half) and an optional robot ECDSA key.
// Never print or store the secret on-chain. Keep the seed offline/HSM-only in production.
const kp = generateWots();
const ecdsaWallet = ethers.Wallet.createRandom();

console.log("=== WOTS (post-quantum) keypair ===");
console.log("WOTS public key (2144 bytes, pass to setupRoomieRobotAndLock / updateDaoPqcPublicKey):");
console.log(kp.pubkey);
console.log("WOTS public key hash (keccak256, stored on-chain):", kp.pubkeyHash);
console.log("WOTS SEED — KEEP OFFLINE / HSM ONLY (derives all 67 secret chain keys):");
console.log(ethers.hexlify(kp.seed));

console.log("\n=== Classical ECDSA robot key (optional, for local testing) ===");
console.log("Robot address:", ecdsaWallet.address);
console.log("Robot private key — KEEP OFFLINE / HSM ONLY:", ecdsaWallet.privateKey);
