# WireCamSender (v1.4.0 — iOS 16–27 Cinematic Blur, Pro Camera & USB Sensor Bridge)

**WireCamSender** turns an iPhone into a **Pro Cinema Camera + ultra-low-latency wired USB camera & 48 kHz PCM microphone sensor** for Windows PCs (`usbmuxd`), built with native **iOS 26/27 Liquid Glass (`UIGlassEffect`)** UI and real-time Neural Engine **Cinematic Background Bokeh Blur**.

- **Live iPhone Download Hub**: https://malikhan96.github.io/WireCamSender/
- **Direct `.ipa` Download (`v1.4.0`)**: https://github.com/malikhan96/WireCamSender/releases/download/latest/WireCamSender.ipa
- **AltStore / SideStore Source**: https://github.com/malikhan96/WireCamSender/releases/download/latest/altstore-source.json

---

## Key Features (`v1.4.0`)

- **Real-Time iPhone Cinematic Background Blur (`ƒ/1.4` – `ƒ/16.0`)**:
  - Powered by Apple's Neural Engine (`VNGeneratePersonSegmentationRequest`) + Metal-backed `CIContext` (`CinematicBokehProcessor.swift`) with zero overhead when disabled.
  - Works across **Back & Front lenses** on live viewfinder (`AVSampleBufferDisplayLayer`), recorded video (`AVAssetWriter`), wired USB stream (`VTCompressionSession`), and snapped Portrait photos (`.accurate` segmentation quality).
  - **1-Tap `ƒ` Bottom Dock Toggle** (displays active aperture e.g. `ƒ2.0`) + **Pro Drawer `Blur ƒ` Tab** with smooth **`ƒ/1.4`–`ƒ/16.0`** aperture slider and **Studio Light** subject-pop background dim (`-0.40 EV`).
- **Wired USB Streaming (`127.0.0.1:23456` via `usbmuxd`)**:
  - Zero-B-frame `VTCompressionSession` H.264 / HEVC (8-bit & 10-bit `Main10`) or raw NV12 / BGRA frames tagged with monotonic `CMTime` PTS timestamps + uncompressed 48 kHz 16-bit LE PCM audio.
  - Non-blocking drop-on-backpressure with instant IDR keyframe recovery and automatic reconnect after cable unplugs, phone calls, or background transitions.
- **iPhone 15 Pro+ Cinema Pipeline**:
  - **Apple Log (10-bit HEVC Main10)**, **HLG BT.2020 HDR (10-bit)**, **P3 Wide Color**, and **Rec.709 SDR**.
  - **Cinema 24 fps**, 30 fps, and 60 fps presets up to 4K60, plus **180° Shutter Angle Lock** (`1/48s` at 24 fps, `1/60s` at 30 fps, `1/120s` at 60 fps).
  - **Optical Focal-Length Wheel**: `0.5` (Ultra-Wide), `1×` (tap to cycle **`24mm` / `28mm` / `35mm`**), `2×` (`48mm` crop), `3×` (Telephoto) + pinch zoom & camera flip.
  - **Optical A ↔ B Rack-Focus Puller**: Save foreground/background focus marks and trigger smooth eased optical focus pulls locally or remotely from PC (`rackFocus`).
  - **Stabilization & Guides**: `Off (0-Delay)`, `Standard`, `Cinematic`, `Cinematic Extended`, `Action Enhanced`; preview-only **2.39:1 Cinema Scope**, **9:16 Vertical**, **Rule-of-Thirds Grid**, and **CoreMotion Horizon Level**.
- **Pro Camera Record & Click Picture**:
  - **Cinema Record Button**: Morphs red circle ↔ stop square with live `00:00` REC timer, hardware HEVC/10-bit Log + 48 kHz AAC recording saved straight to **Photos** (zero background recording when only streaming over USB).
  - **Click Picture Shutter**: Dedicated photo shutter button with HEIF, Portrait Bokeh, & **Apple ProRAW (DNG)** (`•••` menu), Photo Flash (`Off / Auto / On`), **3s / 10s Self-Timer**, and last-shot thumbnail preview.
  - **Live 48 kHz Audio VU Meter** & **Zero-Overhead OLED Blackout Mode** (detaches preview, blur layer & glass rendering completely to minimize heat and battery drain; double-tap to wake).

