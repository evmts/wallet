# Node

Own the ZEVM child lifecycle. Support light by default, full by confirmation and trusted by choice. Bind only loopback.

## Tests first

Check loopback and all supported modes.

## Implementation

Implement src/node.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
Refuse to start while port 18545 is already served, since ZEVM's listener would share it. Reap and report an exited child.
