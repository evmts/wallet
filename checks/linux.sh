#!/bin/sh
set -eu
case $(uname -m) in
  x86_64) sum=ea6cc5d87b033cf0aedfbc8f9549a908cae6c50ac31f1698188fa48a74524b54
    wheel=59/e3/2a34676370a11c36b7cd04ffb2439c1089c0530cf4b01408c77cf7f8d9c3/ziglang-0.17.1-py3-none-manylinux_2_12_x86_64.manylinux2010_x86_64.musllinux_1_1_x86_64.whl ;;
  aarch64) sum=b7c5f02fccd40f89b999ee16a1f5ddced56e6182370f8affe494bcf8a28cf07e
    wheel=91/72/bb7c4f098ba3e535fa2ebefd9f26327ba63fb0672562959255cb5dd37aff/ziglang-0.17.1-py3-none-manylinux_2_17_aarch64.manylinux2014_aarch64.musllinux_1_1_aarch64.whl ;;
  *) exit 1 ;;
esac
mkdir -p .vibe
curl --retry 2 -fsSL "https://files.pythonhosted.org/packages/$wheel" -o .vibe/zig.whl
echo "$sum  .vibe/zig.whl" | sha256sum -c -
python3 -m zipfile -e .vibe/zig.whl .vibe/sdk
chmod +x .vibe/sdk/ziglang/zig
