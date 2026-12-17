# Mcp

Serve MCP JSON-RPC over stdio. Gate account reads, navigation and local UI creation on a short user lease. Never expose signing or execution.

## Tests first

Confirm malformed JSON returns parse error.

## Implementation

Implement src/mcp.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
