# Field

> [!WARNING]
> **New and unsafe to use.** Evaluate only with watch-only addresses. Do not deposit funds or use real keys.

![Field opens a saved Ethereum address offline, compares cached quotes and shows the node modes](docs/field.gif)

The demo watches the public Ethereum WETH contract. Balances and read-only quotes are cached snapshots.

Field is an experimental local-first macOS wallet for Ethereum. The application is Zig 0.17.1 with [NanoUI](https://github.com/justrach/nanoui), Metal, WebKit, macOS Keychain, system libcurl and SQLite. The bundled [ZEVM](https://github.com/evmts/zevm/tree/76684002346cd5c49962136ac38a3f576fb801fb) process uses Zig 0.15.2 with [Voltaire and Guillotine pinned upstream](https://github.com/evmts/zevm/blob/76684002346cd5c49962136ac38a3f576fb801fb/native-dependencies.json). ZEVM brings its own native dependencies, including Voltaire's Rust crypto archive.

**Use watch-only accounts for evaluation.** Signing is experimental, unaudited and on Ethereum mainnet. There is no backup, key export or recovery flow. Losing access to this Mac's Keychain can permanently lose access to funds. Do not fund generated accounts.

**Upgrading from 0.0.0** — The original preview targets Base. Ethereum uses a separate database and Keychain service. Existing Base data stays on disk and is never imported. Keep your original installation if you need to access it.

## Try it

Open Field.app. Choose **Accounts → Watch address**, paste a public Ethereum address and click **Sync** once ZEVM reports it is synced. Switch accounts under Accounts. The cache remains readable offline.

Send ETH and Wrap ETH keep separate drafts. Switching accounts clears the recipient and both amounts. Viewing the current account preserves them.

| Screen | What works |
| --- | --- |
| Portfolio | ETH and native USDC balances at the saved Ethereum block, agent panels, recent activity and native ETH transfers for local keys |
| Activity | Search local ERC-20/721 transfer logs and EntryPoint operations. Load older pages and verify local approval signatures |
| Explorer | Search by address, decimal height, latest, receipt hash or ERC-4337 operation hash. Lookups cache their results locally |
| Apps | Native, purpose-built Uniswap v3 and v2 WETH/USDC quote tools, Compound III USDC positions and an Ethereum WETH9 deposit flow. Quotes are read-only, cached independently and can be stale. These integrations call the contracts directly and cover a subset of the original apps |
| Studio | Save self-contained HTML, CSS and JS up to 256 KiB. Inspect source before choosing Preview. Shift-Return inserts a newline |
| Agents | Grant or revoke access to the local stdio MCP server. Remove pinned metrics |
| Network | Choose light, full or trusted Ethereum execution. The current mode stays visible |

Light mode stores ETH and USDC snapshots at each synced height and supports address and latest head lookups. The pinned ZEVM light client exited during large block and log queries in testing. Select full or trusted mode explicitly for history, receipts and UserOps. The first history sync scans 100 Ethereum blocks. Further syncs advance up to 84 blocks per click with a 16-block overlap for shallow reorganizations. Activity can load earlier 100-block pages without moving the head. Sync is user initiated. An account far behind the tip can require many pages. The index covers Transfer and UserOperationEvent logs and local signed transaction IDs. It omits complete plain ETH transfer history, internal traces and full NFT metadata. Receipts distinguish outer success from inner UserOp failure for known v0.6–0.9 EntryPoints. Operation hash lookup covers the index and the latest 100 blocks. Contract detection alone cannot prove a contract is a smart wallet. Smart accounts are watch-only.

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
zig-out/bin/field probe
zig-out/bin/field node-probe
zig-out/bin/field node-probe balances
zig-out/bin/field node-probe trusted
zig-out/bin/field window-probe
```

Preview writes field.png from an empty in-memory profile. Probe reads a public contract and two index pages using an in-memory database. Node probes require a sibling zevm executable or FIELD_ZEVM and a free port 18545. Window-probe opens the native UI and a local WebView briefly. No probe creates keys, signs transactions or broadcasts. Test signatures use a known public test vector.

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
| navigate | page, one of portfolio, accounts, activity, explorer, apps, studio, agents, network |
| create_panel | title and metric, one of eth, usdc, block, activity, quote, compound |
| create_webapp | name and html. New source appears in Studio for manual inspection and launch |
| lookup | query matching a cached explorer search |
| show_query | query matching a cached search to display |

MCP cannot sign, broadcast, open WebViews, request secrets or change the node mode. A dashboard can combine native metrics with a custom app that reads a user-shared snapshot.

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

The [Smithers Cloud workflow](.smithers/workflows/ci.ts) requests Linux checks on main pushes. Run `node checks/run.mjs` in the Smithers Debian image or on a Mac. CI checks replay against the checkout, changes the spec in isolation and runs the Zig suite. macOS also compiles the executable and renders a Metal preview. CI skips live transactions, chain sync and ZEVM packaging.

[The Mac mini runner](checks/mini.sh) polls only trusted main under launchd. Install the script outside the checkout with Zig under `~/.local/share/field-ci/zig-aarch64-macos-0.17.1`. It uses a fresh job directory and a separate home. Main writers can run code on this host. Do not point it at untrusted branches. Logs and `usage.jsonl` stay in the runner directory. Each receipt includes the first failed command and its exit code. A signal or spawn failure has no exit code. Successful runs report `failedCommand: null` and `exitCode: 0`.

The Mac mini runs native checks on our own hardware. Its receipts record elapsed time and $0 billed. Only Linux runs receive a [cost estimate](checks/meter.mjs), prorated at $0.30/hour. Earlier receipts retain their historical estimates. This runner never submits a payment.

## Benchmark offline planning

With the factory dependencies installed, run `bun run compile` and then
`bun run bench` from the repository root. This plans the default wallet without
running an agent or opening the wallet. It compares a separate record check
followed by preview with the CLI's combined verification and preview. Both
paths check all 36 records and must produce the same 31 reused actions.
If a check fails, confirm that prompts, product, records and digest match.

The JSON includes raw wall and process CPU milliseconds per plan, medians and
ranges. Two warmup pairs precede nine measured pairs with alternating order.
The times include prompt and record reads and exclude process startup and output
comparisons. Compare runs on the same machine and Node version.

## Tested behavior

The [replay tests](checks/factory.test.mjs) compare generated Zig files with the committed modules. Changing only the title regenerates one module and reuses the other 30. The [seed tests](checks/cache-format.test.mjs) reject a mismatched format or factory version.

Run the linked tests from the repository root after installing dependencies.

```sh
bun run compile
node --test --test-concurrency=1 checks/cache-format.test.mjs checks/factory.test.mjs
```

If you change a linked test, update this page in the same change. [How Smithers checks the links](https://github.com/smithersai/action/blob/2c1ef951d3fdb397325333f7c3a26429e5a315af/docs/impact.md)
