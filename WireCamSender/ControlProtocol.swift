import Foundation

// MARK: - Shared Camera & Stream Enums

public enum LensChoice: String, Codable, CaseIterable, Sendable {
    case ultraWide
    case wide
    case telephoto
    case front
}

public enum VideoEncodingMode: String, Codable, Sendable {
    case h264
    case hevc
    case rawNV12
    case rawBGRA
}

public enum CameraControlMode: String, Codable, Sendable {
    case auto
    case locked
    case manual
}

public enum StabilizationChoice: String, Codable, Sendable {
    case off
    case standard
}

// MARK: - PC -> iPhone Control Commands (Stream Type 0x20)

public enum ControlCommandType: String, Codable, Sendable {
    case configureVideo
    case configureAudio
    case setExposure
    case setFocus
    case setWhiteBalance
    case setTorch
    case setBlackoutMode
    case requestKeyframe
    case getCapabilities
}

public struct VideoConfigPayload: Codable, Sendable {
    public var lens: LensChoice?
    public var width: Int?
    public var height: Int?
    public var fps: Int?
    public var encoding: VideoEncodingMode?
    /// Target average bitrate in Mbps (used for H.264/HEVC; e.g. 25..100 Mbps).
    public var bitrateMbps: Double?
    /// Keyframe interval in frames (1 = Intra-Only / All-I, 30 or 60 = ultra-low-latency IPPP).
    public var gopFrames: Int?
    /// Defaults to `.off` for zero extra stabilization buffering latency.
    public var stabilization: StabilizationChoice?

    public init(
        lens: LensChoice? = nil,
        width: Int? = nil,
        height: Int? = nil,
        fps: Int? = nil,
        encoding: VideoEncodingMode? = nil,
        bitrateMbps: Double? = nil,
        gopFrames: Int? = nil,
        stabilization: StabilizationChoice? = nil
    ) {
        self.lens = lens
        self.width = width
        self.height = height
        self.fps = fps
        self.encoding = encoding
        self.bitrateMbps = bitrateMbps
        self.gopFrames = gopFrames
        self.stabilization = stabilization
    }
}

public struct AudioConfigPayload: Codable, Sendable {
    public var enabled: Bool
    /// Preferred sample rate (default 48000 Hz uncompressed 16-bit LE PCM).
    public var sampleRate: Int?
    /// Preferred channels (1 = mono, 2 = stereo).
    public var channels: Int?
}

public struct ExposurePayload: Codable, Sendable {
    public var mode: CameraControlMode
    /// Manual ISO value (clamped to active format minISO...maxISO).
    public var iso: Float?
    /// Manual shutter exposure duration in seconds (e.g. 0.008333 for 1/120s).
    public var shutterDurationSec: Double?
    /// Optional exposure target bias (EV) when in `.auto` mode.
    public var exposureBias: Float?
}

public struct FocusPayload: Codable, Sendable {
    public var mode: CameraControlMode
    /// Manual lens focus position in [0.0 (near) ... 1.0 (infinity)].
    public var lensPosition: Float?
}

public struct WhiteBalancePayload: Codable, Sendable {
    public var mode: CameraControlMode
    /// Color temperature in Kelvin (e.g. 2000...10000 K).
    public var temperatureKelvin: Float?
    /// Green-magenta tint (-150...150).
    public var tint: Float?
}

public struct TorchPayload: Codable, Sendable {
    public var enabled: Bool
    /// Torch intensity in (0.0...1.0]. Defaults to 0.5 if omitted.
    public var level: Float?
}

public struct BlackoutPayload: Codable, Sendable {
    /// When true, switches display to pure OLED black and detaches preview rendering.
    public var enabled: Bool
}

public struct ControlCommandEnvelope: Codable, Sendable {
    /// Optional correlation ID echoed back in `TelemetryEnvelope.commandId`.
    public var id: String?
    public var type: ControlCommandType
    public var video: VideoConfigPayload?
    public var audio: AudioConfigPayload?
    public var exposure: ExposurePayload?
    public var focus: FocusPayload?
    public var whiteBalance: WhiteBalancePayload?
    public var torch: TorchPayload?
    public var blackout: BlackoutPayload?
}

