# Jellyfin for POWER8 (ppc64le)

Jellyfin Media Server running on IBM POWER8 with .NET 10 on Fedora 43.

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

## What's Different

Microsoft doesn't ship .NET for POWER — Fedora does. This image:

- Uses **Fedora 43** with native .NET 10.0.103 (ppc64le)
- Patches **sass-embedded** → pure JS sass (no Dart VM for POWER)
- Removes **SkiaSharp** dependency (no native lib for ppc64le)
- Uses `UseAppHost=false` (no apphost runtime for ppc64le on NuGet)
- Requires `DOTNET_ROLL_FORWARD=LatestMajor` (app targets net9.0, runtime is .NET 10)

## Build

```bash
git clone --recurse-submodules https://github.com/jellyfin/jellyfin-packaging.git
cd jellyfin-packaging
# Copy Dockerfile.ppc64le to docker/
podman build -f docker/Dockerfile.ppc64le -t jellyfin-power8:latest .
```

## Limitations

- No image processing (SkiaSharp/thumbnails) — uses NullImageEncoder
- CPU-only transcoding (no GPU on POWER8)
- 160 POWER8 threads make up for it 💪

## Hardware

Built and tested on IBM S822 (8335-GCA):
- Dual POWER8, 20 cores / 160 threads (SMT8)
- 128GB RAM
- Fedora 43 Server (ppc64le)

## Related

- [.NET 8 on POWER8 build guide](https://github.com/felipedbene/dotnet-power8)
- [Blog post](https://debene.dev/posts/dotnet-power8-what-microsoft-wont-ship/)
