# View

Render portfolio, accounts, activity, explorer, native protocol apps, Studio, agents and network with NanoUI Metal. Use product.zig title, accent and hosted links. Confirm external WebViews and separate explicit snapshot sharing.

## Tests first

Ensure portfolio starts with no agents, external page, or pending transaction.

## Implementation

Implement src/view.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
Keep the forest and paper palette. Use high-contrast muted labels on both paper and cards, and legible persistent account and network indicators in the sidebar.
Block wallet jobs in local modes, and every node check, unless Field's own node process is alive. Show an exited node as offline.