// MARK: - iPhone -> PC Telemetry, Capabilities & ACKs (Stream Type 0x21)

public enum TelemetryEnvelopeKind: String, Codable, Sendable {
    case telemetry
    case ack
    case capabilities
    case event
}

public struct LensCapability: Codable, Sendable {
    public var lens: LensChoice
    public var maxWidth: Int
    public var maxHeight: Int
    public var maxFPSAt1080p: Int
    public var maxFPSAt4K: Int
    public var minISO: Float
    public var maxISO: Float
    public var minExposureDurationSec: Double
    public var maxExposureDurationSec: Double
    public var hasTorch: Bool
}

public struct DeviceCapabilities: Codable, Sendable {
    public var deviceModel: String
    public var systemVersion: String
    public var protocolVersion: Int
    public var availableLenses: [LensCapability]
    public var supportedEncodings: [VideoEncodingMode]
    public var audioSampleRate: Int
    public var audioBitDepth: Int
    public var audioChannels: Int
}

public struct DeviceTelemetry: Codable, Sendable {
    public var timestampUnixMs: Int64
    public var batteryLevel: Float          // 0.0...1.0, or -1 if unknown
    public var batteryState: String         // "unplugged" | "charging" | "full" | "unknown"
    public var thermalState: String         // "nominal" | "fair" | "serious" | "critical"
    public var captureState: String         // "running" | "stopped" | "interrupted" | "backgrounded"
    public var activeLens: LensChoice
    public var width: Int
    public var height: Int
    public var fps: Int
    public var encoding: VideoEncodingMode
    public var bitrateMbps: Double
    public var gopFrames: Int
    public var audioEnabled: Bool
    public var audioSampleRate: Int
    public var audioChannels: Int
    public var blackoutActive: Bool
    public var torchActive: Bool
    public var exposureMode: CameraControlMode
    public var currentISO: Float
    public var currentShutterSec: Double
    public var focusMode: CameraControlMode
    public var currentLensPosition: Float
    public var whiteBalanceMode: CameraControlMode
    public var currentTempKelvin: Float
    public var currentTint: Float
    public var sentVideoFrames: UInt64
    public var droppedVideoFrames: UInt64
    public var sentAudioPackets: UInt64
    public var estimatedBitrateMbps: Double
}

public struct TelemetryEnvelope: Codable, Sendable {
    public var kind: TelemetryEnvelopeKind
    public var commandId: String?
    public var ok: Bool?
    public var error: String?
    public var event: String?
    public var telemetry: DeviceTelemetry?
    public var capabilities: DeviceCapabilities?

    public static func ack(id: String?, ok: Bool, error: String? = nil) -> TelemetryEnvelope {
        TelemetryEnvelope(kind: .ack, commandId: id, ok: ok, error: error)
    }

    public static func telemetry(_ payload: DeviceTelemetry) -> TelemetryEnvelope {
        TelemetryEnvelope(kind: .telemetry, telemetry: payload)
    }

    public static func capabilities(_ payload: DeviceCapabilities, commandId: String? = nil) -> TelemetryEnvelope {
        TelemetryEnvelope(kind: .capabilities, commandId: commandId, ok: true, capabilities: payload)
    }

    public static func event(_ name: String, detail: String? = nil) -> TelemetryEnvelope {
        TelemetryEnvelope(kind: .event, error: detail, event: name)
    }
}

// MARK: - JSON Codec Helpers

public enum ControlCodec {
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        return d
    }()

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }()

    public static func decodeCommand(from data: Data) throws -> ControlCommandEnvelope {
        try decoder.decode(ControlCommandEnvelope.self, from: data)
    }

    public static func encodeEnvelope(_ envelope: TelemetryEnvelope) throws -> Data {
        try encoder.encode(envelope)
    }
}
