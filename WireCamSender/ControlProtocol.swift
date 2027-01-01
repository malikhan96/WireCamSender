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

public enum StabilizationChoice: String, Codable, CaseIterable, Sendable {
    case off
    case standard
    case cinematic
    case cinematicExtended
    case action
}

public enum ColorProfileChoice: String, Codable, CaseIterable, Sendable {
    case sdrRec709
    case p3Wide
    case hlgHDR
    case appleLog
}

// MARK: - PC -> iPhone Control Commands (Stream Type 0x20)

public enum ControlCommandType: String, Codable, Sendable {
    case configureVideo
    case configureAudio
    case setExposure
    case setFocus
    case rackFocus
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
    /// Supports cinema & broadcast cadences: 24, 25, 30, 60 fps.
    public var fps: Int?
    public var encoding: VideoEncodingMode?
    /// Target average bitrate in Mbps (used for H.264/HEVC; e.g. 25..150 Mbps).
    public var bitrateMbps: Double?
    /// Keyframe interval in frames (1 = Intra-Only / All-I, 24/30/60 = ultra-low-latency IPPP).
    public var gopFrames: Int?
    /// Hardware stabilization: `.off` (0-delay), `.standard`, `.cinematic`, `.cinematicExtended`, `.action`.
    public var stabilization: StabilizationChoice?
    /// Color pipeline: `.sdrRec709`, `.p3Wide`, `.hlgHDR` (10-bit), `.appleLog` (10-bit iPhone 15 Pro+).
    public var colorProfile: ColorProfileChoice?
    /// Hardware ISP zoom factor on the active lens (e.g. 1.0 = 24mm, 1.17 = 28mm, 1.46 = 35mm, 2.0 = 48mm optical crop).
    public var zoomFactor: Double?
    /// When true, locks shutter speed to the 180-degree cinema shutter rule (`1 / (2 * fps)`).
    public var shutterAngle180: Bool?
    /// When true, enables real-time iPhone Cinematic Mode background bokeh blur (Neural Engine + Metal).
    public var cinematicBlur: Bool?
    /// Simulated lens aperture f-stop in [1.4 (strong bokeh) ... 16.0 (subtle blur)].
    public var apertureFStop: Double?
    /// When true (with cinematicBlur), subtly dims the blurred background for iPhone Studio Light subject pop.
    public var studioLight: Bool?

    public init(
        lens: LensChoice? = nil,
        width: Int? = nil,
        height: Int? = nil,
        fps: Int? = nil,
        encoding: VideoEncodingMode? = nil,
        bitrateMbps: Double? = nil,
        gopFrames: Int? = nil,
        stabilization: StabilizationChoice? = nil,
        colorProfile: ColorProfileChoice? = nil,
        zoomFactor: Double? = nil,
        shutterAngle180: Bool? = nil,
        cinematicBlur: Bool? = nil,
        apertureFStop: Double? = nil,
        studioLight: Bool? = nil
    ) {
        self.lens = lens
        self.width = width
        self.height = height
        self.fps = fps
        self.encoding = encoding
        self.bitrateMbps = bitrateMbps
        self.gopFrames = gopFrames
        self.stabilization = stabilization
        self.colorProfile = colorProfile
        self.zoomFactor = zoomFactor
        self.shutterAngle180 = shutterAngle180
        self.cinematicBlur = cinematicBlur
        self.apertureFStop = apertureFStop
        self.studioLight = studioLight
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
    /// Manual shutter exposure duration in seconds (e.g. 0.020833 for 1/48s at 24fps).
    public var shutterDurationSec: Double?
    /// Optional exposure target bias (EV) when in `.auto` mode.
    public var exposureBias: Float?
}

public struct FocusPayload: Codable, Sendable {
    public var mode: CameraControlMode
    /// Manual lens focus position in [0.0 (near) ... 1.0 (infinity)].
    public var lensPosition: Float?
}

public struct RackFocusPayload: Codable, Sendable {
    /// Target optical lens focus position in [0.0 ... 1.0].
    public var targetLensPosition: Float
    /// Smooth rack-focus pull duration in seconds (e.g. 0.8s).
    public var durationSec: Double?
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
    /// Torch intensity in 0.01...1.0. Defaults to 0.5 if omitted.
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
    public var rackFocus: RackFocusPayload?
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
    public var supportsAppleLog: Bool
    public var supportsHLGHDR: Bool
    public var supportsP3WideColor: Bool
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
    public var colorProfile: ColorProfileChoice
    public var stabilization: StabilizationChoice
    public var zoomFactor: Double
    public var shutterAngle180: Bool
    public var cinematicBlur: Bool
    public var apertureFStop: Double
    public var studioLight: Bool
    public var bitrateMbps: Double
    public var gopFrames: Int
    public var audioEnabled: Bool
    public var audioSampleRate: Int
    public var audioChannels: Int
    public var blackoutActive: Bool
    public var torchActive: Bool
    public var exposureMode: CameraControlMode
    public var exposureBias: Float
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
