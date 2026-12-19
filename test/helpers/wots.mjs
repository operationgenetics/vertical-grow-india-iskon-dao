import { ethers } from "ethers";

// WOTS parameters must match contracts/libraries/Wots.sol
export const WOTS_LEN = 67;
export const WOTS_ELEM = 32;
export const WOTS_PK_LEN = WOTS_LEN * WOTS_ELEM; // 2144
export const ECDSA_LEN = 65;
export const HYBRID_LEN = 3 * WOTS_PK_LEN + ECDSA_LEN; // 6497

const hex32 = (n) => ethers.zeroPadValue(ethers.toBeHex(n), 32);

/** Apply `steps` keccak256 iterations to a 32-byte value. */
export function chain(start, steps) {
  let h = start;
  for (let i = 0; i < steps; i++) h = ethers.keccak256(ethers.concat([h]));
  return h;
}

/** Derive the 67 secret-key elements from a 32-byte seed. */
export function deriveSk(seed) {
  return Array.from({ length: WOTS_LEN }, (_, i) => ethers.keccak256(ethers.concat([seed, hex32(i)])));
}

/** Build a WOTS keypair. Returns hex strings for the full public key and the secret elements. */
export function generateWots(seed = ethers.randomBytes(32)) {
  const sk = deriveSk(seed);
  const pkElements = sk.map((s) => chain(s, 15));
  const pubkey = ethers.concat(pkElements);
  return { seed, sk, pubkey, pubkeyHash: ethers.keccak256(pubkey) };
}

/** Base-16 digit array (64 digits) plus checksum digits for a 32-byte message hash. */
export function digits(messageHash) {
  const bytes = ethers.getBytes(messageHash);
  if (bytes.length !== 32) throw new Error("messageHash must be 32 bytes");
  const d = [];
  let sum = 0;
  for (const b of bytes) {
    const hi = b >> 4;
    const lo = b & 0x0f;
    d.push(hi, lo);
    sum += 15 - hi + (15 - lo);
  }
  return [...d, (sum >> 8) & 0x0f, (sum >> 4) & 0x0f, sum & 0x0f];
}

/** Create a WOTS signature over a 32-byte message hash. */
export function signWots(messageHash, sk) {
  const d = digits(messageHash);
  return ethers.concat(sk.map((s, i) => chain(s, d[i])));
}

/** Verify a WOTS signature locally (mirrors the on-chain implementation). */
export function verifyWots(messageHash, signature, pubkey) {
  const sig = ethers.getBytes(signature);
  const pk = ethers.getBytes(pubkey);
  if (sig.length !== WOTS_PK_LEN || pk.length !== WOTS_PK_LEN) return false;
  const d = digits(messageHash);
  for (let i = 0; i < WOTS_LEN; i++) {
    const sigElem = ethers.hexlify(sig.slice(i * 32, (i + 1) * 32));
    const pkElem = ethers.hexlify(pk.slice(i * 32, (i + 1) * 32));
    if (chain(sigElem, 15 - d[i]) !== pkElem) return false;
  }
  return true;
}

/**
 * Build the hybrid payload expected by the DAO:
 *   WOTS sig over digest (2144) || current pk (2144) || NEXT pk (2144) || ECDSA over digest (65)
 * where digest = keccak256(messageHash || keccak256(nextPk)). Publishing the next key rotates the
 * stored key commitment after each action, guaranteeing every WOTS key is used exactly once.
 */
export async function makeHybrid(messageHash, keypair, nextKeypair, signer) {
  const nextKeyHash = ethers.keccak256(nextKeypair.pubkey);
  const digest = ethers.keccak256(ethers.solidityPacked(["bytes32", "bytes32"], [messageHash, nextKeyHash]));
  const ecdsa = await signer.signMessage(ethers.getBytes(digest));
  return ethers.concat([signWots(digest, keypair.sk), keypair.pubkey, nextKeypair.pubkey, ecdsa]);
}
