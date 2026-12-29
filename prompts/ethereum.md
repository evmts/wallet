# Ethereum

Index Ethereum token logs and known ERC-4337 EntryPoints per address with reorg overlap. Explore block, receipt, address or UserOp. Use mainnet Uniswap v2 and v3, Compound III USDC, ETH transfers and WETH9 deposits.

## Tests first

Reject invalid addresses before querying the network.

## Implementation

Implement src/ethereum.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries. Read balances at the chain head, because nodes prune old state. Never record blocks as indexed when a local node has no receipts for them.
On a local node, skip genuinely empty blocks when checking the receipt boundary. An absent block body or missing first receipt must leave the history cursor unchanged.
