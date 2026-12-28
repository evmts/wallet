# Work

Keep blocking RPC work off the UI thread. Route chain ID 1 through ZEVM for light and full, with direct upstream access only in trusted mode. Serialize jobs, copy inputs and separate review from broadcast.

## Tests first

Verify initial jobs have no transaction and default to light mode.

## Implementation

Implement src/work.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
Run a rehearsal against the configured execution endpoint, because ZEVM light mode has no `eth_simulateV1`. Return it as JSON so that later jobs cannot erase it. Never open the database or a key for a rehearsal.
