# WireCamSender Binary Protocol Specification (v1)

WireCamSender streams multiplexed video, uncompressed 48 kHz PCM audio, JSON control commands, JSON telemetry, and heartbeats over a single USB-tunneled TCP stream (`127.0.0.1:23456` on the iPhone, forwarded via Apple `usbmuxd`).

All multi-byte integer fields are **Little-Endian** (native to x86_64 Windows and ARM64 iOS) except where explicitly noted.

---

## 1. Fixed 32-Byte Packet Header

Every packet in both directions begins with an exact **32-byte** header, immediately followed by `payloadLength` bytes of payload.

| Byte Offset | Size (Bytes) | Type | Field | Description |
| :--- | :---: | :--- | :--- | :--- |
| `0` | 4 | `uint8[4]` | `magic` | Exact ASCII wire bytes: `0x57, 0x43, 0x4D, 0x31` (`"WCM1"`) |
| `4` | 1 | `uint8` | `version` | Protocol version: `0x01` |
| `5` | 1 | `uint8` | `streamType` | Identifies the payload format (see Section 2) |
| `6` | 2 | `uint16` LE | `flags` | Bitmask of frame/stream flags (see Section 3) |
| `8` | 4 | `uint32` LE | `sequenceNumber` | Per-stream monotonic sequence number (detects drops) |
| `12` | 4 | `uint32` LE | `payloadLength` | Exact byte length of payload following this header |
| `16` | 8 | `int64` LE | `ptsValue` | `CMTime.value` (monotonic host-clock numerator) |
| `24` | 4 | `int32` LE | `ptsTimescale` | `CMTime.timescale` (ticks/sec; `0` if timestamp N/A) |
| `28` | 4 | `uint32` LE | `reserved` | Always `0` in v1 (keeps header 32-byte aligned) |

### Timestamp Conversion on Windows
Both `AVCaptureVideoDataOutput` and `AVCaptureAudioDataOutput` share the same monotonic `AVCaptureSession` host clock domain:

```c
double pts_seconds = (hdr.ptsTimescale > 0)
    ? ((double)hdr.ptsValue / (double)hdr.ptsTimescale)
    : 0.0;

int64_t pts_nanoseconds = (hdr.ptsTimescale > 0)
    ? ((hdr.ptsValue * 1000000000LL) / hdr.ptsTimescale)
    : 0;
```

### Reference C / C++ Packed Struct (Windows PC Receiver)

```c
#pragma pack(push, 1)
typedef struct WirePacketHeader {
    uint8_t  magic[4];       // {'W', 'C', 'M', '1'}
    uint8_t  version;        // 0x01
    uint8_t  streamType;     // WireStreamType
    uint16_t flags;          // WirePacketFlags bitmask
    uint32_t sequenceNumber; // per-stream sequence counter
    uint32_t payloadLength;  // payload bytes immediately following header
    int64_t  ptsValue;       // CMTime.value
    int32_t  ptsTimescale;   // CMTime.timescale
    uint32_t reserved;       // 0
} WirePacketHeader;
#pragma pack(pop)
static_assert(sizeof(WirePacketHeader) == 32, "Header must be 32 bytes");
```

---

## 2. Stream Types (`streamType`)

| Value | Direction | Name | Payload Contents |
| :---: | :---: | :--- | :--- |
| `0x01` | iPhone -> PC | `videoH264` | Annex-B H.264 NALUs (`00 00 00 01` start codes). Zero B-frames. |
| `0x02` | iPhone -> PC | `videoHEVC` | Annex-B HEVC/H.265 NALUs (`00 00 00 01` start codes). Zero B-frames. |
| `0x03` | iPhone -> PC | `videoRawNV12` | 16-byte `RawVideoSubheader` + tightly packed Y plane + interleaved UV plane |
| `0x04` | iPhone -> PC | `videoRawBGRA` | 16-byte `RawVideoSubheader` + tightly packed 32-bit BGRA plane |
| `0x10` | iPhone -> PC | `audioPCM` | Uncompressed 48,000 Hz, 16-bit signed LE PCM (`int16_t`), mono or stereo interleaved |
| `0x20` | PC -> iPhone | `controlJSON` | UTF-8 JSON `ControlCommandEnvelope` (max 256 KiB) |
| `0x21` | iPhone -> PC | `telemetryJSON` | UTF-8 JSON `TelemetryEnvelope` (telemetry, capabilities, ACK, events) |
| `0xFF` | Bidirectional | `heartbeat` | Ping (PC -> iPhone) echoed verbatim as Pong (iPhone -> PC) with matching payload & PTS |

