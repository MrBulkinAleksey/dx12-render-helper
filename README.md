# dx12-render-helper

Universal x64 DirectX 12 render helper process providing:

- **Upscaling & Frame Generation:** NVIDIA DLSS, AMD FSR 3.1 / 4.x, FSR Frame Generation, and optional Own Frame Interpolation
- **Hardware Ray Tracing (DXR 1.1):** reflections, diffuse GI, adaptive irradiance probes, volumetric fog, local/sun shadows, and NVIDIA NRD denoising
- **Neural Rendering:** optional DLSSNR-AMD runtime (`renderer_dlssnr.hpp` / `nrproxy.hlsl`) with multi-pass tapering, scaled proxy decode, and every-other-frame motion-reprojected interleaving
- **Shared-Memory IPC SDK (`include/`):** `upscaler_protocol.hpp`, `raytracing_scene_protocol.hpp`, and `renderer/*.hpp` for 32-bit or 64-bit host games (native Windows D3D9/D3D11/D3D12 and Wine/Proton DXVK)

## Standalone Build

```powershell
python build_standalone.py --zip dist/dx12-render-helper.zip
```

## Rendering checks

Build each host against its pinned helper. Keep both binaries from that build together.
The HDR alpha and specular guides are opt-in. Hosts using the previous packing keep
their existing behavior. For comparisons use the same scene, weather, camera path,
render resolution and DXR target. Turn off frame generation, warm the shaders and
capture three runs per setting. Save the helper log before restarting the game.

- Try a thin fence at two distances, and check contact shadows under a vehicle.
  Confirm `sigma sun 1` for the solar test. Local lamp shadows use a separate pass.
- Enable probes and cross a doorway, then drive under a bridge. The near, middle
  and far grids share 2,048 scheduled slots at six rays each. The quality flag
  `DisableAdaptiveGI` selects the original single grid and disables skyline shading.
- With enhanced FSR/DLSS inputs and frame generation off, set the environment
  variable `DX12_HELPER_MOTION_DEBUG=1` before launch. The diagnostic replaces
  the upscaled image. Red shows incoming log-luminance error and green shows
  remaining error after preparation. Yellow means both disagree. Dark blue
  excludes sky, invalid history, off-screen samples and depth mismatches. Flashes
  can change brightness even when motion is correct. Clear the variable and
  restart before collecting timings.

Compare `FEAR.RenderFix.Helper.log` or `GTAIV.EFLC.FusionFix.UpscalerHelper.log`
from repeated runs with the following command.

```sh
python tools/compare_dxr.py --skip 1 before.log after.log
```

Each row reports the median of each logged statistic over complete 300-frame
windows after warm-up. The p50/p95/p99 columns summarize DXR time within those
windows. They are not percentiles over the whole run. Stage columns use window
averages where present, join includes setup, target and pressure are end-of-window
samples. Timings are milliseconds, pressure is unitless. Async compute overlaps
graphics, so do not sum queues. Measure presented frame times separately.

Run `python -B tools/test_compare_dxr.py` to test the parser. On Linux,
`DXC=/path/to/dxc tests/test_motion.sh` compiles the production input and
diagnostic shaders to SPIR-V and checks synthetic motion, disocclusion, reset
and fallback cases. It requires a Vulkan loader and headers, a compute device
supporting extended storage image formats and a C++20 compiler with `_Float16`.
The test uses FP32 storage images and explicitly round-trips the half-encoded
history. It does not exercise Direct3D resource transitions or the upscaler SDK.

For A/B tests with MotionRepair enabled, set `DX12_HELPER_QUEUE_REPAIR=1`
before launching the helper. Depth and contrast checks stay in PrepareInputs.
Only surviving coordinates enter a 4 MiB queue for indirect search. Overflow
keeps incoming motion and raises reactivity. Unsupported R16F loads or a failed
allocation retain inline search. Compare total input preparation including
barriers on frames with and without missing vectors.

Use `DX12_HELPER_QUEUE_REPAIR=2` to compact candidates within each 8x8
workgroup instead. This mode needs no additional allocation or indirect
dispatch and falls back to inline search for dimensions not divisible by 8.
Both experiments are off by default. Run `tests/test_motion.sh` to compare
all three versions against known translations and invalid history on Vulkan.
