# Sources

All read on 25 December 2026. Field links are pinned to `8972cea8bbd7992c254f60e83bccfef1707609e2`.

| Claim | Source | Source date |
| --- | --- | --- |
| 8 commits, tags 0.0.0 and 0.0.1, their dates | git history of https://github.com/evmts/wallet | 16 to 18 Dec 2026 |
| What works, what is risky or missing, the warning, MCP config | https://github.com/evmts/wallet/blob/8972cea8bbd7992c254f60e83bccfef1707609e2/README.md | 18 Dec 2026 |
| Frame: 1,445 commits, 63 tags, 9 Mar 2018 to 1 Feb 2025 | git history of https://github.com/floating/frame at `dac4378979fe1f490f4d0bf141dc19c201d2cb58` | 1 Feb 2025 |
| Rabby Desktop: 1,172 commits, 111 tags, 30 Aug 2022 to 9 Mar 2026 | git history of https://github.com/RabbyHub/RabbyDesktop at `39b04238052ba559ccae1c962cbafcfb3286ca4c` | 9 Mar 2026 |
| Tool list, replies, lease length | `evidence/product.json`, recorded from `src/mcp.zig` | 25 Dec 2026 |
| Lease renewal about every 1.4 s | `src/view.zig` L134 and L151 (4 ticks of 350 ms) | 18 Dec 2026 |
| Seven calls, block ranges, chain rewrite | `evidence/engineering.json`, recorded from `src/work.zig` and `src/ethereum.zig` with fixture data | 25 Dec 2026 |

Commit counts cover the default branch; tag counts cover every tag in the repository.
Recount with `git rev-list --count HEAD`, `git tag | wc -l` and `git log --format=%cI`.

## Unavailable

| Figure | Why |
| --- | --- |
| Users, growth | No figure in the repository |
| Downloads, stars, issues | api.github.com refused this session |
| Homebrew install counts for other wallets | formulae.brew.sh was blocked by the network policy |

These are unknown, not zero.
