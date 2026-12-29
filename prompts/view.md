# View

Render portfolio, accounts, activity, explorer, native protocol apps, Studio, agents and network with NanoUI Metal. Use product.zig title, accent and hosted links. Confirm external WebViews and separate explicit snapshot sharing.

## Tests first

Ensure portfolio starts with no agents, external page, or pending transaction.

Exercise transfer and wrap drafts in an in-memory NanoUI test with two synthetic accounts. Preserve drafts when viewing the current account and clear them on switching accounts. Never create keys or submit a transaction.

## Implementation

Implement src/view.zig in Zig 0.17.1 for Apple Silicon. Follow the interface and contract tests. Preserve the local trust boundaries.
Keep the forest and paper palette. Use high-contrast muted labels on both paper and cards, and legible persistent account and network indicators in the sidebar.
Keep the ETH transfer recipient and amount separate from the WETH deposit amount. Clear all three drafts on account change, including after adding an account.
Add a Rehearse screen after Portfolio. Show the headline, what happens now, what stays, how it ends, each rehearsed step and the full addresses. Offer a limit beside the result, and one button each for an approval example and a swap example. Give a questionable trade its own label. Name the endpoint host before a request is sent, and never print its path or credentials. Keep a shown rehearsal while node checks run. Never show a result beside a different request, address or limit. An agent may fill an empty request box and never replaces what a person wrote.
Block wallet jobs in local modes, and every node check, unless Field's own node process is alive. Show an exited node as offline. Keep the chosen mode even when its node cannot start.
Show the balance height in Assets and the last indexed activity block separately. Offer older pages only after a successful history sync.