---

## Project Structure

```text
WireCamSender/
├── .github/workflows/
│   ├── build-ipa.yml               # Automated Xcode 26 SDK unsigned IPA & Release builder
│   └── build-signed-ota.yml        # Optional signed Safari OTA IPA workflow (with Apple cert secrets)
├── docs/
│   └── index.html                  # Mobile-friendly GitHub Pages download hub
├── altstore-source.json            # AltStore / SideStore source manifest
├── project.yml                     # XcodeGen project specification
├── PROTOCOL.md                     # Exact 32-byte binary wire protocol & JSON schemas
├── README.md                       # Setup, sideloading & Windows usbmuxd pairing guide
└── WireCamSender/
    ├── Assets.xcassets/            # Custom 1024x1024 iOS AppIcon
    ├── Info.plist                  # Camera, Microphone & Photos usage descriptions
    ├── AppDelegate.swift           # UIKit entry point
    ├── SceneDelegate.swift         # Direct root window boot
    ├── PacketFramer.swift          # 32-byte header, Annex-B NALU framing, raw NV12/BGRA packer
    ├── ControlProtocol.swift       # Codable PC->iPhone commands & iPhone->PC telemetry
    ├── USBTransportServer.swift    # 127.0.0.1:23456 NWListener (TCP_NODELAY, drop-on-backpressure)
    ├── CinematicBokehProcessor.swift # Neural Engine Vision segmentation + Metal bokeh & Studio Light
    ├── CameraCaptureEngine.swift   # AVFoundation Pro Cinema + VideoToolbox + ProRAW + AVAssetWriter + PCM
    └── MinimalViewController.swift # Native iOS 26/27 Liquid Glass Pro Camera UI, Blur Preview & OLED Blackout
```

---

## 1. Installing on iPhone (Windows — No Mac Needed)

1. Download **`WireCamSender.ipa`** from the [Latest Release](https://github.com/malikhan96/WireCamSender/releases/tag/latest) (or via PowerShell):
   ```powershell
   Invoke-WebRequest -Uri "https://github.com/malikhan96/WireCamSender/releases/download/latest/WireCamSender.ipa" -OutFile "$HOME\Desktop\WireCamSender.ipa"
   ```
2. Install onto your iPhone using either:
   - **Sidelight** (https://github.com/second-light/Sidelight/releases) — Free, open-source, **no iTunes required on Windows**.
   - **Sideloadly** (https://sideloadly.io/) — Requires Apple's standalone web `.exe` iTunes/iCloud (not Microsoft Store versions).
   - **SideStore / AltStore** — Add `https://github.com/malikhan96/WireCamSender/releases/download/latest/altstore-source.json`.
3. On your iPhone:
   - **Settings → General → VPN & Device Management → [Your Apple ID] → Trust**
   - **Settings → Privacy & Security → Developer Mode → ON**

### Building via Xcode (macOS)
```bash
xcodegen generate --spec project.yml
open WireCamSender.xcodeproj
```
Set your **Signing Team** and unique **Bundle Identifier**, select **Release**, and press **Cmd + R**.

---

## 2. Pairing the iPhone Listener Port with Windows `usbmuxd`

`WireCamSender` binds strictly to `127.0.0.1:23456` on the iPhone loopback interface (wired USB only; never triggers Local Network privacy prompts).

- **With `iproxy`**:
  ```powershell
  iproxy 23456:23456
  ```
  Then connect your Windows PC app via TCP (`TCP_NODELAY = 1`) to `127.0.0.1:23456`.
- **Direct native `usbmuxd`**: Connect to Apple Mobile Device Service on `127.0.0.1:27015`, request `ListDevices`, then send `Connect` with `PortNumber = htons(23456)` (`0xA05B` / `41051`). Once `Result.Number == 0`, begin parsing 32-byte `WCM1` frames per [PROTOCOL.md](PROTOCOL.md).
