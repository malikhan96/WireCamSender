import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import VideoToolbox
import UIKit
import os

// MARK: - Capture Engine State & Configuration

public struct ActiveCaptureConfig: Sendable {
    public var lens: LensChoice = .wide
    public var width: Int = 1920
    public var height: Int = 1080
    public var fps: Int = 60
    public var encoding: VideoEncodingMode = .h264
    public var bitrateMbps: Double = 35.0
    public var gopFrames: Int = 30
    public var stabilization: StabilizationChoice = .off
    public var audioEnabled: Bool = true
    public var audioSampleRate: Int = 48_000
    public var audioChannels: Int = 1
}

public struct SensorReadout: Sendable {
    public let captureState: String
    public let config: ActiveCaptureConfig
    public let torchActive: Bool
    public let exposureMode: CameraControlMode
    public let iso: Float
    public let shutterSec: Double
    public let focusMode: CameraControlMode
    public let lensPosition: Float
    public let whiteBalanceMode: CameraControlMode
    public let tempKelvin: Float
    public let tint: Float
}

public enum CaptureEngineError: LocalizedError {
    case cameraPermissionDenied
    case deviceNotAvailable(LensChoice)
    case unableToAddInput
    case unableToAddOutput
    case unsupportedControl(String)

    public var errorDescription: String? {
        switch self {
        case .cameraPermissionDenied:
            return "Camera permission was denied."
        case .deviceNotAvailable(let lens):
            return "Requested lens '\(lens.rawValue)' is not available on this iPhone."
        case .unableToAddInput:
            return "Unable to attach capture input to AVCaptureSession."
        case .unableToAddOutput:
            return "Unable to attach data output to AVCaptureSession."
        case .unsupportedControl(let detail):
            return detail
        }
    }
}

public protocol CameraCaptureEngineDelegate: AnyObject {
    func captureEngine(_ engine: CameraCaptureEngine, didUpdateConfig config: ActiveCaptureConfig)
    func captureEngine(_ engine: CameraCaptureEngine, didEmitEvent name: String, detail: String?)
}

// MARK: - Hardware VideoToolbox Low-Latency Encoder (Zero B-Frames)

private final class HardwareVideoEncoder {
    typealias EncodedOutputHandler = (_ sampleBuffer: CMSampleBuffer, _ isHEVC: Bool, _ isKeyframe: Bool, _ discontinuity: Bool) -> Void

    private var session: VTCompressionSession?
    private let isHEVC: Bool
    private let outputHandler: EncodedOutputHandler

    private var flagLock = os_unfair_lock()
    private var forceNextKeyframe: Bool = true
    private var markNextDiscontinuity: Bool = true

    init?(
        width: Int,
        height: Int,
        fps: Int,
        isHEVC: Bool,
        bitrateMbps: Double,
        gopFrames: Int,
        onEncoded: @escaping EncodedOutputHandler
    ) {
        self.isHEVC = isHEVC
        self.outputHandler = onEncoded

        let codecType: CMVideoCodecType = isHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var compressionSession: VTCompressionSession?

        // On iOS, VideoToolbox automatically uses the dedicated Apple hardware encoder.
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codecType,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: HardwareVideoEncoder.compressionCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &compressionSession
        )

        guard status == noErr, let vtSession = compressionSession else {
            return nil
        }

