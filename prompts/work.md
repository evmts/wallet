# Work

Keep blocking RPC work off the UI thread. Serialize jobs, copy inputs and separate review from broadcast.

## Tests first

Verify initial jobs have no transaction and default to light mode.

## Implementation

Implement src/work.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
