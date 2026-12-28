# Terminal

`field explain` gives people and agents the same rehearsal as the window. It reads one request from an argument or standard input and prints plain text or one JSON object.

## Tests first

Check option parsing, exit statuses and the offline path with no network. Every outcome that was not tested must be visible in plain text.

## Implementation

Implement src/cli.zig in Zig 0.17.1. It must build and run on Linux without a window, Keychain, database or node. Print the headline first. Use exit status 0 when nothing or a limited permission stays, 2 for a failure, 3 when the spender can take everything and 4 when Field could not fully read the request.