        self.session = vtSession
        configure(session: vtSession, fps: fps, isHEVC: isHEVC, bitrateMbps: bitrateMbps, gopFrames: gopFrames)
        VTCompressionSessionPrepareToEncodeFrames(vtSession)
    }

    deinit {
        invalidate()
    }

    private func configure(
        session: VTCompressionSession,
        fps: Int,
        isHEVC: Bool,
        bitrateMbps: Double,
        gopFrames: Int
    ) {
        let clampedBitrateBps = max(2_000_000, Int(bitrateMbps * 1_000_000.0))
        let clampedGOP = max(1, gopFrames)
        let bytesPerSecond = clampedBitrateBps / 8

        // Ultra-low-latency settings: real-time hardware encoding, zero B-frames, zero reorder delay.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: clampedGOP as CFNumber)
        if clampedGOP > 1 {
            let maxKeyDuration = Double(clampedGOP) / Double(max(1, fps))
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: maxKeyDuration as CFNumber)
        }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: clampedBitrateBps as CFNumber)
        let dataRateLimits: [Int] = [bytesPerSecond, 1]
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits as CFArray)

        if isHEVC {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        } else {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        }

        // Tag Rec.709 color signaling explicitly so the Windows decoder matches Apple's sensor matrix.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
    }

    func requestKeyframe(discontinuity: Bool = false) {
        os_unfair_lock_lock(&flagLock)
        forceNextKeyframe = true
        if discontinuity {
            markNextDiscontinuity = true
        }
        os_unfair_lock_unlock(&flagLock)
    }

    func encode(pixelBuffer: CVPixelBuffer, pts: CMTime, duration: CMTime) {
        guard let session else { return }

        os_unfair_lock_lock(&flagLock)
        let forceIDR = forceNextKeyframe
        forceNextKeyframe = false
        os_unfair_lock_unlock(&flagLock)

        var frameProps: CFDictionary?
        if forceIDR {
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
        }

        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: frameProps,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
    }

    func invalidate() {
        guard let vtSession = session else { return }
        session = nil
        // VTCompressionSessionInvalidate synchronously stops further callbacks before returning.
        VTCompressionSessionInvalidate(vtSession)
    }

    private func handleEncoded(status: OSStatus, sampleBuffer: CMSampleBuffer?) {
        guard status == noErr, let sampleBuffer else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }

        os_unfair_lock_lock(&flagLock)
        let discontinuity = markNextDiscontinuity
        if discontinuity {
            markNextDiscontinuity = false
        }
        os_unfair_lock_unlock(&flagLock)

        outputHandler(sampleBuffer, isHEVC, isKeyframe, discontinuity)
    }

    private static let compressionCallback: VTCompressionOutputCallback = { refcon, _, status, _, sampleBuffer in
        guard let refcon else { return }
        let encoder = Unmanaged<HardwareVideoEncoder>.fromOpaque(refcon).takeUnretainedValue()
        encoder.handleEncoded(status: status, sampleBuffer: sampleBuffer)
    }
}

// MARK: - CameraCaptureEngine

/// Zero-storage, zero-filter AVFoundation sensor bridge that feeds `USBTransportServer` with
/// monotonic `CMTime`-tagged video frames (H.264/HEVC or raw NV12/BGRA) and 48 kHz PCM audio.
public final class CameraCaptureEngine: NSObject {

    public weak var delegate: CameraCaptureEngineDelegate?
    public let captureSession = AVCaptureSession()

    private let transport: USBTransportServer
    private let sessionQueue = DispatchQueue(label: "com.wirecam.capture.session", qos: .userInitiated)
    private let videoOutputQueue = DispatchQueue(label: "com.wirecam.capture.video", qos: .userInteractive)
    private let audioOutputQueue = DispatchQueue(label: "com.wirecam.capture.audio", qos: .userInteractive)

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var activeVideoDevice: AVCaptureDevice?

    // Encoder is accessed exclusively on `videoOutputQueue` (except thread-safe `requestKeyframe`).
    private var encoder: HardwareVideoEncoder?
    private var stateLock = os_unfair_lock()
    private var config = ActiveCaptureConfig()
    private var captureState: String = "stopped"
    private var isAudioInterrupted: Bool = false
    private var rawDiscontinuityPending: Bool = true
    private var exposureMode: CameraControlMode = .auto
    private var focusMode: CameraControlMode = .auto
    private var whiteBalanceMode: CameraControlMode = .auto

    private var observers: [NSObjectProtocol] = []

    public init(transport: USBTransportServer) {
        self.transport = transport
        super.init()
        registerNotifications()
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        videoOutputQueue.sync {
            self.encoder?.invalidate()
            self.encoder = nil
        }
    }

    // MARK: - Start / Stop / Lifecycle

    public func start(completion: ((Result<ActiveCaptureConfig, Error>) -> Void)? = nil) {
        requestPermissions { [weak self] granted in
            guard let self else { return }
            guard granted else {
                completion?(.failure(CaptureEngineError.cameraPermissionDenied))
                return
            }

            self.sessionQueue.async {
                do {
                    try self.configureAudioSession()
                    try self.configureCaptureSessionLocked(newConfig: self.currentConfigSnapshot())
                    if !self.captureSession.isRunning {
                        self.captureSession.startRunning()
                    }
                    self.setCaptureState("running")
                    let cfg = self.currentConfigSnapshot()
                    self.delegate?.captureEngine(self, didUpdateConfig: cfg)
                    completion?(.success(cfg))
                } catch {
                    self.setCaptureState("stopped")
                    completion?(.failure(error))
                }
            }
        }
    }