---

## 3. Flags Bitmask (`flags`)

| Bit | Mask | Name | Meaning |
| :---: | :---: | :--- | :--- |
| 0 | `0x0001` | `keyframe` | Video frame is an IDR / sync keyframe (always set on raw frames). |
| 1 | `0x0002` | `codecConfig` | Annex-B parameter sets (`SPS+PPS` for H.264, `VPS+SPS+PPS` for HEVC) are prepended before the IDR slice NALU. |
| 2 | `0x0004` | `discontinuity` | Preceding frame(s) were dropped due to USB backpressure, lens/format switch, or interruption. Flush/reset decoder reference state cleanly on this IDR. |
| 3 | `0x0008` | `rawSubheader` | Payload starts with the 16-byte `RawVideoSubheader` (set for `0x03` and `0x04`). |
| 4 | `0x0010` | `audioStereo` | For `0x10` audio: `0` = 1-channel mono, `1` = 2-channel interleaved stereo (`L, R, L, R...`). |

---

## 4. Payload Specifications

### 4.1 Compressed Video (`0x01` H.264 / `0x02` HEVC)
- Output directly from Apple `VTCompressionSession` with `RealTime = true`, `AllowFrameReordering = false` (no B-frames), `MaxFrameDelayCount = 0`.
- AVCC/HVCC 4-byte length prefixes are converted in-place to **4-byte Annex-B start codes (`00 00 00 01`)**.
- On every IDR keyframe (`flags & 0x0001`), WireCamSender prepends the active parameter sets (`flags & 0x0002`):
  - **H.264**: `[00 00 00 01][SPS][00 00 00 01][PPS][00 00 00 01][IDR NALU...]`
  - **HEVC**: `[00 00 00 01][VPS][00 00 00 01][SPS][00 00 00 01][PPS][00 00 00 01][IDR NALU...]`
- Can be fed straight into FFmpeg (`avcodec_send_packet`), Media Foundation, NVDEC, or D3D11VA without extra extradata parsing.

### 4.2 Raw Video Subheader (`0x03` NV12 / `0x04` BGRA)
For USB 3.0 USB-C iPhones (e.g., iPhone 15 Pro / 16 Pro / 17 Pro), raw pixel buffers begin with a **16-byte** little-endian subheader:

| Byte Offset | Size | Type | Field | Description |
| :--- | :---: | :--- | :--- | :--- |
| `0` | 2 | `uint16` LE | `width` | Active frame width in pixels |
| `2` | 2 | `uint16` LE | `height` | Active frame height in pixels |
| `4` | 4 | `uint32` LE | `plane0Stride` | Bytes per row for Y plane (NV12) or BGRA plane (`width` or `width * 4`) |
| `8` | 4 | `uint32` LE | `plane1Stride` | Bytes per row for UV plane (NV12: `width`), or `0` for BGRA |
| `12` | 1 | `uint8` | `colorSpace` | `0` = Rec.709 Video Range, `1` = Rec.709 Full Range, `2` = Rec.2020/P3 |
| `13` | 1 | `uint8` | `pixelFormat` | `1` = NV12 (`420v`), `2` = NV12 (`420f`), `3` = BGRA (`BGRA`) |
| `14` | 2 | `uint16` LE | `reserved` | `0` |

Immediately following byte 15:
- **NV12 (`0x03`)**: `plane0Stride * height` bytes of Y luma, followed immediately by `plane1Stride * (height / 2)` bytes of interleaved CbCr chroma.
- **BGRA (`0x04`)**: `plane0Stride * height` bytes of 8-bit `B, G, R, A` pixels.

### 4.3 Uncompressed Audio (`0x10` PCM)
- **Format**: Signed 16-bit Little-Endian Linear PCM (`S16LE`)
- **Sample Rate**: `48,000 Hz` (preferred `AVAudioSession` rate with 5 ms IO buffer in `.measurement` mode for zero AGC/coloration)
- **Channels**: `1` (mono) when `(flags & 0x0010) == 0`; `2` (stereo interleaved) when `(flags & 0x0010) != 0`.

