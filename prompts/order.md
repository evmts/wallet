# Order

Read what a marketplace order gives away and what it must bring. This module reads bytes and signed messages. It never uses the network, a key or storage.

Recognize Seaport 1.5 and 1.6 by address, name and version. Read a signed order or a bulk tree of orders, a call that accepts one order, a cart that accepts many, and a call that cancels orders. Seaport hashes the exact types, so a message whose types differ in any way is not an order. Return nothing for it.

Recognize a CoW Protocol order by the settlement contract, name, version and exact types, and its ETH contract by address and `createOrder`. Sites write contract addresses with a checksum, so compare them in one form. The message names no signer, and the zero address as receiver means the signer. A sell order fixes what leaves, and a buy order fixes what arrives. Balances inside the Balancer vault are a different promise, so return nothing for them. The ETH contract refuses any amount of ETH other than the sell amount plus the fee.

Recognize a UniswapX V2 Dutch order by Permit2, the exact types and the V2 reactor. The reactor builds the permit from the order, so the token, amount, nonce, deadline and reactor must be the same in both. Its cosigner can only improve the amounts, so the lower end of each output is a promise.

Recognize a mint on OpenSea's SeaDrop contract by address. It pays the ETH that comes with the call and asks a collection for a number of new items. SeaDrop does not check that they arrive, so mark the trade as asking only. The zero address as minter means the sender.

## Tests first

Use orders that were filled on Ethereum and whose hash matches the receipt. Check the signer, the item, the lowest amount that reaches the signer and the full price for a buyer. Check that an offer for any item takes its item number from the call, and that a fee on an accepted offer comes out of the payment. Each order in a cart takes the item number that names its own position. A cart skips an order that somebody else already took, so mark its trades as uncertain. Damaged calls must return an error or a bounded result, and must never crash.

## Implementation

Implement src/order.zig in Zig 0.17.1. An amount can change over time, so keep its lowest and highest value. The conduit controller derives the address of the contract that moves assets from the conduit key, so compute it for every key. For a restricted order, keep the zone that must approve whoever accepts. An accepted order is a trade: return it in the terms of the trade module.
