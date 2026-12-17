#!/bin/bash
# Installed outside the checkout. Only a trusted main can run on this Mac.
set -euo pipefail
umask 077
root="$HOME/.local/share/field-ci"
mkdir -p "$root/home"
cd "$root"
export PATH="$root/zig-aarch64-macos-0.17.1:$HOME/.bun/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export HOME="$root/home" GIT_TERMINAL_PROMPT=0
if [[ ! -d repo.git ]]; then git init --bare -q repo.git; fi
git -C repo.git fetch --quiet --depth=1 --no-tags https://github.com/evmts/wallet.git refs/heads/main
sha=$(git -C repo.git rev-parse FETCH_HEAD)
if [[ -f last && $(cat last) = "$sha" ]]; then exit 0; fi
dir=$(mktemp -d "$root/job-XXXXXX")
trap 'rm -r "$dir"' EXIT
git -C repo.git archive "$sha" | tar -xf - -C "$dir"
cd "$dir"
result=0
env -i HOME="$HOME" PATH="$PATH" FIELD_REVISION="$sha" node checks/run.mjs > "$root/$sha.log" 2>&1 || result=$?
if [[ -s .vibe/usage.jsonl ]]; then cat .vibe/usage.jsonl >> "$root/usage.jsonl"; fi
echo "$sha" > "$root/last"
exit "$result"
