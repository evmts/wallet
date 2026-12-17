# Store

Store profiles, wallet labels, balances, local history, app source, approval records and settings in SQLite. Bind all values.

## Tests first

Round trip a setting containing a SQL quote in memory.

## Implementation

Implement src/store.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
