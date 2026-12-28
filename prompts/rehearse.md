# Rehearse

Run a request against current Ethereum contracts with a disposable practice wallet, then use the permission it leaves behind. Report what the spender could take later, whether money that arrives afterwards is covered, and what ends the permission.

`eth_simulateV1` runs every step in one discarded simulation. Nothing is signed with a stored key and nothing is broadcast. The practice key exists in memory for one rehearsal. It has never held funds.

For a swap, give the practice wallet the tokens and approvals that a site asks for first. Compare the result with the minimum that the router enforces, and test that minimum by raising it until the trade fails. Say when the result goes to another address, when almost any price is accepted, when a bought token borrows the name of a known one, when a promised asset does not arrive, and when an approval outlives the trade. Count a plain transfer in the same request as money that leaves, and add up the minimums of trades for one asset. For a marketplace order, state what leaves, the lowest amount that reaches the signer, who else is paid and until when anybody can accept it. Call an order that brings the signer nothing a gift. Give every order in a bulk signature its own line, and never call a sale from an unreadable list checked. A cart states its total and that a missing item is skipped. Somebody else's order cannot be cancelled. For an order of tokens, ask Uniswap's quoter and v2 router what the same tokens bring now, and call a minimum of less than four fifths of that far below the price. When the pool is too small for the whole order, use its rate for a thousandth of it. Say so when there is no price. A transaction that places an order must first be accepted in a run. Without a network, name every trade and every share that the request itself reveals.

## Tests first

Replay recorded Ethereum replies and check each step from balances, not from a call's success flag. Check that an exact limit holds, an unlimited approval reaches later deposits, an approval of zero ends access, and a signed permit survives an approval of zero. Check that an approval which a trade uses up is refused afterwards, and that a token which logs an old approval again adds no permission. A failed or skipped step must never be described as safe.

## Implementation

Implement src/rehearse.zig in Zig 0.17.1. Accept any client with a `call` method so that the recorded example and the network share one path. Discover permissions from emitted events as well as calldata. State what was not tested.
