# Explain

Turn a pasted wallet request into facts about what happens now and what permission stays afterwards. This module reads bytes. It never uses the network, a key or storage.

Accept a transaction object, an `eth_sendTransaction`, `wallet_sendCalls` or `eth_signTypedData_v4` request, and EIP-712 typed data. Recognize ERC-20 approvals and transfers, collection approvals, Permit2, ERC-2612 and DAI permits and EIP-7702 delegations. Let the trade module read swaps on routers that it knows, and the order module read marketplace orders. Report anything else as unread. Never guess. When a later call replaces an approval, keep the last one and list the earlier one apart.

A smart account can send a batch to itself with ERC-7821 `execute` or with `executeBatch`. Read each inner call, and keep the outer call as the one that runs. The sender is then the account. The zero address inside a batch means the account too. Do not read a batch that another address sends, a mode that ignores failures, or more than 16 calls.

Recognize a deposit to the Relay bridge and to Ethereum's staking contract by address. A Relay deposit names who is credited and an order number, and nothing about what arrives. A stake names withdrawal credentials: kinds 1 and 2 hold an address, kind 0 the hash of a key.

## Tests first

Decode every supported permission from published calldata and typed data. Reject a request for another chain, conflicting `data` and `input`, duplicate keys, dirty address words, short calldata and changed typed data fields. A request that cannot be read must never produce a clear result.

## Implementation

Implement src/explain.zig in Zig 0.17.1. Compute selectors from their signatures. Treat every field in the request as hostile text. Keep addresses in full so that a person can compare them.

A bulk signature whose orders name different signers has its own error. The address of OpenSea's zone has the name OpenSea. A signed swap does not name its signer, so take the address that the site sends next to the message. For a signed swap, the app is the contract whose traders fill it. Read an order that a transaction places only when that call is alone.

Read every ERC-721 and ERC-1155 transfer, with the item, the amount, the owner and the receiver. The bytes of `transferFrom` are the same for an amount and an item, so mark it as either.
