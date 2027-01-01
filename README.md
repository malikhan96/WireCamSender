# WireCamSender (iOS 16+ USB Camera Sensor Bridge)

`WireCamSender` turns an iPhone into a dumb, ultra-low-latency wired camera + 48 kHz PCM microphone sensor for a Windows PC host over USB (`usbmuxd`). Zero on-device recording, zero CoreImage/Metal filters, zero B-frames.

## Project Structure

```text
WireCamSender/
├── WireCamSender.xcodeproj/
│   └── project.pbxproj             # Ready-to-open Xcode project (iOS 16+)
├── project.yml                     # Optional XcodeGen manifest
├── PROTOCOL.md                     # Exact 32-byte binary wire protocol & JSON schemas
├── README.md                       # Build, sideloading & Windows usbmuxd pairing guide
└── WireCamSender/
    ├── Info.plist                  # Camera/Mic usage descriptions & UI configuration
    ├── AppDelegate.swift           # UIKit lifecycle entry point
    ├── SceneDelegate.swift         # Direct root window boot (no Storyboards)
    ├── PacketFramer.swift          # 32-byte header, Annex-B NALU framing, raw NV12/BGRA packer
    ├── ControlProtocol.swift       # Codable PC->iPhone commands & iPhone->PC telemetry
    ├── USBTransportServer.swift    # 127.0.0.1:23456 NWListener (TCP_NODELAY, drop-on-backpressure)
    ├── CameraCaptureEngine.swift   # AVFoundation capture + VideoToolbox zero-B-frame encoder + PCM
    └── MinimalViewController.swift # Minimal HUD, OLED blackout preview detach, thermal/battery monitor
```

---

## 1. Building & Sideloading via Xcode

### Prerequisites
- macOS with **Xcode 15+**
- iPhone running **iOS 16.0 or newer**
- Apple ID (free Personal Team works for 7-day sideloading; paid Apple Developer account gives 1-year provisioning)

### Steps
1. Open `WireCamSender/WireCamSender.xcodeproj` in Xcode (or regenerate with `xcodegen generate` using `project.yml`).
2. Select the **WireCamSender** target -> **Signing & Capabilities**:
   - Check **Automatically manage signing**.
   - Pick your **Team**.
   - Change **Bundle Identifier** from `com.wirecam.sender` to a unique reverse-DNS ID (e.g. `com.<yourname>.wirecamsender`).
3. Connect your iPhone to the Mac via USB, select it as the run destination, and press **Cmd + R** (Build & Run).
   - For lowest CPU overhead and best thermal performance, build using the **Release** scheme (`Product -> Scheme -> Edit Scheme -> Run -> Build Configuration: Release`).
4. On the iPhone, trust the developer certificate if prompted (`Settings -> General -> VPN & Device Management`), then launch **WireCamSender** and grant **Camera** and **Microphone** permissions.
5. Verify the HUD shows:
   ```text
   USB LISTENING (127.0.0.1:23456)
   ```

---

## 2. Pairing the iPhone Listener Port with Windows `usbmuxd`

Because `WireCamSender` binds strictly to `127.0.0.1:23456` on the iPhone loopback interface, it never uses Wi-Fi or triggers iOS's Local Network permission popup. Windows reaches that port directly over the USB cable via Apple's **Apple Mobile Device Service (`usbmuxd`)**.

### Prerequisite on Windows
Install **Apple Devices** (Microsoft Store) or **iTunes for Windows** (standalone installer from Apple) so the **Apple Mobile Device Service (`AMDS`)** driver and local `usbmuxd` TCP daemon (`127.0.0.1:27015`) are running.

Connect your iPhone via USB (Lightning or USB-C) and tap **Trust This Computer** on the iPhone.

### Option A: Quick Pairing with `iproxy` (`libimobiledevice`)
Install `libimobiledevice` / `usbmuxd` tools on Windows (e.g. via MSYS2, vcpkg, Scoop, or prebuilt `libimobiledevice-win32` binaries), then forward Windows local port `23456` to iPhone port `23456`:

```powershell
# Syntax: iproxy <WINDOWS_LOCAL_PORT>:<IPHONE_PORT>
iproxy 23456:23456
```

*(For older `iproxy` builds using space-separated syntax: `iproxy 23456 23456`.)*

Now your Windows PC receiver app simply opens a standard TCP client socket to:
```text
127.0.0.1:23456
```
Set `TCP_NODELAY = 1` on the Windows socket as well. As soon as your PC app connects, `WireCamSender` immediately sends:
1. A `capabilities` JSON packet (`streamType = 0x21`) listing all lenses and limits
2. An initial `telemetry` JSON packet (`streamType = 0x21`)
3. An IDR video keyframe (`streamType = 0x01`/`0x02`, `flags = keyframe | codecConfig | discontinuity`) followed by continuous video + 48 kHz PCM audio frames.

### Option B: Direct Native Windows `usbmuxd` Integration (Zero External `iproxy.exe`)
For a standalone Windows PC app (C++/C#/Rust/Python), connect directly to Apple Mobile Device Service on **`127.0.0.1:27015`** using the standard `usbmuxd` plist protocol:
1. Open TCP socket to `127.0.0.1:27015` and send a `ListDevices` (or `Listen`) plist request to obtain the connected iPhone's `DeviceID` (integer).
2. Open a **second** TCP socket to `127.0.0.1:27015` and send a `Connect` plist request with:
   - `DeviceID`: the iPhone's `DeviceID`
   - `PortNumber`: `htons(23456)` -> **`0xA05B`** (`23456` in network byte order = `41051` as uint16!)
3. Read the `Result` plist (`Number == 0` means success).
4. Once `Result == 0`, that exact TCP socket is now transparently tunneled straight to `WireCamSender`'s `127.0.0.1:23456` server—start reading 32-byte `WCM1` headers immediately!

---

## 3. Recommended USB Bandwidth Presets

| Connection | Recommended Encoding | Resolution / FPS | Bitrate / GOP | Notes |
| :--- | :--- | :--- | :--- | :--- |
| **Lightning (USB 2.0, ~250 Mbps usable)** | `h264` or `hevc` | `1080p60` | `35–50 Mbps`, `gopFrames: 30` (or `1` for All-I) | Ultra-low latency, huge headroom for color grading |
| **Lightning (USB 2.0)** | `hevc` | `4K60` | `60–100 Mbps`, `gopFrames: 30` | Hardware HEVC keeps thermals & USB bandwidth low |
| **USB-C 10 Gbps (iPhone 15/16/17 Pro)** | `rawNV12` | `1080p60` (~1.49 Gbps) | Uncompressed | Zero encode/decode latency; true raw sensor output |
| **USB-C 10 Gbps (iPhone 15/16/17 Pro)** | `hevc` (All-I) | `4K60` | `120–180 Mbps`, `gopFrames: 1` | Visually lossless intra-only with minimal heat |
