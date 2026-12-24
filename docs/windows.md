# apksim on Windows (Docker Desktop / WSL2)

There is no native Windows build. `apksim.ps1` runs the Linux image (docs/linux-docker.md) in Docker Desktop and
translates Windows paths. Everything the Linux image does works: headless runs, screenshots, the control channel,
instrumented tests, and `apksim serve` for an interactive session in your browser. There is no native window.

## Requirements

- Windows 10/11 x64 (or ARM64) with Docker Desktop, WSL2 backend, running.
- PowerShell 5.1 or 7. If scripts are blocked: `powershell -ExecutionPolicy Bypass -File .\apksim.ps1 ...`

## Use

```powershell
.\apksim.ps1 pull                                            # once: ghcr.io/aglose/apksim:latest (about 1.2 GB)
.\apksim.ps1 --headless --exit-after-first-frame --shot out\app.png app-debug.apk
.\apksim.ps1 serve -Apps C:\builds                           # browser UI at http://127.0.0.1:8080 (opens itself)
.\apksim.ps1 control app-debug.apk -Port 7400                # control channel on 127.0.0.1:7400, drive with scripts\drive.py
.\apksim.ps1 instrument app-debug.apk app-debug-androidTest.apk --xml out\junit.xml
.\apksim.ps1 shell
```

- Files under the current folder are used in place. Other existing files or folders are mounted into the container.
  Output paths (`--shot`, `--xml`) must be under the current folder.
- `serve` binds to loopback only and requires a token. The script creates it once in
  `%LOCALAPPDATA%\apksim\serve-token` and opens the page with it. Treat it as a password.
- Translated classes and app data persist in the Docker volume `apksim-cache`
  (`APKSIM_CACHE_VOLUME` to change, `docker volume rm apksim-cache` to reset).
- `APKSIM_IMAGE` pins an image, e.g. `ghcr.io/aglose/apksim:0.105.0`. Pin one in CI: a release can change how apps
  translate.

## Limits

- No native window, Metal or VideoToolbox: rendering is Mesa on the CPU, as in docs/linux-docker.md "What differs from
  the Mac".
- APK native libraries must match the container's CPU: `x86_64` on an x64 PC, `arm64-v8a` on Windows on ARM. Most APKs
  ship both.
- `apksim.ps1` is a wrapper around the Linux image. The macOS-only commands in the README (menu bar, `--window`,
  `apksim os`, Beam) are not available.
- Files on `C:` are read through Docker Desktop's file sharing: put large APK sets in the WSL2 filesystem if I/O is slow.

## Not done

A native Windows port (Win32 window, D3D/Vulkan graphics in place of Metal, Media Foundation in place of
VideoToolbox, and a Windows version of the ELF loader and bionic shim) is a separate, much larger project.
