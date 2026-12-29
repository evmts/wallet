# Integration

Wire the UI, local database, node and stdio MCP into a Zig 0.17.1 executable. Include an offline Metal preview and test navigation with a temporary in-memory wallet.

## Tests first

Check the entry point and that all bundled apps use HTTPS.

## Implementation

Implement src/main.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
Dispatch `field explain` before the profile, window and node start. `field preview rehearse` renders the recorded example without a network.
Fail the node probe when its own child exits.
Exercise the case where balances are newer than the indexed activity. Both block numbers must stay visible.
