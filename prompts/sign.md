# Sign

Guard exact wei amounts and EIP-55 addresses. Protect secrets in macOS Keychain. Verify local ML-DSA-65 approval and secp256k1 Ethereum transactions separately.

## Tests first

Check the smallest unit and reject exponent notation without accessing Keychain.

## Implementation

Implement src/sign.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
Expose a disposable practice account that signs a digest for one rehearsal. Keep its key in memory, clear it afterwards and never write it to the Keychain. Return KeychainNeedsMacOS on other systems.
