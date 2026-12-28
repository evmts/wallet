# Rehearse

Run a request against current Ethereum contracts with a disposable practice wallet, then use the permission it leaves behind. Report what the spender could take later, whether money that arrives afterwards is covered, and what ends the permission.

`eth_simulateV1` runs every step in one discarded simulation. Nothing is signed with a stored key and nothing is broadcast. The practice key exists in memory for one rehearsal. It has never held funds.

For a swap, give the practice wallet the tokens and approvals that a site asks for first. Compare the result with the minimum that the router enforces, and test that minimum by raising it until the trade fails. Say when the result goes to another address, when almost any price is accepted, when a bought token borrows the name of a known one, when a promised asset does not arrive, and when an approval outlives the trade. Count a plain transfer in the same request as money that leaves, and add up the minimums of trades for one asset. For a marketplace order, state what leaves, the lowest amount that reaches the signer, who else is paid and until when anybody can accept it. Call an order that brings the signer nothing a gift. Give every order in a bulk signature its own line, and never call a sale from an unreadable list checked. A cart states its total and that a missing item is skipped. Somebody else's order cannot be cancelled. For an order of tokens, ask Uniswap's quoter and v2 router what the same tokens bring now, and call a minimum of less than four fifths of that far below the price. When a signed swap also pays others, show their part of the result. When the pool is too small for the whole order, use its rate for a thousandth of it. Say so when there is no price. A transaction that places an order must first be accepted in a run. Without a network, name every trade and every share that the request itself reveals.

A transfer of an item names the item and the receiver. If the contract does not log that the item moved, it did something else, so do not call it checked. When the sender moves somebody else's assets, say whose. An order that already ended is never described as live, and a message for another signer than the given address says so. A price of almost nothing for an item is called out.

For a mint, count the items that arrive and say that the mint contract does not check them. Offer no lower limit for an approval inside a batch, because Field cannot rewrite those bytes.

A bridge deposit or a stake depends on something outside the transaction, so it is never fine. Say what the request leaves open. When the credit or the withdrawals go to another known address, call it out. When the sender is unknown, ask the person to check the address. An existing validator keeps its first withdrawal address, so say that too.

## Tests first

Replay recorded Ethereum replies and check each step from balances, not from a call's success flag. Check that an exact limit holds, an unlimited approval reaches later deposits, an approval of zero ends access, and a signed permit survives an approval of zero. Check that an approval which a trade uses up is refused afterwards, and that a token which logs an old approval again adds no permission. A failed or skipped step must never be described as safe.

## Implementation

Implement src/rehearse.zig in Zig 0.17.1. Accept any client with a `call` method so that the recorded example and the network share one path. Discover permissions from emitted events as well as calldata. State what was not tested.
