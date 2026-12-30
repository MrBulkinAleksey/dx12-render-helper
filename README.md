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