    public func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
            self.videoOutputQueue.sync {
                self.encoder?.invalidate()
                self.encoder = nil
            }
            self.setCaptureState("stopped")
        }
    }

    public func handleEnterBackground() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
            self.setCaptureState("backgrounded")
            self.delegate?.captureEngine(self, didEmitEvent: "appBackgrounded", detail: "Capture paused while app is backgrounded or locked.")
        }
    }

    public func handleEnterForeground() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            try? self.configureAudioSession()
            if !self.captureSession.isRunning, self.videoInput != nil {
                self.captureSession.startRunning()
                self.requestKeyframe(discontinuity: true)
                self.setCaptureState("running")
                self.delegate?.captureEngine(self, didEmitEvent: "appForegrounded", detail: "Capture resumed.")
            }
        }
    }

    public func requestKeyframe(discontinuity: Bool = false) {
        videoOutputQueue.async { [weak self] in
            guard let self else { return }
            if let encoder = self.encoder {
                encoder.requestKeyframe(discontinuity: discontinuity)
            } else if discontinuity {
                self.rawDiscontinuityPending = true
            }
        }
    }

    // MARK: - Remote PC Control Commands

    public func applyVideoConfig(_ payload: VideoConfigPayload, completion: @escaping (Result<ActiveCaptureConfig, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            var updated = self.currentConfigSnapshot()
            if let lens = payload.lens { updated.lens = lens }
            if let width = payload.width { updated.width = width }
            if let height = payload.height { updated.height = height }
            if let fps = payload.fps { updated.fps = fps }
            if let encoding = payload.encoding { updated.encoding = encoding }
            if let bitrate = payload.bitrateMbps { updated.bitrateMbps = max(2.0, min(200.0, bitrate)) }
            if let gop = payload.gopFrames { updated.gopFrames = max(1, min(300, gop)) }
            if let stab = payload.stabilization { updated.stabilization = stab }

            do {
                try self.configureCaptureSessionLocked(newConfig: updated)
                if !self.captureSession.isRunning {
                    self.captureSession.startRunning()
                    self.setCaptureState("running")
                }
                let applied = self.currentConfigSnapshot()
                self.delegate?.captureEngine(self, didUpdateConfig: applied)
                completion(.success(applied))
            } catch {
                completion(.failure(error))
            }
        }
    }

    public func applyAudioConfig(_ payload: AudioConfigPayload, completion: @escaping (Result<Void, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            os_unfair_lock_lock(&self.stateLock)
            self.config.audioEnabled = payload.enabled
            if let sr = payload.sampleRate { self.config.audioSampleRate = sr }
            if let ch = payload.channels { self.config.audioChannels = max(1, min(2, ch)) }
            os_unfair_lock_unlock(&self.stateLock)

            do {
                if payload.enabled {
                    try self.configureAudioSession()
                }
                let applied = self.currentConfigSnapshot()
                self.delegate?.captureEngine(self, didUpdateConfig: applied)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    public func applyExposure(_ payload: ExposurePayload, completion: @escaping (Result<Void, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeVideoDevice else {
                completion(.failure(CaptureEngineError.unsupportedControl("No active camera device.")))
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                switch payload.mode {
                case .auto:
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    if let bias = payload.exposureBias {
                        let clampedBias = max(device.minExposureTargetBias, min(device.maxExposureTargetBias, bias))
                        device.setExposureTargetBias(clampedBias, completionHandler: nil)
                    }
                case .locked:
                    if device.isExposureModeSupported(.locked) {
                        device.exposureMode = .locked
                    }
                case .manual:
                    guard device.isExposureModeSupported(.custom) else {
                        throw CaptureEngineError.unsupportedControl("Custom exposure is not supported on this lens.")
                    }
                    let format = device.activeFormat
                    let targetISO: Float
                    if let reqISO = payload.iso {
                        targetISO = max(format.minISO, min(format.maxISO, reqISO))
                    } else {
                        targetISO = max(format.minISO, min(format.maxISO, device.iso))
                    }

                    let targetDuration: CMTime
                    if let reqSec = payload.shutterDurationSec {
                        let minSec = CMTimeGetSeconds(format.minExposureDuration)
                        let maxSec = CMTimeGetSeconds(format.maxExposureDuration)
                        let clampedSec = max(minSec, min(maxSec, reqSec))
                        targetDuration = CMTimeMakeWithSeconds(clampedSec, preferredTimescale: 1_000_000)
                    } else {
                        targetDuration = device.exposureDuration
                    }

                    device.setExposureModeCustom(duration: targetDuration, iso: targetISO, completionHandler: nil)
                }

                os_unfair_lock_lock(&self.stateLock)
                self.exposureMode = payload.mode
                os_unfair_lock_unlock(&self.stateLock)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    public func applyFocus(_ payload: FocusPayload, completion: @escaping (Result<Void, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeVideoDevice else {
                completion(.failure(CaptureEngineError.unsupportedControl("No active camera device.")))
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                switch payload.mode {
                case .auto:
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                case .locked:
                    if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                case .manual:
                    guard device.isLockingFocusWithCustomLensPositionSupported else {
                        throw CaptureEngineError.unsupportedControl("Manual lens focus position is not supported on this lens.")
                    }
                    let pos = max(0.0, min(1.0, payload.lensPosition ?? device.lensPosition))
                    device.setFocusModeLocked(lensPosition: pos, completionHandler: nil)
                }

                os_unfair_lock_lock(&self.stateLock)
                self.focusMode = payload.mode
                os_unfair_lock_unlock(&self.stateLock)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    public func applyWhiteBalance(_ payload: WhiteBalancePayload, completion: @escaping (Result<Void, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeVideoDevice else {
                completion(.failure(CaptureEngineError.unsupportedControl("No active camera device.")))
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                switch payload.mode {
                case .auto:
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                case .locked:
                    if device.isWhiteBalanceModeSupported(.locked) {
                        device.whiteBalanceMode = .locked
                    }
                case .manual:
                    guard device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else {
                        throw CaptureEngineError.unsupportedControl("Manual white balance gains are not supported on this lens.")
                    }
                    let temp = max(2000.0, min(10000.0, payload.temperatureKelvin ?? 5600.0))
                    let tint = max(-150.0, min(150.0, payload.tint ?? 0.0))
                    let rawGains = device.deviceWhiteBalanceGains(
                        for: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: temp, tint: tint)
                    )
                    let maxGain = device.maxWhiteBalanceGain
                    let clampedGains = AVCaptureDevice.WhiteBalanceGains(
                        redGain: max(1.0, min(maxGain, rawGains.redGain)),
                        greenGain: max(1.0, min(maxGain, rawGains.greenGain)),
                        blueGain: max(1.0, min(maxGain, rawGains.blueGain))
                    )
                    device.setWhiteBalanceModeLocked(with: clampedGains, completionHandler: nil)
                }

                os_unfair_lock_lock(&self.stateLock)
                self.whiteBalanceMode = payload.mode
                os_unfair_lock_unlock(&self.stateLock)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    public func applyTorch(_ payload: TorchPayload, completion: @escaping (Result<Void, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeVideoDevice else {
                completion(.failure(CaptureEngineError.unsupportedControl("No active camera device.")))
                return
            }
            guard device.hasTorch, device.isTorchAvailable else {
                completion(.failure(CaptureEngineError.unsupportedControl("Torch is not available on the active lens.")))
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if payload.enabled {
                    let level = max(0.01, min(1.0, payload.level ?? 0.5))
                    try device.setTorchModeOn(level: level)
                } else {
                    device.torchMode = .off
                }
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    /// Sets focus & exposure point of interest from a normalized capture-device point `(0...1, 0...1)`.
    public func setFocusAndExposurePoint(_ devicePoint: CGPoint, lock: Bool, completion: ((Bool) -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeVideoDevice else {
                completion?(false)
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if lock, device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if lock, device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    } else if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }

                os_unfair_lock_lock(&self.stateLock)
                self.focusMode = lock ? .locked : .auto
                self.exposureMode = lock ? .locked : .auto
                os_unfair_lock_unlock(&self.stateLock)

                if lock {
                    // Lock AE/AF once autofocus settles (~350ms) so the locked reticle holds cleanly.
                    self.sessionQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        guard let self, let dev = self.activeVideoDevice else { return }
                        do {
                            try dev.lockForConfiguration()
                            defer { dev.unlockForConfiguration() }
                            if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
                            if dev.isExposureModeSupported(.locked) { dev.exposureMode = .locked }
                        } catch {}
                    }
                }
                completion?(true)
            } catch {
                completion?(false)
            }
        }
    }

    public func activeSensorRanges() -> (minISO: Float, maxISO: Float, minShutterSec: Double, maxShutterSec: Double) {
        guard let fmt = activeVideoDevice?.activeFormat else {
            return (50, 1600, 1.0 / 2000.0, 1.0 / 15.0)
        }
        return (
            fmt.minISO,
            fmt.maxISO,
            max(1.0 / 8000.0, CMTimeGetSeconds(fmt.minExposureDuration)),
            min(1.0 / 4.0, CMTimeGetSeconds(fmt.maxExposureDuration))
        )
    }

    // MARK: - Telemetry & Capability Queries

    public func collectCapabilities() -> DeviceCapabilities {
        var lensCaps: [LensCapability] = []

        for choice in LensChoice.allCases {
            guard let device = findDevice(for: choice) else { continue }
            var maxW = 0
            var maxH = 0
            var maxFPS1080 = 0
            var maxFPS4K = 0

            for format in device.formats {
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                let w = Int(dims.width)
                let h = Int(dims.height)
                if w * h > maxW * maxH {
                    maxW = w
                    maxH = h
                }
                let bestFPS = format.videoSupportedFrameRateRanges.map { Int($0.maxFrameRate.rounded()) }.max() ?? 0
                if w == 1920 && h == 1080 {
                    maxFPS1080 = max(maxFPS1080, bestFPS)
                } else if w == 3840 && h == 2160 {
                    maxFPS4K = max(maxFPS4K, bestFPS)
                }
            }

            let activeFmt = device.activeFormat
            lensCaps.append(LensCapability(
                lens: choice,
                maxWidth: maxW,
                maxHeight: maxH,
                maxFPSAt1080p: maxFPS1080,
                maxFPSAt4K: maxFPS4K,
                minISO: activeFmt.minISO,
                maxISO: activeFmt.maxISO,
                minExposureDurationSec: CMTimeGetSeconds(activeFmt.minExposureDuration),
                maxExposureDurationSec: CMTimeGetSeconds(activeFmt.maxExposureDuration),
                hasTorch: device.hasTorch
            ))
        }

        let cfg = currentConfigSnapshot()
        return DeviceCapabilities(
            deviceModel: hardwareModelIdentifier(),
            systemVersion: UIDevice.current.systemVersion,
            protocolVersion: Int(WireProtocol.version),
            availableLenses: lensCaps,
            supportedEncodings: [.h264, .hevc, .rawNV12, .rawBGRA],
            audioSampleRate: cfg.audioSampleRate,
            audioBitDepth: 16,
            audioChannels: cfg.audioChannels
        )
    }

    public func snapshotSensorReadout() -> SensorReadout {
        os_unfair_lock_lock(&stateLock)
        let cfg = config
        let state = captureState
        let expMode = exposureMode
        let focMode = focusMode
        let wbMode = whiteBalanceMode
        os_unfair_lock_unlock(&stateLock)

        let device = activeVideoDevice
        let iso = device?.iso ?? 0
        let shutter = device.map { CMTimeGetSeconds($0.exposureDuration) } ?? 0
        let lensPos = device?.lensPosition ?? 0
        let torchOn = device?.isTorchActive ?? false

        var tempK: Float = 5600
        var tint: Float = 0
        if let device {
            let gains = device.deviceWhiteBalanceGains
            let maxGain = device.maxWhiteBalanceGain
            if gains.redGain >= 1.0 && gains.greenGain >= 1.0 && gains.blueGain >= 1.0 &&
               gains.redGain <= maxGain && gains.greenGain <= maxGain && gains.blueGain <= maxGain {
                let tt = device.temperatureAndTintValues(for: gains)
                tempK = tt.temperature
                tint = tt.tint
            }
        }

        return SensorReadout(
            captureState: state,
            config: cfg,
            torchActive: torchOn,
            exposureMode: expMode,
            iso: iso,
            shutterSec: shutter,
            focusMode: focMode,
            lensPosition: lensPos,
            whiteBalanceMode: wbMode,
            tempKelvin: tempK,
            tint: tint
        )
    }

    // MARK: - Session & Device Configuration (Runs on sessionQueue)

    private func configureCaptureSessionLocked(newConfig: ActiveCaptureConfig) throws {
        guard let videoDevice = findDevice(for: newConfig.lens) else {
            throw CaptureEngineError.deviceNotAvailable(newConfig.lens)
        }

        // Invalidate existing encoder before reconfiguring session dimensions/codec.
        videoOutputQueue.sync {
            self.encoder?.invalidate()
            self.encoder = nil
            self.rawDiscontinuityPending = true
        }

        captureSession.beginConfiguration()
        captureSession.sessionPreset = .inputPriority
        captureSession.usesApplicationAudioSession = true
        captureSession.automaticallyConfiguresApplicationAudioSession = false

        // 1. Video Input
        if let oldVideoInput = videoInput {
            captureSession.removeInput(oldVideoInput)
            videoInput = nil
        }

        let newVideoInput = try AVCaptureDeviceInput(device: videoDevice)
        guard captureSession.canAddInput(newVideoInput) else {
            captureSession.commitConfiguration()
            throw CaptureEngineError.unableToAddInput
        }
        captureSession.addInput(newVideoInput)
        videoInput = newVideoInput
        activeVideoDevice = videoDevice

        // 2. Audio Input (once)
        if audioInput == nil, let mic = AVCaptureDevice.default(for: .audio) {
            if let newAudioInput = try? AVCaptureDeviceInput(device: mic),
               captureSession.canAddInput(newAudioInput) {
                captureSession.addInput(newAudioInput)
                audioInput = newAudioInput
            }
        }

        // 3. Video Data Output (strictly drop late frames, zero CoreImage/Metal filters)
        let desiredPixelFormat: OSType = (newConfig.encoding == .rawBGRA)
            ? kCVPixelFormatType_32BGRA
            : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: desiredPixelFormat
        ]
        videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
        if !captureSession.outputs.contains(videoOutput) {
            guard captureSession.canAddOutput(videoOutput) else {
                captureSession.commitConfiguration()
                throw CaptureEngineError.unableToAddOutput
            }
            captureSession.addOutput(videoOutput)
        }

        // 4. Audio Data Output
        audioOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)
        if !captureSession.outputs.contains(audioOutput) {
            if captureSession.canAddOutput(audioOutput) {
                captureSession.addOutput(audioOutput)
            }
        }

        // 5. Select exact sensor format & FPS on videoDevice
        let appliedFormat = try selectBestFormat(
            on: videoDevice,
            targetWidth: newConfig.width,
            targetHeight: newConfig.height,
            targetFPS: newConfig.fps
        )

        // 6. Configure connection for native zero-rotation landscape sensor readout & zero stabilization delay
        if let connection = videoOutput.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = (newConfig.stabilization == .standard) ? .standard : .off
            }
            if #available(iOS 17.0, *) {
                if connection.isVideoRotationAngleSupported(0) {
                    connection.videoRotationAngle = 0
                }
            } else {
                if connection.isVideoOrientationSupported {
                    connection.videoOrientation = .landscapeRight
                }
            }
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = false
            }
        }

        captureSession.commitConfiguration()

        // Save actual applied dimensions & FPS
        var finalConfig = newConfig
        finalConfig.width = appliedFormat.width
        finalConfig.height = appliedFormat.height
        finalConfig.fps = appliedFormat.fps

        os_unfair_lock_lock(&stateLock)
        self.config = finalConfig
        self.exposureMode = .auto
        self.focusMode = .auto
        self.whiteBalanceMode = .auto
        os_unfair_lock_unlock(&stateLock)

        // 7. Create VideoToolbox hardware encoder if using H.264 / HEVC
        if finalConfig.encoding == .h264 || finalConfig.encoding == .hevc {
            let isHEVC = (finalConfig.encoding == .hevc)
            videoOutputQueue.sync {
                self.encoder = HardwareVideoEncoder(
                    width: finalConfig.width,
                    height: finalConfig.height,
                    fps: finalConfig.fps,
                    isHEVC: isHEVC,
                    bitrateMbps: finalConfig.bitrateMbps,
                    gopFrames: finalConfig.gopFrames
                ) { [weak self] sampleBuffer, isHEVC, isKeyframe, discontinuity in
                    self?.handleEncodedVideoSample(
                        sampleBuffer: sampleBuffer,
                        isHEVC: isHEVC,
                        isKeyframe: isKeyframe,
                        discontinuity: discontinuity
                    )
                }
            }
        }
    }

    private func selectBestFormat(
        on device: AVCaptureDevice,
        targetWidth: Int,
        targetHeight: Int,
        targetFPS: Int
    ) throws -> (width: Int, height: Int, fps: Int) {
        let desiredFPS = Double(targetFPS)

        // Score formats: exact dimension match > SDR 8-bit 420f/420v > covers desired FPS > non-binned.
        var bestFormat: AVCaptureDevice.Format?
        var bestScore: Int = Int.min
        var bestDims: (Int, Int) = (targetWidth, targetHeight)
        var bestFPS: Int = targetFPS

        for format in device.formats {
            let desc = format.formatDescription
            let subType = CMFormatDescriptionGetMediaSubType(desc)
            // Prefer 8-bit 420 SDR formats so VideoToolbox H.264/HEVC & NV12 need zero pixel conversion.
            let is8Bit420 = (subType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || subType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)

            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            let w = Int(dims.width)
            let h = Int(dims.height)

            let supportsExactFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= desiredFPS && desiredFPS <= $0.maxFrameRate
            }
            let maxSupportedFPS = format.videoSupportedFrameRateRanges.map { Int($0.maxFrameRate.rounded()) }.max() ?? 30

            var score = 0
            if w == targetWidth && h == targetHeight {
                score += 100_000
            } else {
                let pixelDiff = abs((w * h) - (targetWidth * targetHeight)) / 1000
                score -= pixelDiff
            }
            if supportsExactFPS { score += 20_000 }
            if is8Bit420 { score += 5_000 }
            if !format.isVideoBinned { score += 1_000 }
            if format.isVideoHDRSupported { score -= 250 } // Slightly prefer clean SDR pipeline

            if score > bestScore {
                bestScore = score
                bestFormat = format
                bestDims = (w, h)
                bestFPS = supportsExactFPS ? targetFPS : min(targetFPS, maxSupportedFPS)
            }
        }

        guard let chosen = bestFormat else {
            return (targetWidth, targetHeight, targetFPS)
        }

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        device.activeFormat = chosen
        if chosen.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = false
        }
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, bestFPS)))
        device.activeVideoMinFrameDuration = frameDuration
        device.activeVideoMaxFrameDuration = frameDuration

        return (bestDims.0, bestDims.1, bestFPS)
    }

    private func configureAudioSession() throws {
        let audioSession = AVAudioSession.sharedInstance()
        let cfg = currentConfigSnapshot()
        // `.record` + `.measurement` disables iOS AGC, noise suppression, and dynamic compression for clean raw PCM.
        try audioSession.setCategory(.record, mode: .measurement, options: [])
        try audioSession.setPreferredSampleRate(Double(cfg.audioSampleRate))
        try audioSession.setPreferredIOBufferDuration(0.005) // 5 ms buffer for deterministic latency
        try audioSession.setActive(true, options: [])
    }

    private func findDevice(for lens: LensChoice) -> AVCaptureDevice? {
        let deviceType: AVCaptureDevice.DeviceType
        let position: AVCaptureDevice.Position

        switch lens {
        case .ultraWide:
            deviceType = .builtInUltraWideCamera
            position = .back
        case .wide:
            deviceType = .builtInWideAngleCamera
            position = .back
        case .telephoto:
            deviceType = .builtInTelephotoCamera
            position = .back
        case .front:
            deviceType = .builtInWideAngleCamera
            position = .front
        }

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [deviceType],
            mediaType: .video,
            position: position
        )
        return discovery.devices.first
    }

    private func requestPermissions(completion: @escaping (Bool) -> Void) {
        let camStatus = AVCaptureDevice.authorizationStatus(for: .video)
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)

        let checkMic: (Bool) -> Void = { camGranted in
            guard camGranted else {
                completion(false)
                return
            }
            switch micStatus {
            case .authorized:
                completion(true)
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { _ in
                    // Camera can still run even if user declines microphone.
                    completion(true)
                }
            default:
                completion(true)
            }
        }

        switch camStatus {
        case .authorized:
            checkMic(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                checkMic(granted)
            }
        default:
            completion(false)
        }
    }

    // MARK: - Encoded & Raw Video Output Pipeline

    private func handleEncodedVideoSample(
        sampleBuffer: CMSampleBuffer,
        isHEVC: Bool,
        isKeyframe: Bool,
        discontinuity: Bool
    ) {
        guard transport.isClientConnected else { return }

        // Check socket backpressure before framing so we never queue behind a stalled USB link.
        guard transport.canAcceptVideoFrame(isRaw: false) else {
            transport.recordExternalVideoDrop()
            return
        }

        let seq = transport.nextVideoSequence()
        guard let packet = PacketFramer.makeEncodedVideoPacket(
            sampleBuffer: sampleBuffer,
            isHEVC: isHEVC,
            isKeyframe: isKeyframe,
            discontinuity: discontinuity,
            sequenceNumber: seq
        ) else {
            return
        }

        transport.sendVideoPacket(packet, isRaw: false)
    }

    private func handleRawVideoSample(_ sampleBuffer: CMSampleBuffer) {
        guard transport.isClientConnected else { return }
        guard transport.canAcceptVideoFrame(isRaw: true) else {
            rawDiscontinuityPending = true
            transport.recordExternalVideoDrop()
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let discontinuity = rawDiscontinuityPending
        rawDiscontinuityPending = false

        let seq = transport.nextVideoSequence()
        guard let packet = PacketFramer.makeRawVideoPacket(
            pixelBuffer: pixelBuffer,
            pts: pts,
            discontinuity: discontinuity,
            sequenceNumber: seq
        ) else {
            return
        }

        transport.sendVideoPacket(packet, isRaw: true)
    }

    // MARK: - Uncompressed 48 kHz 16-bit LE PCM Audio Pipeline

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        os_unfair_lock_lock(&stateLock)
        let enabled = config.audioEnabled && !isAudioInterrupted
        os_unfair_lock_unlock(&stateLock)

        guard enabled, transport.isClientConnected else { return }
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return
        }
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        let asbd = asbdPtr.pointee
        var dataLength: Int = 0
        var rawPtr: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &dataLength,
            dataPointerOut: &rawPtr
        )
        guard status == kCMBlockBufferNoErr, let rawPtr, dataLength > 0 else { return }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let isBigEndian = (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0
        let channels = Int(asbd.mChannelsPerFrame)

        let pcm16Data: Data
        if isSignedInt && asbd.mBitsPerChannel == 16 && !isBigEndian {
            // Fast path: native iOS mic hardware already outputs 16-bit signed LE PCM.
            pcm16Data = Data(bytes: rawPtr, count: dataLength)
        } else if isFloat && asbd.mBitsPerChannel == 32 {
            // Fallback path: convert 32-bit float PCM inline to 16-bit signed LE PCM.
            let sampleCount = dataLength / MemoryLayout<Float>.size
            let floatPtr = UnsafeRawPointer(rawPtr).assumingMemoryBound(to: Float.self)
            var outData = Data(count: sampleCount * MemoryLayout<Int16>.size)
            outData.withUnsafeMutableBytes { outRaw in
                let dst = outRaw.bindMemory(to: Int16.self)
                for i in 0..<sampleCount {
                    let clamped = max(-1.0, min(1.0, floatPtr[i]))
                    dst[i] = Int16(clamped * 32767.0).littleEndian
                }
            }
            pcm16Data = outData
        } else {
            return
        }

        var flags: WirePacketFlags = []
        if channels >= 2 { flags.insert(.audioStereo) }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let seq = transport.nextAudioSequence()
        let packet = PacketFramer.makePacket(
            streamType: .audioPCM,
            flags: flags,
            sequenceNumber: seq,
            pts: pts,
            payload: pcm16Data
        )
        transport.sendAudioPacket(packet)
    }

    // MARK: - Interruption & Runtime Error Handling

    private func registerNotifications() {
        let nc = NotificationCenter.default

        observers.append(nc.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let reasonValue = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let reasonText = reasonValue.map { "reason=\($0)" } ?? "unknown"
            self.setCaptureState("interrupted")
            self.delegate?.captureEngine(self, didEmitEvent: "captureInterrupted", detail: reasonText)
        })

        observers.append(nc.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async {
                if !self.captureSession.isRunning {
                    self.captureSession.startRunning()
                }
                self.requestKeyframe(discontinuity: true)
                self.setCaptureState("running")
                self.delegate?.captureEngine(self, didEmitEvent: "captureResumed", detail: "Capture interruption ended.")
            }
        })

        observers.append(nc.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
            self.delegate?.captureEngine(self, didEmitEvent: "captureRuntimeError", detail: error?.localizedDescription)
            if error?.code == .mediaServicesWereReset {
                self.sessionQueue.async {
                    try? self.configureAudioSession()
                    try? self.configureCaptureSessionLocked(newConfig: self.currentConfigSnapshot())
                    if !self.captureSession.isRunning {
                        self.captureSession.startRunning()
                    }
                    self.setCaptureState("running")
                }
            }
        })

        observers.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            self?.handleAudioInterruption(notification)
        })

        observers.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async {
                try? self.configureAudioSession()
            }
        })
    }

    private func handleAudioInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }

        switch type {
        case .began:
            os_unfair_lock_lock(&stateLock)
            isAudioInterrupted = true
            os_unfair_lock_unlock(&stateLock)
            delegate?.captureEngine(self, didEmitEvent: "audioInterrupted", detail: "Phone call or system audio interruption began.")

        case .ended:
            sessionQueue.async { [weak self] in
                guard let self else { return }
                try? self.configureAudioSession()
                os_unfair_lock_lock(&self.stateLock)
                self.isAudioInterrupted = false
                os_unfair_lock_unlock(&self.stateLock)
                self.delegate?.captureEngine(self, didEmitEvent: "audioResumed", detail: "Audio session reactivated.")
            }

        @unknown default:
            break
        }
    }

    // MARK: - Helpers

    public func currentConfigSnapshot() -> ActiveCaptureConfig {
        os_unfair_lock_lock(&stateLock)
        let copy = config
        os_unfair_lock_unlock(&stateLock)
        return copy
    }

    private func setCaptureState(_ state: String) {
        os_unfair_lock_lock(&stateLock)
        captureState = state
        os_unfair_lock_unlock(&stateLock)
    }

    private func hardwareModelIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate & AVCaptureAudioDataOutputSampleBufferDelegate

extension CameraCaptureEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoOutput {
            guard transport.isClientConnected else { return }

            if let encoder = self.encoder {
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                let duration = CMSampleBufferGetDuration(sampleBuffer)
                encoder.encode(pixelBuffer: pixelBuffer, pts: pts, duration: duration)
            } else {
                handleRawVideoSample(sampleBuffer)
            }
        } else if output === audioOutput {
            handleAudioSample(sampleBuffer)
        }
    }

    public func captureOutput(
        _ output: AVCaptureOutput,
        didDrop sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard output === videoOutput, transport.isClientConnected else { return }
        transport.recordExternalVideoDrop()
    }
}
