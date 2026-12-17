# Probe

Provide an explicit read-only Ethereum probe against a public WETH contract, never a user database.

## Tests first

Reject insecure remote endpoints before network access.

## Implementation

Implement src/probe.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
