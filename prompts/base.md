# Base

Index Base token logs and known ERC-4337 EntryPoints per address with reorg overlap. Explore block, receipt, address or UserOp. Support quotes, positions, transfer and wrapping.

## Tests first

Reject invalid addresses before querying the network.

## Implementation

Implement src/base.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
