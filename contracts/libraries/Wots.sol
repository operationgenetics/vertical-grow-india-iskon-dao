// SPDX-License-Identifier: AGPL-3.0
pragma solidity ^0.8.24;

/**
 * @title Wots
 * @notice Self-contained Winternitz one-time signature (WOTS) verification over keccak256.
 * @dev Parameters: n = 32 bytes, w = 16, len1 = 64 (two base-16 digits per message byte),
 *      len2 = 3 (checksum base-16 digits, max 960 = 0x3c0), len = 67, signature/public-key = 2144 bytes.
 *
 *      This is a genuine hash-based (post-quantum secure against Shor's algorithm) signature
 *      scheme. It is used as the PQC half of the DAO's hybrid authorization: a disbursement
 *      requires BOTH a valid WOTS signature bound to the stored PQC public-key commitment
 *      AND a classical secp256k1 ECDSA signature from the configured robot/master address.
 *
 *      One-time use is enforced by the DAO's monotonically increasing nonces: a WOTS key pair
 *      is only ever used to sign one message hash (nonce-bound).
 */
library Wots {
    uint256 internal constant N = 32;
    uint256 internal constant W = 16;
    uint256 internal constant LEN1 = 64;
    uint256 internal constant LEN2 = 3;
    uint256 internal constant LEN = 67;
    uint256 internal constant ELEM = 32;
    uint256 internal constant SIG_LEN = LEN * ELEM; // 2144

    function signatureLength() internal pure returns (uint256) {
        return SIG_LEN;
    }

    /// @dev Iterate a hash chain `steps` times. steps <= 15 for verification.
    function _chain(bytes32 start, uint256 steps) internal pure returns (bytes32 h) {
        h = start;
        for (uint256 i = 0; i < steps; ++i) {
            h = keccak256(abi.encodePacked(h));
        }
    }

    /**
     * @notice Verify a WOTS signature over `messageHash` against `publicKey`.
     * @param messageHash 32-byte digest that was signed (already nonce-bound by the caller).
     * @param signature LEN*32 bytes: H^a_i(sk_i) for each chain i.
     * @param publicKey LEN*32 bytes: H^15(sk_i) for each chain i.
     * @return true only if every chain verifies.
     */
    function verify(
        bytes32 messageHash,
        bytes calldata signature,
        bytes calldata publicKey
    ) internal pure returns (bool) {
        if (signature.length != SIG_LEN || publicKey.length != SIG_LEN) return false;
        if (messageHash == bytes32(0)) return false;

        // 64 base-16 digits from the 32-byte message hash, most significant nibble first.
        uint256 m = uint256(messageHash);
        uint256[64] memory digits;
        uint256 sum;
        for (uint256 j = 0; j < 32; ++j) {
            uint256 b = (m >> (8 * (31 - j))) & 0xff;
            uint256 hi = b >> 4;
            uint256 lo = b & 0x0f;
            digits[2 * j] = hi;
            digits[2 * j + 1] = lo;
            sum += (15 - hi) + (15 - lo);
        }

        // Checksum: sum(max 960 = 0x3c0) encoded as 3 base-16 digits, big-endian.
        uint256[3] memory checksum;
        checksum[0] = (sum >> 8) & 0x0f;
        checksum[1] = (sum >> 4) & 0x0f;
        checksum[2] = sum & 0x0f;

        for (uint256 i = 0; i < LEN; ++i) {
            uint256 a = i < LEN1 ? digits[i] : checksum[i - LEN1];
            bytes32 sigElem;
            bytes32 pkElem;
            assembly {
                sigElem := calldataload(add(signature.offset, mul(i, ELEM)))
                pkElem := calldataload(add(publicKey.offset, mul(i, ELEM)))
            }
            if (_chain(sigElem, 15 - a) != pkElem) return false;
        }
        return true;
    }
}
