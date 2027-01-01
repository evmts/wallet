# Field (evmts/wallet) in three short videos

Three silent, captioned 1280x720, 24 fps videos about `evmts/wallet` at
`8972cea8bbd7992c254f60e83bccfef1707609e2`.

| Video | Length | Story |
| --- | --- | --- |
| state | 70 s | How old Field is, what works, which usage figures are unavailable, and older desktop wallets |
| product | 78 s | An MCP agent pins a panel, cannot sign, and loses access when its lease ends |
| engineering | 85 s | One Sync click traced from the button to SQLite, including a chain rewrite |

## Render

Needs Python 3.10+, Pillow, ffmpeg with libx264, and the DejaVu fonts in
`/usr/share/fonts/truetype/dejavu` (change `FONT_DIR` in `kit.py` if yours are elsewhere).
Made with Pillow 13.0.0 and ffmpeg 6.1.

```sh
python3 render.py all --out out        # or: state, product, engineering
python3 render.py --stills --out out   # last frame of each scene, for a quick look
python3 checks.py --repo /path/to/wallet --movies out
```

Captions are drawn into the picture and written to `captions/*.vtt`. Both come from the same list in
`scenes.py`, so a voiceover can use the VTT timings. There is no audio stream.

## Re-record the examples

```sh
pip install --target zig ziglang==0.17.1
python3 run_examples.py --repo /path/to/wallet --zig "$PWD/zig/ziglang/zig" --work /tmp/field-videos
```

This needs Linux with `libcurl.so.4` and `libsqlite3.so.0`. It compiles Field's unmodified Zig modules
with `harness/harness.zig`, then writes `evidence/product.json` and `evidence/engineering.json`.
Lease timings vary slightly from run to run.

- **Product:** real `src/mcp.zig` over stdio. The harness grants and revokes the lease in place of the
  Agents button.
- **Engineering:** real `src/work.zig`, `ethereum.zig`, `rpc.zig` and `store.zig` in trusted mode. The
  Ethereum node is a loopback fixture with invented blocks, balances and logs.

## Not covered

- The Mac app was not run. Statements about its window come from `src/view.zig` and the README.
- No public RPC endpoint, ZEVM node, key or live transaction was used.
- Users, downloads, stars, issues and growth are shown as unavailable. See `CITATIONS.md`.
