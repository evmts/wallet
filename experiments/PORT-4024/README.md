# PORT-4024: complete ETH history from one trusted block hash

Field answers "which logs mention this address?" in pages of about 84 new blocks per Sync press.
ETH transfers emit no log, so incoming ETH never appears, and light mode has no activity at all.

This slice asks "where did the account's proven state change?" instead. It needs one trusted head hash,
the kind ZEVM's light client already verifies, and trusts the RPC provider for nothing else.

- `proven-ledger/`: the candidate, in Rust on alloy. The method and its assumptions are at the top of `src/main.rs`.
- `baseline/slice.zig`: drives Field's unmodified `ethereum.zig`, `store.zig` and `mcp.zig` without the GUI.
- `fixture/`: a local go-ethereum archive chain with real proofs, latency, traffic counters and provider faults.
- `bench/run.mjs`: correctness checks against a scan of every block, negative controls and timing.

Everything runs on loopback. The keys are the public Hardhat/Anvil development keys. The token at the USDC address is a stub.

## Run

Needs Go 1.25+, Rust 1.94+, Node 22+, Zig 0.17.1, and libcurl and SQLite development files.

```sh
(cd fixture && go mod tidy && go build -o /tmp/field-fixture .)
(cd proven-ledger && cargo build --release)
/tmp/field-fixture -blocks 50400 &   # seven days of blocks; wait for "ready"
node bench/run.mjs --field <evmts/wallet checkout> --zig <zig> --ledger proven-ledger/target/release/proven-ledger
```

One account by hand, with values from `curl 127.0.0.1:18645/truth`:

```sh
proven-ledger --rpc http://127.0.0.1:18645 --account 0xf39f… --head-hash 0x… --head 50400 --from 50
```

It prints a ledger, or `REFUSED <reason>` with exit code 3 if anything fails to verify.

## Limits

- `complete` covers ETH and nonce changes. Incoming tokens still need logs.
- Several internal payments in one block appear as one exact net amount, without their senders.
- Contracts and EIP-7702 accounts can spend without a nonce change. Their unproven intervals are listed.
- A code-free address at nonce zero is only called complete with `--own-key true`.
- EIP-2935 starts with Pectra, so older blocks cannot be reached this way.
- The provider must serve `eth_getProof` for old blocks. Many do not.
