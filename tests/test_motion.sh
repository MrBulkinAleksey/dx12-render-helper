#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for stage in PrepareInputs SpatialFallback; do
    "${DXC:-dxc}" -spirv -T cs_6_0 -E "$stage" -fvk-use-dx-layout \
        -fvk-u-shift 9 0 -fvk-b-shift 15 0 -Fo "$tmp/$stage.spv" upscaleinputs.hlsl
done
"${CXX:-c++}" -std=c++20 -Wall -Wextra -Werror -I. tests/motion_vulkan.cpp -lvulkan -o "$tmp/motion"
"$tmp/motion" "$tmp/PrepareInputs.spv" "$tmp/SpatialFallback.spv"
