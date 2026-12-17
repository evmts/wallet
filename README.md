# Field

Field is an experimental local-first macOS wallet for Base. The application is Zig 0.17.1 with [NanoUI](https://github.com/justrach/nanoui), Metal, WebKit, macOS Keychain, system libcurl and SQLite. The bundled [ZEVM](https://github.com/evmts/zevm/tree/76684002346cd5c49962136ac38a3f576fb801fb) process uses Zig 0.15.2 with [Voltaire and Guillotine pinned upstream](https://github.com/evmts/zevm/blob/76684002346cd5c49962136ac38a3f576fb801fb/native-dependencies.json). ZEVM brings its own native dependencies, including Voltaire's Rust crypto archive.

**Use watch-only accounts for evaluation.** Signing is experimental, unaudited and on Base mainnet. There is no backup, key export or recovery flow. Losing access to this Mac's Keychain can permanently lose access to funds. Do not fund generated accounts.

## Try it

Open Field.app. Choose **Accounts → Watch address**, paste a public address and click **Sync**. Switch accounts under Accounts. Sync sends the selected address to the Base RPC and requests its L1 balance through local ZEVM. No provider credentials are required. The cache remains readable offline.

| Screen | What works |
| --- | --- |
| Portfolio | ETH and native USDC balances at the indexed Base block, a separate cached Ethereum balance, agent panels, recent activity and native ETH transfers for local keys |
| Activity | Search local ERC-20/721 transfer logs and EntryPoint operations. Load older pages and verify local approval signatures |
| Explorer | Search by address, decimal height, latest, receipt hash or ERC-4337 operation hash. Lookups cache their results locally |
| Apps | Native, purpose-built Uniswap v3 and Aerodrome WETH/USDC quote tools, Compound III USDC positions and a Base WETH deposit flow. Quotes are read-only, cached independently and can be stale. These integrations call the contracts directly and cover a subset of the original apps |
| Studio | Save self-contained HTML, CSS and JS up to 256 KiB. Inspect source before choosing Preview. Shift-Return inserts a newline |
| Agents | Grant or revoke access to the local stdio MCP server. Remove pinned metrics |
| Network | Choose light, full or trusted Ethereum execution. The Base trust boundary stays visible |

The first sync scans 100 Base blocks. Further syncs advance up to 84 blocks per click with a 16-block overlap for shallow reorganizations. Activity can load earlier 100-block pages without moving the head. Sync is user initiated. An account far behind the tip can require many pages. The index covers Transfer and UserOperationEvent logs and local signed transaction IDs. It omits complete plain ETH transfer history, internal traces and full NFT metadata. Receipts distinguish outer success from inner UserOp failure for known v0.6–0.9 EntryPoints. Operation hash lookup covers the index and the latest 100 blocks. Contract detection alone cannot prove a contract is a smart wallet. Smart accounts are watch-only.

Hosted Coinbase, Farcaster and Zora links open labeled external WebViews on confirmation. WebViews use ephemeral storage. They can access the network. No signing service, injected wallet provider or native command bridge is registered. **Share snapshot and run** additionally serves the same read-only data as the MCP wallet snapshot at `/wallet.json` in that window. Only share with trusted code. Web content can transmit the snapshot. Preview alone gets no snapshot.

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
zig-out/bin/field node-probe trusted
zig-out/bin/field window-probe
```

Preview writes field.png from an empty in-memory profile. Probe reads a public contract and two index pages using an in-memory database. Node probes require a sibling zevm executable or FIELD_ZEVM and a free port 18545. Window-probe opens the native UI and a local WebView briefly. No probe creates keys, signs transactions or broadcasts. Test signatures use a known public test vector.

## Trust, storage and network

* **Ethereum** starts in light mode. ZEVM checks beacon consensus and execution proofs. The initial weak-subjectivity anchor is mainnet finalized epoch 496521, cross-checked with PublicNode and ChainSafe Lodestar. Strict checkpoint age checking is enabled. Future launches use ZEVM's persisted checkpoint. On a stale checkpoint, independently verify a recent finalized root and supply FIELD_CHECKPOINT for one launch. Field never silently switches modes.
* **Full** starts ZEVM snap sync with P2P on 30303 and Engine API on loopback 18551. Supply a separate Ethereum consensus client using the JWT generated under `~/.field-wallet/.zevm/jwtsecret`. Allow hundreds of GB of disk and substantial memory. **Trusted** follows an Ethereum RPC fork. These modes are persisted locally.
* **Base** always uses a separate trusted RPC checked for chain ID 8453. ZEVM's [Base execution profile](https://github.com/evmts/zevm/blob/76684002346cd5c49962136ac38a3f576fb801fb/docs/concepts/multi-chain.mdx) does not implement [L2 derivation](https://docs.base.org/base-chain/specs/protocol/consensus/derivation). Run your own Base node for independent verification. FIELD_BASE_RPC can point to HTTPS or loopback HTTP. RPC providers can correlate queries. Base requests include destination, amount and sender during gas estimation.
* **Storage** uses `~/.field-wallet/base.sqlite` with a private profile directory. Public addresses, cached balances, history, approval records, Studio source and settings are plaintext on disk. Private key material lives in Keychain. Crypto and SQL stay on the CPU. NanoUI renders the wallet and protocol tools with Metal. WebKit renders hosted and Studio pages.
* **Signing** accepts only type-2 Base ETH transfers or deposits to the fixed Base WETH contract. Native review shows sender, destination, value, calldata, nonce, gas limit and execution fee cap. Variable L1 and operator fees are additional. If submission fails, check the recorded transaction hash before retrying.
* **Post-quantum scope** uses independent random seeds for secp256k1 and ML-DSA-65 stored together in Keychain. Field signs the exact unsigned envelope digest with domain-separated ML-DSA, checks it, then signs with secp256k1. The local record can be verified against its stored public key. It is neither tamper-proof storage nor an independent factor. Only ECDSA is enforced by Base. A chain-enforced migration would require compatible account validation and recovery. See [Ledger's hybrid signing work](https://www.ledger.com/blog-preparing-post-quantum-cryptography) and [Ethereum's roadmap](https://ethereum.org/roadmap/security/quantum-resistance/).

| Environment | Default |
| --- | --- |
| FIELD_ZEVM | zevm next to the executable |
| FIELD_BASE_RPC | https://base.drpc.org |
| FIELD_BEACON | https://ethereum-beacon-api.publicnode.com |
| FIELD_EXECUTION | https://ethereum-rpc.publicnode.com |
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

[Base chain ID](https://docs.base.org/base-chain/api-reference/ethereum-json-rpc-api/eth_chainId) · [USDC](https://developers.circle.com/stablecoins/usdc-contract-addresses) · [Uniswap deployments](https://developers.uniswap.org/docs/protocols/v3/deployments/v3-base-deployments) · [Aerodrome contracts](https://github.com/aerodrome-finance/contracts) · [Compound III deployment](https://github.com/compound-finance/comet/blob/main/deployments/base/usdc/roots.json) · [ERC-4337](https://ercs.ethereum.org/ERCS/erc-4337) · [EntryPoint releases](https://github.com/eth-infinitism/account-abstraction/releases)
