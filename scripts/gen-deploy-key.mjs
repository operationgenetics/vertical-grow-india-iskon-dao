import { writeFileSync, mkdirSync } from "fs";
import { generateWots } from "../test/helpers/wots.mjs";

// Generates the initial DAO WOTS key for deployment. The seed is written to a local,
// git-ignored file and is NEVER printed. Back this up in an HSM/offline vault before use.
const kp = generateWots();
mkdirSync("secrets", { recursive: true });
writeFileSync("secrets/dao-wots-key.json", JSON.stringify({
  createdAt: new Date().toISOString(),
  publicKey: kp.pubkey,
  publicKeyHash: kp.pubkeyHash,
  seed: Buffer.from(kp.seed.slice(2), "hex").toString("hex"),
}, null, 2), { mode: 0o600 });

console.log(kp.pubkey);
