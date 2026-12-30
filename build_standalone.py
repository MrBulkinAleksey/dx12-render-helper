"""Standalone x64 build script for dx12-render-helper.exe.

Fetches FidelityFX SDK and NVIDIA DLSS SDK headers/libs, builds NVIDIA NRD,
compiles all DXR + Neural Rendering HLSL shaders via DXC, and compiles main.cpp
into bin/dx12-render-helper.exe.
"""

import argparse
import os
import shutil
import subprocess
from pathlib import Path
from urllib.request import urlopen
from zipfile import ZIP_DEFLATED, ZipFile

FFX_COMMIT = "7539ae8b6568ad29ed78a753404351daf3b5cca7"  # AMD FSR SDK v2.4.0
FFX_URL = f"https://raw.githubusercontent.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/{FFX_COMMIT}/Kits/FidelityFX"
FFX_HEADERS = (
    "api/include/ffx_api.h",
    "api/include/ffx_api_loader.h",
    "api/include/ffx_api_types.h",
    "api/include/dx12/ffx_api_dx12.h",
    "upscalers/include/ffx_upscale.h",
    "framegeneration/include/ffx_framegeneration.h",
    "framegeneration/include/ffx_framegeneration_api_types.h",
    "framegeneration/include/dx12/ffx_api_framegeneration_dx12.h",
)
FFX_DLLS = (
    "amd_fidelityfx_loader_dx12.dll",
    "amd_fidelityfx_upscaler_dx12.dll",
    "amd_fidelityfx_framegeneration_dx12.dll",
)

DLSS_URL = "https://raw.githubusercontent.com/NVIDIA/DLSS/main"
DLSS_HEADERS = (
    "include/nvsdk_ngx.h",
    "include/nvsdk_ngx_defs.h",
    "include/nvsdk_ngx_helpers.h",
    "include/nvsdk_ngx_helpers_cuda.h",
    "include/nvsdk_ngx_helpers_d3d.h",
    "include/nvsdk_ngx_loader.h",
    "include/nvsdk_ngx_params.h",
)
DLSS_LIB = "lib/Windows_x86_64/x64/nvsdk_ngx_s.lib"


def fetch(url: str, target: Path) -> Path:
    if target.exists() and target.stat().st_size > 0:
        return target
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_suffix(target.suffix + ".download")
    with urlopen(url, timeout=60) as resp, tmp.open("wb") as out:
        shutil.copyfileobj(resp, out)
    tmp.replace(target)
    return target


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--build-dir", default="build")
    parser.add_argument("--bin-dir", default="bin")
    parser.add_argument("--exe-name", default="dx12-render-helper.exe")
    parser.add_argument("--sdk-dir", default=os.environ.get("WindowsSdkDir", ""))
    parser.add_argument("--zip", dest="zip_path", default="")
    args = parser.parse_args()

    repo = Path(__file__).resolve().parent
    build_dir = (repo / args.build_dir).resolve()
    bin_dir = (repo / args.bin_dir).resolve()
    sdk_dir = build_dir / "sdk"
    build_dir.mkdir(parents=True, exist_ok=True)
    bin_dir.mkdir(parents=True, exist_ok=True)

    ffx_root = sdk_dir / "ffx"
    for rel in FFX_HEADERS:
        fetch(f"{FFX_URL}/{rel}", ffx_root / rel)
    ffx_license = fetch(f"{FFX_URL}/docs/license.md", ffx_root / "docs/license.md")
    ffx_dlls = [fetch(f"{FFX_URL}/signedbin/{dll}", bin_dir / dll) for dll in FFX_DLLS]

    dlss_root = sdk_dir / "dlss"
    for rel in DLSS_HEADERS:
        fetch(f"{DLSS_URL}/{rel}", dlss_root / rel)
    fetch(f"{DLSS_URL}/{DLSS_LIB}", dlss_root / DLSS_LIB)

    pwsh = shutil.which("pwsh") or shutil.which("powershell") or "powershell"
    subprocess.run([
        pwsh, "-NoProfile", "-ExecutionPolicy", "Bypass",
        "-File", str(repo / "prepare_nrd.ps1"),
        "-BuildDir", str(build_dir),
        "-BinDir", str(bin_dir),
    ], check=True)

    shader_cmd = [
        pwsh, "-NoProfile", "-ExecutionPolicy", "Bypass",
        "-File", str(repo / "compile_shaders.ps1"),
        "-BuildDir", str(build_dir),
    ]
    if args.sdk_dir:
        shader_cmd += ["-SdkDir", args.sdk_dir]
    subprocess.run(shader_cmd, check=True)

    exe_path = bin_dir / args.exe_name
    subprocess.run([
        "cl", "/nologo", "/std:c++latest", "/EHsc", "/O2", "/MT", "/utf-8",
        "/D_WINDOWS", "/D_CRT_SECURE_NO_WARNINGS", "/DUNICODE", "/D_UNICODE", "/DNDEBUG",
        f"/I{build_dir}",
        f"/I{repo / 'include'}",
        f"/I{dlss_root / 'include'}",
        f"/I{ffx_root / 'api/include'}",
        f"/I{ffx_root / 'upscalers/include'}",
        f"/I{ffx_root / 'framegeneration/include'}",
        str(repo / "main.cpp"),
        f"/Fe:{exe_path}",
        "/link", "/SUBSYSTEM:WINDOWS",
        f"/LIBPATH:{dlss_root / 'lib/Windows_x86_64/x64'}",
        "d3d12.lib", "dxgi.lib", "shell32.lib", "user32.lib", "gdi32.lib", "advapi32.lib", "ole32.lib", "nvsdk_ngx_s.lib",
    ], cwd=build_dir, check=True)

    if args.zip_path:
        zip_out = Path(args.zip_path)
        zip_out.parent.mkdir(parents=True, exist_ok=True)
        with ZipFile(zip_out, "w", ZIP_DEFLATED, compresslevel=3) as zf:
            zf.write(exe_path, exe_path.name)
            for dll in ffx_dlls:
                zf.write(dll, dll.name)
            zf.write(ffx_license, "AMD-FSR-SDK-LICENSE.md")
            for nrd_file in bin_dir.glob("FusionFix.NRD.*"):
                zf.write(nrd_file, nrd_file.name)


if __name__ == "__main__":
    main()
