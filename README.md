# Field

**See what a wallet request lets somebody do later, before you confirm it.**

![Field rehearses an unlimited USDC approval. The spender takes 5,000 USDC after 30 days and 1,000 USDC that arrived later. After revoking, it is refused](docs/rehearse.png)

Paste a request that a site sent to any Ethereum wallet. Field runs it on current contracts with a practice wallet that holds no real money. Then it comes back as the spender and tries to take what the permission allows.

```sh
git clone https://github.com/evmts/wallet.git field && cd field
mkdir -p zig-out/bin && zig build-exe src/cli.zig -lc -lcurl -femit-bin=zig-out/bin/field-explain
zig-out/bin/field-explain --example
```

```text
Lets Uniswap V2 Router take all your USDC, now and later
CAN TAKE IT ALL

Rehearsal
  Now                  You confirm
                       - No tokens or ETH move, except the network fee
  30 days later        Uniswap V2 Router takes 5,000 USDC
                       TAKEN   Took 5,000 USDC. You were not asked again
  60 days later        You receive 1,000 USDC. Uniswap V2 Router tries again
                       TAKEN   Took 1,000 USDC. It can take later deposits too
  After you revoke     Uniswap V2 Router tries once more
                       REFUSED Refused
```

A swap can leave a permission behind too. `zig-out/bin/field-explain --example-swap` rehearses a 100 USDC swap on Uniswap:

```text
Swaps 100 USDC, and lets Uniswap Universal Router take all your USDC until 2027-01-27
CAN TAKE IT ALL

If you confirm
  You lose 100 USDC
  You gain 100.073706 USDT
  You get at least 99 USDT, or it fails. That is 1.0% less than in this run
```

These outputs are shortened. The full output also says what stays, how to end it and which addresses to compare. The terminal command needs Zig 0.17.1. On Linux it also needs the libcurl development package, such as `libcurl4-openssl-dev`. It has no account, key or wallet to set up. The Mac app has the same rehearsal in a window.

> [!WARNING]
> **The wallet itself is new and unsafe to hold funds.** Use watch-only addresses. Do not deposit funds or use real keys. Rehearsals never use a key of yours.