---

## 5. JSON Control Commands (`0x20` PC -> iPhone)

Every command is a UTF-8 JSON `ControlCommandEnvelope`:

```json
// Switch to Wide 4K24 Cinema, 10-bit Apple Log HEVC, 180-degree shutter lock, 35mm crop, Cinematic Bokeh f/2.0
{
  "id": "cmd-01",
  "type": "configureVideo",
  "video": {
    "lens": "wide",
    "width": 3840,
    "height": 2160,
    "fps": 24,
    "encoding": "hevc",
    "colorProfile": "appleLog",
    "zoomFactor": 1.46,
    "shutterAngle180": true,
    "cinematicBlur": true,
    "apertureFStop": 2.0,
    "studioLight": false,
    "bitrateMbps": 80.0,
    "gopFrames": 1,
    "stabilization": "cinematic"
  }
}
```

```json
// Smooth optical cinema rack-focus pull to lens position 0.85 over 0.85s
{
  "id": "cmd-01b",
  "type": "rackFocus",
  "rackFocus": { "targetLensPosition": 0.85, "durationSec": 0.85 }
}
```

```json
// Manual Exposure (ISO 100, 1/120s shutter)
{
  "id": "cmd-02",
  "type": "setExposure",
  "exposure": { "mode": "manual", "iso": 100, "shutterDurationSec": 0.0083333 }
}
```

```json
// Lock Focus at manual lens position (0.0 near .. 1.0 infinity)
{
  "id": "cmd-03",
  "type": "setFocus",
  "focus": { "mode": "manual", "lensPosition": 0.65 }
}
```

```json
// Manual White Balance (5600K, 0 tint)
{
  "id": "cmd-04",
  "type": "setWhiteBalance",
  "whiteBalance": { "mode": "manual", "temperatureKelvin": 5600, "tint": 0 }
}
```

```json
// Enter OLED Blackout battery-saver mode (detaches local preview rendering)
{
  "id": "cmd-05",
  "type": "setBlackoutMode",
  "blackout": { "enabled": true }
}
```

Other supported `type` values:
- `"configureAudio"`: `{ "audio": { "enabled": true, "sampleRate": 48000, "channels": 1 } }`
- `"setTorch"`: `{ "torch": { "enabled": true, "level": 0.5 } }`
- `"requestKeyframe"`: forces an immediate IDR + SPS/PPS/VPS frame
- `"getCapabilities"`: returns available lenses, max FPS, and ISO/shutter limits

---

## 6. JSON Telemetry, ACKs & Events (`0x21` iPhone -> PC)

Sent automatically upon connect (capabilities + initial telemetry), on every command ACK, on thermal/battery/capture state change, and every **1.0 second**:

```json
{
  "kind": "telemetry",
  "telemetry": {
    "timestampUnixMs": 1767225600000,
    "batteryLevel": 0.87,
    "batteryState": "charging",
    "thermalState": "nominal",
    "captureState": "running",
    "activeLens": "wide",
    "width": 1920,
    "height": 1080,
    "fps": 60,
    "encoding": "h264",
    "colorProfile": "sdrRec709",
    "stabilization": "off",
    "zoomFactor": 1.0,
    "shutterAngle180": false,
    "cinematicBlur": true,
    "apertureFStop": 2.0,
    "studioLight": false,
    "bitrateMbps": 35.0,
    "gopFrames": 30,
    "audioEnabled": true,
    "audioSampleRate": 48000,
    "audioChannels": 1,
    "blackoutActive": true,
    "torchActive": false,
    "exposureMode": "manual",
    "exposureBias": 0.0,
    "currentISO": 100.0,
    "currentShutterSec": 0.008333,
    "focusMode": "locked",
    "currentLensPosition": 0.65,
    "whiteBalanceMode": "manual",
    "currentTempKelvin": 5600.0,
    "currentTint": 0.0,
    "sentVideoFrames": 3600,
    "droppedVideoFrames": 0,
    "sentAudioPackets": 12000,
    "estimatedBitrateMbps": 34.8
  }
}
```
