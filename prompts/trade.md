# Trade

Read what a swap can cost and what it must return. This module reads bytes. It never uses the network, a key or storage.

Recognize the Uniswap V2, V3 and Universal routers, 1inch, KyberSwap, MetaMask Swaps and 0x AllowanceHolder, by address. Report the largest amount that can leave the wallet, the smallest amount that must arrive, every other address that is paid, and any Permit2 signature inside the data. Report a part that the router supports and this module does not as unread. Return nothing for any other contract.

Some contracts ask for an asset and do not check that it arrives. Mark those terms, so that nobody reads the amount as an enforced minimum.

## Tests first

Decode published calldata for each router. Check that a fee lowers the minimum, that a command which may fail guarantees nothing, and that the router's own address is not a recipient. Damaged or random calldata must return an error or a bounded result, and must never crash.

## Implementation

Implement src/trade.zig in Zig 0.17.1. Every number is a bound that the router enforces. When a bound is not certain, leave it empty. A payment or a gain can also be one numbered collectible. The order module uses the same terms and the same ABI reader. Keep the position of each embedded signature so that a practice wallet can replace it.
