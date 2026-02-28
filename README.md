# Jellyfin 10.11 for IBM POWER8 (ppc64le)

Running Jellyfin Media Server on IBM POWER8 with .NET 10 on Fedora 43 — because 160 threads of raw POWER deserve a media server.

## Quick Start

```bash
podman pull ghcr.io/felipedbene/jellyfin-power8:latest

podman run -d --name jellyfin -p 8096:8096 \
  -e DOTNET_ROLL_FORWARD=LatestMajor \
  -v ~/jellyfin-config:/config:Z \
  -v ~/jellyfin-cache:/cache:Z \
  -v /path/to/media:/media:ro \
  ghcr.io/felipedbene/jellyfin-power8:latest
```

Then open `http://<your-ip>:8096` and set up your libraries.

## Why This Exists

Jellyfin's official Docker image only ships `amd64` and `arm64`. IBM POWER (ppc64le) is left out. Microsoft doesn't ship .NET for POWER either — but **Fedora does**.

This image builds Jellyfin entirely from source using Fedora 43's native .NET 10 SDK for ppc64le.

## What's Patched

Building Jellyfin on POWER requires several workarounds. Here's what we hit and how we fixed it:

| Problem | Root Cause | Fix |
|---------|-----------|-----|
| **sass-embedded fails** | Dart VM has no ppc64le binary | Replace with pure JS `sass@^1.77.0`, patch webpack config |
| **SDK version mismatch** | `global.json` requires 9.0, Fedora has 10.0 | Change `rollForward` to `latestMajor` |
| **NuGet restore fails** | `Microsoft.NETCore.App.Host.linux-ppc64le` doesn't exist | Build with `-p:UseAppHost=false` |
| **SkiaSharp crashes** | No native `libSkiaSharp.so` for ppc64le | Remove Skia project reference, force `NullImageEncoder` |
| **Runtime won't start** | App targets `net9.0`, runtime is .NET 10 | Set `DOTNET_ROLL_FORWARD=LatestMajor` |

## Build From Source

```bash
# Clone the official packaging repo with submodules
git clone --recurse-submodules https://github.com/jellyfin/jellyfin-packaging.git
cd jellyfin-packaging

# Download our ppc64le Dockerfile
curl -O https://raw.githubusercontent.com/felipedbene/jellyfin-power8/main/Dockerfile
cp Dockerfile docker/Dockerfile.ppc64le

# Build (takes ~20 min on POWER8 — webpack is the bottleneck)
podman build -f docker/Dockerfile.ppc64le -t jellyfin-power8:latest .
```

## Limitations

- **No image processing** — SkiaSharp (Google Skia) has no ppc64le native library. Thumbnails and image manipulation are disabled (`NullImageEncoder`). Media playback is unaffected.
- **CPU-only transcoding** — No GPU on POWER8, but 160 threads (SMT8) of POWER8 handle software transcoding surprisingly well.
- **ffmpeg-free** — Uses Fedora's `ffmpeg-free` package (no patent-encumbered codecs). Swap with RPM Fusion's `ffmpeg` for full codec support.

## Hardware

Built and tested on an IBM S822 (8335-GCA):

- **CPU:** Dual POWER8, 20 cores / 160 threads (SMT8), 3.49 GHz
- **RAM:** 128 GB
- **Storage:** 477 GB NVMe
- **OS:** Fedora 43 Server (ppc64le)
- **Kernel:** 6.18.13-200.fc43.ppc64le

## Image Details

| Component | Version |
|-----------|---------|
| Jellyfin Server | 10.11.0 |
| Jellyfin Web | 10.11.0 |
| .NET Runtime | 10.0 |
| Base Image | Fedora 43 |
| FFmpeg | ffmpeg-free (Fedora) |
| Architecture | ppc64le |

## Related Projects

- **[felipedbene/dotnet-power8](https://github.com/felipedbene/dotnet-power8)** — Building .NET 8 SDK entirely from source on POWER8 (the hard way)
- **[Blog: What Microsoft Won't Ship](https://debene.dev/posts/dotnet-power8-what-microsoft-wont-ship/)** — The full story of running .NET on POWER

## License

The Dockerfile and build scripts in this repo are MIT licensed. Jellyfin itself is licensed under the [GNU GPL v2](https://github.com/jellyfin/jellyfin/blob/master/LICENSE).
