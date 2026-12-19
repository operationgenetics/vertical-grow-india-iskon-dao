// SPDX-License-Identifier: AGPL-3.0
pragma solidity ^0.8.24;

import "../libraries/Wots.sol";

/// @dev Test-only harness; never deployed in production.
contract WotsHarness {
    function verify(bytes32 messageHash, bytes calldata signature, bytes calldata publicKey) external pure returns (bool) {
        return Wots.verify(messageHash, signature, publicKey);
    }

    function params() external pure returns (uint256 len, uint256 bytesPerKey) {
        return (67, Wots.signatureLength());
    }
}