Field is an experimental local-first macOS wallet for Ethereum. The application is Zig 0.17.1 with [NanoUI](https://github.com/justrach/nanoui), Metal, WebKit, macOS Keychain, system libcurl and SQLite. The bundled [ZEVM](https://github.com/evmts/zevm/tree/76684002346cd5c49962136ac38a3f576fb801fb) process uses Zig 0.15.2 with [Voltaire and Guillotine pinned upstream](https://github.com/evmts/zevm/blob/76684002346cd5c49962136ac38a3f576fb801fb/native-dependencies.json). ZEVM brings its own native dependencies, including Voltaire's Rust crypto archive.

**Use watch-only accounts for evaluation.** Signing is experimental, unaudited and on Ethereum mainnet. There is no backup, key export or recovery flow. Losing access to this Mac's Keychain can permanently lose access to funds. Do not fund generated accounts.

**Upgrading from 0.0.0** — The original preview targets Base. Ethereum uses a separate database and Keychain service. Existing Base data stays on disk and is never imported. Keep your original installation if you need to access it.

## Rehearse a request

1. Start the action on the site. When your wallet opens, do not confirm.
2. Copy the contract address, the hex data and any ETH amount that your wallet shows. For a signature, copy the JSON message that your wallet shows, or the `eth_signTypedData_v4` request from the browser's developer console.
3. Paste it into **Rehearse**, or pass it to the command.

```sh
zig-out/bin/field-explain '0xCONTRACT 0xDATA'                       # the two values that a wallet shows
zig-out/bin/field-explain '0xCONTRACT 0xDATA 0.5 ETH'               # with the amount, when it shows one
zig-out/bin/field-explain '{"to":"0x…","data":"0x…"}'               # or the request JSON
pbpaste | zig-out/bin/field-explain -                                # from the clipboard
zig-out/bin/field-explain --limit 100 "$REQUEST"                     # rewrite the approval to 100 tokens, then rehearse it
zig-out/bin/field-explain --as 0xYourAddress "$REQUEST"              # use your public balances
zig-out/bin/field-explain --offline --json "$REQUEST"                # no network
```

In the Mac app, the same command is `Field.app/Contents/MacOS/field explain`.

| Request | What the rehearsal does |
| --- | --- |
| ERC-20 approval | Takes the tokens, adds more, takes again, revokes and tries once more |
| ERC-2612 or DAI permit | Signs with the practice key, sets the approval to zero, then submits the signature. The signature still works |
| Permit2 allowance | Takes the tokens, then tries again after the end date if that is within 60 days, or after revoking |
| Permit2 single transfer | Uses the signature once, then tries to use it again |
| NFT collection approval | Borrows a token inside the simulation, moves it, returns it, revokes and tries once more |
| ETH, token and NFT transfers, WETH deposits, revocations | Runs once and compares balances. Names each item and who receives it |
| `wallet_sendCalls`, or a batch of up to 16 calls that a smart account sends to itself | Runs all calls together, reads each one, then rehearses up to four permissions |
| Mint through OpenSea's SeaDrop | Runs once and names the items that arrive. Says that the mint contract does not check the delivery |
| Deposit to the Relay bridge, or an ETH stake | Runs once. Says that the bridge order's result is not in the request, or who gets the stake's withdrawals. Never calls either one fine, because the rest happens outside this transaction |
| EIP-7702 delegation, Permit2 batches and orders | Explains what can be read. Says that it was not tested |
| Swap | Gives the practice wallet the tokens and approvals first, runs the swap, then tests the minimum and tries any permission that is left. See [Swaps](#swaps) |
| Signed swap on CoW Swap or UniswapX, or a CoW Swap transaction that sells ETH | States what leaves, the least that arrives, who gets it and until when. Compares that with what Uniswap pays at this moment. A result that goes to somebody else, or a minimum far below the price, is called out |
| Marketplace order on OpenSea and other Seaport sites | States what you give, the lowest amount that reaches you, who else is paid and until when anybody can accept it. An order that brings you nothing is called a gift. A restricted order names who must approve the buyer, and a bulk signature lists every order. A purchase or a cart is run, and a cancellation is counted |
| Anything else | Runs it once, reports any approval it finds, and says that it could not read the request. If it needs your tokens or approvals, rehearse it with `--as` and your address |

| Exit status | Meaning |
| --- | --- |
| 0 | Nothing stays, or the permission is limited |
| 2 | The request was not read or not rehearsed. This does not mean that it is safe |
| 3 | The spender can take everything |
| 4 | Field could not fully read the request, or the request failed |
| 5 | The trade has almost no minimum, buys a token that borrows a known name, gives something away, or pays an address that may not be yours |

### Swaps

Field reads swaps on Uniswap V2, V3 and Universal Router, 1inch, KyberSwap, MetaMask Swaps and 0x. It answers four questions.

| Question | How Field answers |
| --- | --- |
| What do you get? | It runs the swap on current contracts and compares balances |
| What is the least you can get? | It reads the minimum that the router enforces. If the request hides it, Field raises the likely numbers until the swap fails. If that finds nothing, Field does not promise a minimum |
| Who else is paid? | It lists the other addresses that the request names and what they receive. Anything above 5% of the result is reported as somebody else's. A fee that a route hides inside its own contracts only shows as a lower result |
| What stays afterwards? | It tries the approval again after the swap. An approval that the swap used up is refused. A signature inside the swap often lasts longer |

If the request holds several calls, Field adds up the minimums of swaps for the same asset, and counts a transfer of the result to another address as money that leaves. A minimum more than 20% below the result counts as almost no minimum. Some tokens keep part of every transfer after the router checks the minimum, and Field says so. A bridge pays you on another chain, which Field cannot check. If the request does not name your address, Field takes the address that is paid to be yours and asks you to check it.

**What a rehearsal cannot tell you.** It shows what a token allows the spender to do. It does not show what the app intends. A contract can detect a simulation and behave differently. Contracts and prices change. Field names every step that it did not test.

**What leaves your computer.** The request goes to `FIELD_EXECUTION`, which is `https://eth.drpc.org` by default. With `--as`, so does that address. The endpoint needs `eth_simulateV1`. ZEVM light mode does not have it, so a rehearsal uses this endpoint in every node mode and the window names its host first. The practice key is created in memory for one rehearsal, signs only that rehearsal's permit and is then cleared. Nothing is broadcast.

## Try the Mac app

![Field opens a saved Ethereum address offline, compares cached quotes and shows the node modes](docs/field.gif)

The demo watches the public Ethereum WETH contract. Balances and read-only quotes are cached snapshots.

Open Field.app. Choose **Rehearse → Try an approval** or **Try a swap** for a first result with no account. Choose **Accounts → Watch address**, paste a public Ethereum address and click **Sync** once ZEVM reports it is synced. Switch accounts under Accounts. The cache remains readable offline.

Send ETH and Wrap ETH keep separate drafts. Switching accounts clears the recipient and both amounts. Viewing the current account preserves them.

| Screen | What works |
| --- | --- |
| Portfolio | ETH and native USDC balances at the saved Ethereum block, agent panels, recent activity and native ETH transfers for local keys |
| Rehearse | Run a pasted request with a practice wallet or public balances, use the permission it leaves, then copy the result. For one token approval, set a limit and run it again |
| Activity | Search local ERC-20/721 transfer logs and EntryPoint operations. Load older pages and verify local approval signatures |
| Explorer | Search by address, decimal height, latest, receipt hash or ERC-4337 operation hash. Lookups cache their results locally |
| Apps | Native, purpose-built Uniswap v3 and v2 WETH/USDC quote tools, Compound III USDC positions and an Ethereum WETH9 deposit flow. Quotes are read-only, cached independently and can be stale. These integrations call the contracts directly and cover a subset of the original apps |
| Studio | Save self-contained HTML, CSS and JS up to 256 KiB. Inspect source before choosing Preview. Shift-Return inserts a newline |
| Agents | Grant or revoke access to the local stdio MCP server. Remove pinned metrics |
| Network | Choose light, full or trusted Ethereum execution. The current mode stays visible |

Light mode stores ETH and USDC snapshots at each synced height and supports address and latest head lookups. The pinned ZEVM light client exited during large block and log queries in testing. Select full or trusted mode explicitly for history, receipts and UserOps. The first history sync scans 100 Ethereum blocks. Further syncs advance up to 84 blocks per click with a 16-block overlap for shallow reorganizations. Activity can load earlier 100-block pages without moving the head. Assets shows the block used for ETH and USDC balances. A sync reads both at the latest block. Activity shows the last block indexed successfully, which may be earlier. If receipts are missing, the new balances stay visible and the history cursor stays in place. A full node has no receipts from before its snap sync, so index those blocks in trusted mode. Sync is user initiated. An account far behind the tip can require many pages. The index covers Transfer and UserOperationEvent logs and local signed transaction IDs. It omits complete plain ETH transfer history, internal traces and full NFT metadata. Receipts distinguish outer success from inner UserOp failure for known v0.6–0.9 EntryPoints. Operation hash lookup covers the index and the latest 100 blocks. Contract detection alone cannot prove a contract is a smart wallet. Smart accounts are watch-only.

Agent and WebView snapshots report chain ID 1. The selected mode describes the current setting. Cached entries may come from earlier modes.

Hosted Aave, ENS and OpenSea links open labeled external WebViews on confirmation. WebViews use ephemeral storage. They can access the network. No signing service, injected wallet provider or native command bridge is registered. **Share snapshot and run** additionally serves the same read-only data as the MCP wallet snapshot at `/wallet.json` in that window. Only share with trusted code. Web content can transmit the snapshot. Preview alone gets no snapshot.

## Build on Apple Silicon

Install Xcode Command Line Tools and Zig 0.17.1. The wallet can be built and tested without a node. ZEVM itself needs its pinned Zig 0.15.2, Git, jj, Cargo and Rust. Follow the [ZEVM build guide](https://github.com/evmts/zevm/blob/76684002346cd5c49962136ac38a3f576fb801fb/docs/quickstart/installation.mdx) or supply an existing compatible binary. These commands assume mise manages both compilers.

```sh
git clone https://github.com/evmts/zevm.git ../field-zevm
(
  cd ../field-zevm
  git checkout --detach 76684002346cd5c49962136ac38a3f576fb801fb
  mise exec zig@0.15.2 -- bash tools/build.sh -Doptimize=ReleaseSmall
)
ZEVM="$(cd ../field-zevm && pwd)/zig-out/bin/zevm"
mise exec zig@0.17.1 -- zig build install bundle test -Dzevm="$ZEVM"
open zig-out/Field.app
```

On this Mac, Zig 0.15.2 failed to resolve libSystem symbols against the macOS 26.5 SDK. The node was built using the installed macOS 15.4 SDK for Zig 0.15.2 via a build-local xcrun wrapper. NanoUI built with the default SDK. The bundle is for local development, without Developer ID signing or notarization.

```sh
zig build test
zig build
zig-out/bin/field preview
zig-out/bin/field preview rehearse
zig-out/bin/field probe
zig-out/bin/field node-probe
zig-out/bin/field node-probe balances
zig-out/bin/field node-probe trusted
zig-out/bin/field window-probe
```

Preview writes field.png from an empty in-memory profile. Preview rehearse draws the recorded example. Probe reads a public contract and two index pages using an in-memory database. Node probes require a sibling zevm executable or FIELD_ZEVM and a free port 18545. Window-probe opens the native UI and a local WebView briefly. No probe creates keys, signs transactions or broadcasts. Test signatures use a known public test vector.

## Trust, storage and network

* **Ethereum** starts in light mode. ZEVM checks beacon consensus and execution proofs. The initial weak-subjectivity anchor is mainnet finalized epoch 496521, cross-checked with PublicNode and ChainSafe Lodestar. Strict checkpoint age checking is enabled. Future launches use ZEVM's persisted checkpoint. On a stale checkpoint, independently verify a recent finalized root and supply FIELD_CHECKPOINT for one launch. Field never silently switches modes.
* **Full** starts ZEVM snap sync with P2P on 30303 and Engine API on loopback 18551. Supply a separate Ethereum consensus client using the JWT generated under `~/.field-wallet/.zevm/jwtsecret`. Allow hundreds of GB of disk and substantial memory. **Trusted** runs a ZEVM fork for node status. Wallet queries and submissions go directly to the configured Ethereum RPC in this mode. These modes are persisted locally.
* **Network** requires Ethereum mainnet (chain ID 1) before any job. Light and full use the local ZEVM endpoint. Light and trusted providers can correlate queries. FIELD_EXECUTION accepts HTTPS or numeric loopback HTTP. The standalone read-only probe directly queries this provider.
* **Storage** uses `~/.field-wallet/ethereum.sqlite` with a private profile directory. Public addresses, cached balances, history, approval records, Studio source and settings are plaintext on disk. Private key material lives in Keychain. Crypto and SQL stay on the CPU. NanoUI renders the wallet and protocol tools with Metal. WebKit renders hosted and Studio pages.
* **Signing** accepts only type-2 Ethereum ETH transfers or deposits to the fixed Ethereum WETH contract. Native review shows sender, destination, value, calldata, nonce, gas limit and execution fee cap. Light mode reads the latest confirmed nonce and cannot see pending transactions. Avoid overlapping submissions. If submission fails, check the recorded transaction hash before retrying.
* **Post-quantum scope** uses independent random seeds for secp256k1 and ML-DSA-65 stored together in Keychain. Field signs the exact unsigned envelope digest with domain-separated ML-DSA, checks it, then signs with secp256k1. The local record can be verified against its stored public key. It is neither tamper-proof storage nor an independent factor. Only ECDSA is enforced by Ethereum. A chain-enforced migration would require compatible account validation and recovery. See [Ledger's hybrid signing work](https://www.ledger.com/blog-preparing-post-quantum-cryptography) and [Ethereum's roadmap](https://ethereum.org/roadmap/security/quantum-resistance/).

| Environment | Default |
| --- | --- |
| FIELD_ZEVM | zevm next to the executable |
| FIELD_BEACON | https://ethereum-beacon-api.publicnode.com |
| FIELD_EXECUTION | https://eth.drpc.org |
| FIELD_CHECKPOINT | Persisted mainnet checkpoint or the first-run anchor |

Use public or self-hosted URLs. Upstream ZEVM receives endpoint arguments on the command line. Do not embed secrets.

## MCP

Use a client supporting stdio JSON-RPC and the 2025-11-25 MCP revision or earlier supported revisions. Replace the path with the absolute path to your bundle.

```json
{
  "mcpServers": {
    "field": {
      "command": "/absolute/path/Field.app/Contents/MacOS/field",
      "args": ["mcp"]
    }
  }
}
```

Enable access under **Agents** in the running GUI. All local clients using this profile share the grant. The app renews a four-second lease, clears it on disable and clears it on exit. This limits the server tools and offers no protection against local software with independent filesystem access. There is no network listener for MCP.

| Tool | Arguments |
| --- | --- |
| wallet_snapshot | None. Returns labeled account and event arrays and cached protocol results |
| navigate | page, one of portfolio, rehearse, accounts, activity, explorer, apps, studio, agents, network |
| create_panel | title and metric, one of eth, usdc, block, activity, quote, compound |
| create_webapp | name and html. New source appears in Studio for manual inspection and launch |
| lookup | query matching a cached explorer search |
| show_query | query matching a cached search to display |
| explain_request | request, the JSON a site sent. Returns the offline explanation and offers the request on the Rehearse screen for a person to run. It never replaces a request that the person already has there |

MCP cannot rehearse, sign, broadcast, open WebViews, request secrets or change the node mode. A dashboard can combine native metrics with a custom app that reads a user-shared snapshot.

## Integration references

[Ethereum mainnet](https://ethereum.org/en/developers/docs/networks/) · [USDC](https://developers.circle.com/stablecoins/usdc-contract-addresses) · [Uniswap v3](https://developers.uniswap.org/docs/protocols/v3/deployments/ethereum-deployments) · [Uniswap v2](https://developers.uniswap.org/docs/protocols/v2/deployments) · [Compound III deployment](https://github.com/compound-finance/comet/blob/main/deployments/mainnet/usdc/roots.json) · [ERC-4337](https://ercs.ethereum.org/ERCS/erc-4337) · [EntryPoint releases](https://github.com/eth-infinitism/account-abstraction/releases)

## Regenerate Field

[Smithers Factory](https://factory.smithers.sh/) runs the [build graph](Factory.vibe) with Node 24 or 26, Bun 1.4.4+ and Zig 0.17.1. The wallet remains Zig. Edit the sidebar title, accent or HTTPS app list in [products/default.json](products/default.json), then run these commands from a clean checkout.

```sh
bun install --frozen-lockfile --ignore-scripts
bun run compile
bun run plan
bun run regenerate
bun run test:factory
bun run ci
```

Regeneration replays the reviewed records into a fresh directory and updates managed Zig files. A settings edit renders one module locally. Regeneration recognizes its own earlier output under `.vibe`, so settings can change again before a commit. It still refuses to overwrite hand edits. No model or API key is needed. The bundle name, Keychain service and data directory stay fixed. Review any new hosted domains before loading them.

For behavior changes edit a [module brief](prompts). Run `mkdir -p .vibe/answers` and `node factory.mjs plan --answers .vibe/answers --packets .vibe/round1`. Each JSON packet requests a test or implementation. Put the raw Zig answer in `.vibe/answers/<stepKey>.txt` and repeat with a fresh packet directory until all inputs are resolved. Use `node factory.mjs record --answers .vibe/answers --out .vibe/candidate`. Inspect the generated files and records before executing any code. Verify in isolation with `node factory.mjs ci --records .vibe/candidate/records --reviewed`. Promote the reviewed records directory, digest and identity file together, regenerate, then run both test commands. See [provenance](NOTICE.md).

## CI and usage

The [Smithers Cloud workflow](.smithers/workflows/ci.ts) requests Linux checks on main pushes. Run `node checks/run.mjs` in the Smithers Debian image or on a Mac. CI checks replay against the checkout, changes the spec in isolation and runs the Zig suite. macOS also compiles the executable and renders a Metal preview. Both compare rehearsals with a loopback token that can lie about approvals, transfers and names. CI skips live rehearsals, live transactions, chain sync and ZEVM packaging.

[The Mac mini runner](checks/mini.sh) polls only trusted main under launchd. Install the script outside the checkout with Zig under `~/.local/share/field-ci/zig-aarch64-macos-0.17.1`. It uses a fresh job directory and a separate home. Main writers can run code on this host. Do not point it at untrusted branches. Logs and `usage.jsonl` stay in the runner directory. Each receipt includes the first failed command and its exit code. A signal or spawn failure has no exit code. Successful runs report `failedCommand: null` and `exitCode: 0`.

The Mac mini runs native checks on our own hardware. Its receipts record elapsed time and $0 billed. Only Linux runs receive a [cost estimate](checks/meter.mjs), prorated at $0.30/hour. Earlier receipts retain their historical estimates. This runner never submits a payment.

## Benchmark offline planning

With the factory dependencies installed, run `bun run compile` and then
`bun run bench` from the repository root. This plans the default wallet without
running an agent or opening the wallet. It compares a separate record check
followed by preview with the CLI's combined verification and preview. Both
paths check every record and must produce the same 46 reused actions.
If a check fails, confirm that prompts, product, records and digest match.

The JSON includes raw wall and process CPU milliseconds per plan, medians and
ranges. Two warmup pairs precede nine measured pairs with alternating order.
The times include prompt and record reads and exclude process startup and output
comparisons. Compare runs on the same machine and Node version.

## Tested behavior

The [replay tests](checks/factory.test.mjs) compare generated Zig files with the committed modules. Changing only the title regenerates one module and reuses the other 45. The [seed tests](checks/cache-format.test.mjs) reject a mismatched format or factory version. The [approval tests](checks/rehearse.test.mjs) and [swap tests](checks/trade.test.mjs) run `field explain` against a loopback chain whose tokens and routers misbehave. The [order tests](checks/order.test.mjs) sign away items for nothing in several ways. They need Zig 0.17.1 on your `PATH`.

Run the linked tests from the repository root after installing dependencies.

```sh
bun run compile
node --test --test-concurrency=1 checks/cache-format.test.mjs checks/factory.test.mjs checks/rehearse.test.mjs checks/trade.test.mjs checks/order.test.mjs
```

If you change a linked test, update this page in the same change. [How Smithers checks the links](https://github.com/smithersai/action/blob/2c1ef951d3fdb397325333f7c3a26429e5a315af/docs/impact.md)
