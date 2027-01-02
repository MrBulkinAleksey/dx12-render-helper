#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for stage in PrepareInputs SpatialFallback; do
    "${DXC:-dxc}" -spirv -T cs_6_0 -E "$stage" -fvk-use-dx-layout \
        -fvk-u-shift 9 0 -fvk-b-shift 17 0 -Fo "$tmp/$stage.spv" upscaleinputs.hlsl
done
for stage in PrepareInputs ClearRepair RepairQueued; do
    "${DXC:-dxc}" -D QUEUED_REPAIR=1 -spirv -T cs_6_0 -E "$stage" -fvk-use-dx-layout \
        -fvk-u-shift 9 0 -fvk-b-shift 17 0 -Fo "$tmp/$stage-q.spv" upscaleinputs.hlsl
done
"${CXX:-c++}" -std=c++20 -Wall -Wextra -Werror -I. tests/motion_vulkan.cpp -lvulkan -o "$tmp/motion"
"$tmp/motion" "$tmp/PrepareInputs.spv" "$tmp/SpatialFallback.spv"
"$tmp/motion" "$tmp/PrepareInputs-q.spv" "$tmp/SpatialFallback.spv" "$tmp/ClearRepair-q.spv" "$tmp/RepairQueued-q.spv"
"${DXC:-dxc}" -spirv -T cs_6_0 -E PrepareInputs -D GROUP_REPAIR=1 -fvk-use-dx-layout \
    -fvk-u-shift 9 0 -fvk-b-shift 17 0 -Fo "$tmp/group.spv" upscaleinputs.hlsl
"$tmp/motion" "$tmp/group.spv" "$tmp/SpatialFallback.spv"
