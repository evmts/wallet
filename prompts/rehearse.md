# Rehearse

Run a request against current Ethereum contracts with a disposable practice wallet, then use the permission it leaves behind. Report what the spender could take later, whether money that arrives afterwards is covered, and what ends the permission.

`eth_simulateV1` runs every step in one discarded simulation. Nothing is signed with a stored key and nothing is broadcast. The practice key exists in memory for one rehearsal. It has never held funds.

## Tests first

Replay recorded Ethereum replies and check each step from balances, not from a call's success flag. Check that an exact limit holds, an unlimited approval reaches later deposits, an approval of zero ends access, and a signed permit survives an approval of zero. A failed or skipped step must never be described as safe.

## Implementation

Implement src/rehearse.zig in Zig 0.17.1. Accept any client with a `call` method so that the recorded example and the network share one path. Discover permissions from emitted events as well as calldata. State what was not tested.
