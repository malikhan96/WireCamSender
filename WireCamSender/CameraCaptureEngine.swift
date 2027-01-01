import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import VideoToolbox
import Photos
import UIKit
import os

// MARK: - Capture Engine State & Configuration

public struct ActiveCaptureConfig: Sendable {
    public var lens: LensChoice = .wide
    public var width: Int = 1920
    public var height: Int = 1080
    public var fps: Int = 60
    public var encoding: VideoEncodingMode = .h264
    public var colorProfile: ColorProfileChoice = .sdrRec709
    public var stabilization: StabilizationChoice = .off
    public var zoomFactor: Double = 1.0
    public var shutterAngle180: Bool = false
    public var cinematicBlur: Bool = false
    public var apertureFStop: Double = 2.0
    public var studioLight: Bool = false
    public var bitrateMbps: Double = 35.0
    public var gopFrames: Int = 30
    public var audioEnabled: Bool = true
    public var audioSampleRate: Int = 48_000
    public var audioChannels: Int = 1
}

public struct SensorReadout: Sendable {
    public let captureState: String
    public let config: ActiveCaptureConfig
    public let torchActive: Bool
    public let exposureMode: CameraControlMode
    public let exposureBias: Float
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

// MARK: - Hardware VideoToolbox Low-Latency Encoder (8-bit & 10-bit Apple Log / HLG, Zero B-Frames)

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
        colorProfile: ColorProfileChoice,
        bitrateMbps: Double,
        gopFrames: Int,
        onEncoded: @escaping EncodedOutputHandler
    ) {
        self.isHEVC = isHEVC
        self.outputHandler = onEncoded

        let codecType: CMVideoCodecType = isHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var compressionSession: VTCompressionSession?

        // On iOS, VideoToolbox automatically uses the dedicated Apple hardware media engine.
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
        configure(
            session: vtSession,
            fps: fps,
            isHEVC: isHEVC,
            colorProfile: colorProfile,
            bitrateMbps: bitrateMbps,
            gopFrames: gopFrames
        )
        VTCompressionSessionPrepareToEncodeFrames(vtSession)
    }

    deinit {
        invalidate()
    }

    private func configure(
        session: VTCompressionSession,
        fps: Int,
        isHEVC: Bool,
        colorProfile: ColorProfileChoice,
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

        let is10BitProfile = (colorProfile == .appleLog || colorProfile == .hlgHDR)
        if isHEVC {
            let profileLevel = is10BitProfile
                ? kVTProfileLevel_HEVC_Main10_AutoLevel
                : kVTProfileLevel_HEVC_Main_AutoLevel
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: profileLevel)
        } else {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        }

        // Tag color signaling so Windows decoders (FFmpeg/NVDEC/DaVinci) match Apple's exact color pipeline.
        switch colorProfile {
        case .appleLog:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_2020)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_2020)
        case .hlgHDR:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_2020)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_2100_HLG)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_2020)
        case .p3Wide:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_P3_D65)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        case .sdrRec709:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        }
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

/// Zero-storage, zero-filter AVFoundation Pro Cinema sensor bridge supporting iPhone 15 Pro+
/// Apple Log 10-bit, HLG HDR, 24 fps cinema cadence, 180-degree shutter lock, ISP optical focal
/// lengths (24/28/35/48mm), Cinematic/Action stabilization, and smooth optical A-B rack focus.
public final class CameraCaptureEngine: NSObject {

    public weak var delegate: CameraCaptureEngineDelegate?
    public let captureSession = AVCaptureSession()
    /// Invoked on `videoOutputQueue` with blurred `CMSampleBuffer` frames whenever Cinematic Blur is active.
    public var onProcessedVideoSampleBuffer: ((CMSampleBuffer) -> Void)?

    private let transport: USBTransportServer
    private let bokehProcessor = CinematicBokehProcessor()
    private let sessionQueue = DispatchQueue(label: "com.wirecam.capture.session", qos: .userInitiated)
    private let videoOutputQueue = DispatchQueue(label: "com.wirecam.capture.video", qos: .userInteractive)
    private let audioOutputQueue = DispatchQueue(label: "com.wirecam.capture.audio", qos: .userInteractive)
    private let writerQueue = DispatchQueue(label: "com.wirecam.capture.writer", qos: .utility)

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var activeVideoDevice: AVCaptureDevice?
    private var inFlightPhotoProcessors: [ObjectIdentifier: PhotoCaptureProcessor] = [:]

    // Local hardware video+audio recorder (ONLY active when user explicitly taps Record)
    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var recordingURL: URL?
    private var writerSessionStarted: Bool = false
    private var _isRecording: Bool = false
    private var _recordingStartTime: CFAbsoluteTime = 0
    private var _audioLevelNormalized: Float = 0.0
    private var _visionOrientation: CGImagePropertyOrientation = .right

    // Smooth optical rack-focus timer (runs on sessionQueue)
    private var rackFocusTimer: DispatchSourceTimer?

    // Encoder is accessed exclusively on `videoOutputQueue`.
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
        rackFocusTimer?.cancel()
        rackFocusTimer = nil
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
            self.cancelRackFocusLocked()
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
            self.cancelRackFocusLocked()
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

    // MARK: - Remote PC & Local Cinema Control Commands

    public func applyVideoConfig(_ payload: VideoConfigPayload, completion: @escaping (Result<ActiveCaptureConfig, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let previous = self.currentConfigSnapshot()
            var updated = previous
            if let lens = payload.lens {
                updated.lens = lens
                if lens != previous.lens && payload.zoomFactor == nil {
                    updated.zoomFactor = 1.0
                }
            }
            if let width = payload.width { updated.width = width }
            if let height = payload.height { updated.height = height }
            if let fps = payload.fps { updated.fps = fps }
            if let encoding = payload.encoding { updated.encoding = encoding }
            if let bitrate = payload.bitrateMbps { updated.bitrateMbps = max(2.0, min(200.0, bitrate)) }
            if let gop = payload.gopFrames { updated.gopFrames = max(1, min(300, gop)) }
            if let stab = payload.stabilization { updated.stabilization = stab }
            if let color = payload.colorProfile { updated.colorProfile = color }
            if let zoom = payload.zoomFactor { updated.zoomFactor = max(1.0, min(10.0, zoom)) }
            if let angle180 = payload.shutterAngle180 { updated.shutterAngle180 = angle180 }
            if let blur = payload.cinematicBlur { updated.cinematicBlur = blur }
            if let fStop = payload.apertureFStop { updated.apertureFStop = max(1.4, min(16.0, fStop)) }
            if let studio = payload.studioLight { updated.studioLight = studio }

            // 10-bit Apple Log and HLG HDR require HEVC Main10 (auto-promote from 8-bit H.264).
            if (updated.colorProfile == .appleLog || updated.colorProfile == .hlgHDR) && updated.encoding == .h264 {
                updated.encoding = .hevc
            }

            // Fast path: if ONLY zoom, 180° shutter, or Cinematic Blur/aperture/Studio Light changed, apply live with zero restart!
            let needsSessionReconfig =
                updated.lens != previous.lens ||
                updated.width != previous.width ||
                updated.height != previous.height ||
                updated.fps != previous.fps ||
                updated.encoding != previous.encoding ||
                updated.colorProfile != previous.colorProfile ||
                updated.stabilization != previous.stabilization ||
                updated.bitrateMbps != previous.bitrateMbps ||
                updated.gopFrames != previous.gopFrames

            do {
                if needsSessionReconfig {
                    try self.configureCaptureSessionLocked(newConfig: updated)
                    if !self.captureSession.isRunning {
                        self.captureSession.startRunning()
                        self.setCaptureState("running")
                    }
                } else {
                    if updated.zoomFactor != previous.zoomFactor {
                        try self.applyZoomLocked(factor: updated.zoomFactor, smooth: true)
                    }
                    if updated.shutterAngle180 != previous.shutterAngle180 {
                        try self.applyShutterAngle180Locked(enabled: updated.shutterAngle180, fps: updated.fps)
                    }
                    os_unfair_lock_lock(&self.stateLock)
                    self.config = updated
                    os_unfair_lock_unlock(&self.stateLock)
                }

                let applied = self.currentConfigSnapshot()
                self.delegate?.captureEngine(self, didUpdateConfig: applied)
                completion(.success(applied))
            } catch {
                completion(.failure(error))
            }
        }
    }

    public func updateDeviceInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
        let visionOri: CGImagePropertyOrientation
        switch orientation {
        case .portrait:           visionOri = .right
        case .portraitUpsideDown: visionOri = .left
        case .landscapeLeft:      visionOri = .down
        case .landscapeRight:     visionOri = .up
        default:                  visionOri = .right
        }
        os_unfair_lock_lock(&stateLock)
        _visionOrientation = visionOri
        os_unfair_lock_unlock(&stateLock)
    }

    public func setZoomFactor(_ factor: Double, smooth: Bool = true, completion: ((Bool) -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else { completion?(false); return }
            do {
                let actual = try self.applyZoomLocked(factor: factor, smooth: smooth)
                os_unfair_lock_lock(&self.stateLock)
                self.config.zoomFactor = actual
                os_unfair_lock_unlock(&self.stateLock)
                let cfg = self.currentConfigSnapshot()
                self.delegate?.captureEngine(self, didUpdateConfig: cfg)
                completion?(true)
            } catch {
                completion?(false)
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
                    os_unfair_lock_lock(&self.stateLock)
                    self.config.shutterAngle180 = false
                    os_unfair_lock_unlock(&self.stateLock)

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
            self.cancelRackFocusLocked()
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

    /// Performs a smooth, eased optical cinema rack-focus pull to `targetLensPosition` over `durationSec`.
    public func rackFocus(to targetLensPosition: Float, durationSec: Double = 0.85, completion: @escaping (Result<Void, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeVideoDevice else {
                completion(.failure(CaptureEngineError.unsupportedControl("No active camera device.")))
                return
            }
            guard device.isLockingFocusWithCustomLensPositionSupported else {
                completion(.failure(CaptureEngineError.unsupportedControl("Optical rack focus is not supported on this lens.")))
                return
            }

            self.cancelRackFocusLocked()

            let startPos = max(0.0, min(1.0, device.lensPosition))
            let endPos = max(0.0, min(1.0, targetLensPosition))
            let totalDuration = max(0.15, min(5.0, durationSec))
            let startTime = CFAbsoluteTimeGetCurrent()

            os_unfair_lock_lock(&self.stateLock)
            self.focusMode = .manual
            os_unfair_lock_unlock(&self.stateLock)

            let timer = DispatchSource.makeTimerSource(queue: self.sessionQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                guard let self, let dev = self.activeVideoDevice else { return }
                let elapsed = CFAbsoluteTimeGetCurrent() - startTime
                let rawT = min(1.0, max(0.0, elapsed / totalDuration))
                // Smooth cubic ease-in-out curve for cinema follow-focus feel.
                let eased = rawT < 0.5
                    ? 4.0 * rawT * rawT * rawT
                    : 1.0 - pow(-2.0 * rawT + 2.0, 3.0) / 2.0
                let pos = startPos + Float(eased) * (endPos - startPos)

                do {
                    try dev.lockForConfiguration()
                    dev.setFocusModeLocked(lensPosition: pos, completionHandler: nil)
                    dev.unlockForConfiguration()
                } catch {}

                if rawT >= 1.0 {
                    self.cancelRackFocusLocked()
                }
            }
            self.rackFocusTimer = timer
            timer.resume()
            completion(.success(()))
        }
    }

    private func cancelRackFocusLocked() {
        rackFocusTimer?.cancel()
        rackFocusTimer = nil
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
            self.cancelRackFocusLocked()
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
                self.config.shutterAngle180 = false
                os_unfair_lock_unlock(&self.stateLock)

                if lock {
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

    public func activeLensSupportsAppleLog() -> Bool {
        guard let device = activeVideoDevice else { return false }
        if #available(iOS 17.0, *) {
            return device.formats.contains { $0.supportedColorSpaces.contains(.appleLog) }
        }
        return false
    }

    public func activeLensSupportsHLG() -> Bool {
        guard let device = activeVideoDevice else { return false }
        return device.formats.contains { $0.supportedColorSpaces.contains(.HLG_BT2020) }
    }

    public var isProRAWSupported: Bool {
        photoOutput.isAppleProRAWSupported
    }

    public var isRecording: Bool {
        os_unfair_lock_lock(&stateLock)
        let active = _isRecording
        os_unfair_lock_unlock(&stateLock)
        return active
    }

    public var recordingDurationSec: TimeInterval {
        os_unfair_lock_lock(&stateLock)
        let active = _isRecording
        let start = _recordingStartTime
        os_unfair_lock_unlock(&stateLock)
        guard active else { return 0 }
        return max(0, CFAbsoluteTimeGetCurrent() - start)
    }

    public var currentAudioLevel: Float {
        os_unfair_lock_lock(&stateLock)
        let lvl = _audioLevelNormalized
        os_unfair_lock_unlock(&stateLock)
        return lvl
    }

    // MARK: - Pro Photo Capture (Click Picture: HEIF / JPEG / Apple ProRAW DNG)

    public func capturePhoto(
        flashMode: AVCaptureDevice.FlashMode,
        preferProRAW: Bool,
        interfaceOrientation: UIInterfaceOrientation,
        completion: @escaping (Result<UIImage?, Error>) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.captureSession.outputs.contains(self.photoOutput) else {
                completion(.failure(CaptureEngineError.unsupportedControl("Photo output not available.")))
                return
            }

            if let conn = self.photoOutput.connection(with: .video) {
                if #available(iOS 17.0, *) {
                    let angle = self.rotationAngle(for: interfaceOrientation)
                    if conn.isVideoRotationAngleSupported(angle) {
                        conn.videoRotationAngle = angle
                    }
                } else if conn.isVideoOrientationSupported {
                    conn.videoOrientation = self.videoOrientation(for: interfaceOrientation)
                }
            }

            let settings: AVCapturePhotoSettings
            var isProRAWCapture = false

            if preferProRAW && self.photoOutput.isAppleProRAWSupported {
                self.photoOutput.isAppleProRAWEnabled = true
                if let rawFormat = self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                    AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
                }) {
                    let processedFormat: [String: Any] = self.photoOutput.availablePhotoCodecTypes.contains(.hevc)
                        ? [AVVideoCodecKey: AVVideoCodecType.hevc]
                        : [AVVideoCodecKey: AVVideoCodecType.jpeg]
                    settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat, processedFormat: processedFormat)
                    isProRAWCapture = true
                } else {
                    settings = self.makeStandardPhotoSettings()
                }
            } else {
                if self.photoOutput.isAppleProRAWSupported {
                    self.photoOutput.isAppleProRAWEnabled = false
                }
                settings = self.makeStandardPhotoSettings()
            }

            if self.photoOutput.supportedFlashModes.contains(flashMode) {
                settings.flashMode = flashMode
            }
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions

            let activeCfg = self.currentConfigSnapshot()
            let processor = PhotoCaptureProcessor(
                isProRAW: isProRAWCapture,
                cinematicBlur: activeCfg.cinematicBlur && !isProRAWCapture,
                apertureFStop: activeCfg.apertureFStop,
                studioLight: activeCfg.studioLight,
                bokehProcessor: self.bokehProcessor
            ) { [weak self] proc, result in
                if let self {
                    self.sessionQueue.async {
                        self.inFlightPhotoProcessors.removeValue(forKey: ObjectIdentifier(proc))
                    }
                    let detail = isProRAWCapture ? "ProRAW" : (activeCfg.cinematicBlur ? "PortraitBokeh" : "HEIF")
                    self.delegate?.captureEngine(self, didEmitEvent: "photoCaptured", detail: detail)
                }
                completion(result)
            }
            self.inFlightPhotoProcessors[ObjectIdentifier(processor)] = processor
            self.photoOutput.capturePhoto(with: settings, delegate: processor)
        }
    }

    private func makeStandardPhotoSettings() -> AVCapturePhotoSettings {
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            return AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        }
        return AVCapturePhotoSettings()
    }

    // MARK: - Local Hardware Video + Audio Recording (User-Triggered Record Button)

    public func startRecording(
        interfaceOrientation: UIInterfaceOrientation,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        writerQueue.async { [weak self] in
            guard let self else { return }
            guard !self.isRecording else {
                completion(.success(()))
                return
            }

            let cfg = self.currentConfigSnapshot()
            let fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("WireCam_\(Int(Date().timeIntervalSince1970)).mov")
            try? FileManager.default.removeItem(at: fileURL)

            do {
                let writer = try AVAssetWriter(outputURL: fileURL, fileType: .mov)

                let is10Bit = (cfg.colorProfile == .appleLog || cfg.colorProfile == .hlgHDR)
                let useHEVC = (cfg.encoding == .hevc || is10Bit)
                var compressionProps: [String: Any] = [
                    AVVideoAverageBitRateKey: max(12_000_000, Int(cfg.bitrateMbps * 1_000_000.0)),
                    AVVideoExpectedSourceFrameRateKey: cfg.fps
                ]
                if useHEVC && is10Bit {
                    compressionProps[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
                }

                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: useHEVC ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
                    AVVideoWidthKey: cfg.width,
                    AVVideoHeightKey: cfg.height,
                    AVVideoCompressionPropertiesKey: compressionProps
                ]

                let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                vInput.expectsMediaDataInRealTime = true
                vInput.transform = self.recordingTransform(for: interfaceOrientation, isFront: cfg.lens == .front)
                if writer.canAdd(vInput) {
                    writer.add(vInput)
                }

                var aInput: AVAssetWriterInput?
                if cfg.audioEnabled {
                    let audioSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 48_000,
                        AVNumberOfChannelsKey: max(1, cfg.audioChannels),
                        AVEncoderBitRateKey: 192_000
                    ]
                    let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                    audioIn.expectsMediaDataInRealTime = true
                    if writer.canAdd(audioIn) {
                        writer.add(audioIn)
                        aInput = audioIn
                    }
                }

                guard writer.startWriting() else {
                    throw writer.error ?? CaptureEngineError.unsupportedControl("Unable to start video writer.")
                }

                self.assetWriter = writer
                self.videoWriterInput = vInput
                self.audioWriterInput = aInput
                self.recordingURL = fileURL
                self.writerSessionStarted = false

                os_unfair_lock_lock(&self.stateLock)
                self._isRecording = true
                self._recordingStartTime = CFAbsoluteTimeGetCurrent()
                os_unfair_lock_unlock(&self.stateLock)

                self.delegate?.captureEngine(self, didEmitEvent: "recordingStarted", detail: "\(cfg.width)x\(cfg.height)@\(cfg.fps)")
                completion(.success(()))
            } catch {
                try? FileManager.default.removeItem(at: fileURL)
                completion(.failure(error))
            }
        }
    }

    public func stopRecording(completion: @escaping (Result<UIImage?, Error>) -> Void) {
        writerQueue.async { [weak self] in
            guard let self else { return }

            os_unfair_lock_lock(&self.stateLock)
            let wasRecording = self._isRecording
            self._isRecording = false
            os_unfair_lock_unlock(&self.stateLock)

            guard wasRecording, let writer = self.assetWriter, let url = self.recordingURL else {
                completion(.success(nil))
                return
            }

            let started = self.writerSessionStarted
            self.videoWriterInput?.markAsFinished()
            self.audioWriterInput?.markAsFinished()
            self.assetWriter = nil
            self.videoWriterInput = nil
            self.audioWriterInput = nil
            self.recordingURL = nil
            self.writerSessionStarted = false

            guard started else {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                completion(.success(nil))
                return
            }

            writer.finishWriting { [weak self] in
                guard writer.status == .completed else {
                    let err = writer.error ?? CaptureEngineError.unsupportedControl("Video recording failed.")
                    try? FileManager.default.removeItem(at: url)
                    completion(.failure(err))
                    return
                }

                // Generate quick first-frame thumbnail before saving and deleting temp file.
                let thumb = Self.generateVideoThumbnail(for: url)
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                    guard status == .authorized || status == .limited else {
                        try? FileManager.default.removeItem(at: url)
                        completion(.failure(CaptureEngineError.unsupportedControl("Photos permission required to save video.")))
                        return
                    }
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                    }) { success, error in
                        try? FileManager.default.removeItem(at: url)
                        if success {
                            if let self {
                                self.delegate?.captureEngine(self, didEmitEvent: "recordingSaved", detail: "Saved to Photos")
                            }
                            completion(.success(thumb))
                        } else {
                            completion(.failure(error ?? CaptureEngineError.unsupportedControl("Failed to save video to Photos.")))
                        }
                    }
                }
            }
        }
    }

    private func appendVideoSampleToWriter(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording else { return }
        writerQueue.async { [weak self] in
            guard let self, let writer = self.assetWriter, let vInput = self.videoWriterInput else { return }
            guard writer.status == .writing else { return }
            if !self.writerSessionStarted {
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                writer.startSession(atSourceTime: pts)
                self.writerSessionStarted = true
            }
            if vInput.isReadyForMoreMediaData {
                vInput.append(sampleBuffer)
            }
        }
    }

    private func appendAudioSampleToWriter(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording else { return }
        writerQueue.async { [weak self] in
            guard let self, let writer = self.assetWriter, let aInput = self.audioWriterInput else { return }
            guard writer.status == .writing, self.writerSessionStarted else { return }
            if aInput.isReadyForMoreMediaData {
                aInput.append(sampleBuffer)
            }
        }
    }

    private static func generateVideoThumbnail(for url: URL) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 240)
        if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) {
            return UIImage(cgImage: cg)
        }
        return nil
    }

    private func rotationAngle(for orientation: UIInterfaceOrientation) -> CGFloat {
        switch orientation {
        case .portrait:           return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft:      return 180
        case .landscapeRight:     return 0
        default:                  return 90
        }
    }

    private func videoOrientation(for orientation: UIInterfaceOrientation) -> AVCaptureVideoOrientation {
        switch orientation {
        case .portrait:           return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft:      return .landscapeLeft
        case .landscapeRight:     return .landscapeRight
        default:                  return .portrait
        }
    }

    private func recordingTransform(for orientation: UIInterfaceOrientation, isFront: Bool) -> CGAffineTransform {
        // Video frames arrive in native landscapeRight (0 deg). Rotate metadata transform so Photos plays upright.
        switch orientation {
        case .portrait:
            return CGAffineTransform(rotationAngle: .pi / 2.0)
        case .portraitUpsideDown:
            return CGAffineTransform(rotationAngle: -.pi / 2.0)
        case .landscapeLeft:
            return CGAffineTransform(rotationAngle: .pi)
        case .landscapeRight:
            return .identity
        default:
            return isFront ? CGAffineTransform(rotationAngle: .pi / 2.0) : CGAffineTransform(rotationAngle: .pi / 2.0)
        }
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
            var hasAppleLog = false
            var hasHLG = false
            var hasP3 = false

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
                if #available(iOS 17.0, *) {
                    if format.supportedColorSpaces.contains(.appleLog) { hasAppleLog = true }
                }
                if format.supportedColorSpaces.contains(.HLG_BT2020) { hasHLG = true }
                if format.supportedColorSpaces.contains(.P3_D65) { hasP3 = true }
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
                hasTorch: device.hasTorch,
                supportsAppleLog: hasAppleLog,
                supportsHLGHDR: hasHLG,
                supportsP3WideColor: hasP3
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
        let expBias = device?.exposureTargetBias ?? 0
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
            exposureBias: expBias,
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

        cancelRackFocusLocked()

        // Invalidate existing encoder before reconfiguring session dimensions/codec/color.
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

        // 3. Select best sensor format, FPS, and color space (including 10-bit Apple Log / HLG HDR)
        let appliedFormat = try selectBestFormat(
            on: videoDevice,
            targetWidth: newConfig.width,
            targetHeight: newConfig.height,
            targetFPS: newConfig.fps,
            requestedColorProfile: newConfig.colorProfile
        )

        // 4. Video Data Output (strictly drop late frames, zero CoreImage/Metal filters)
        let is10Bit = (appliedFormat.colorProfile == .appleLog || appliedFormat.colorProfile == .hlgHDR)
        let desiredPixelFormat: OSType
        if newConfig.encoding == .rawBGRA {
            desiredPixelFormat = kCVPixelFormatType_32BGRA
        } else if is10Bit && newConfig.encoding == .hevc {
            desiredPixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        } else {
            desiredPixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }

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

        // 5. Audio Data Output
        audioOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)
        if !captureSession.outputs.contains(audioOutput) {
            if captureSession.canAddOutput(audioOutput) {
                captureSession.addOutput(audioOutput)
            }
        }

        // 5b. Photo Output (for Click Picture / ProRAW still capture)
        if !captureSession.outputs.contains(photoOutput) {
            if captureSession.canAddOutput(photoOutput) {
                captureSession.addOutput(photoOutput)
            }
        }
        if let maxDims = videoDevice.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }) {
            photoOutput.maxPhotoDimensions = maxDims
        }

        // 6. Configure connection for native landscape sensor readout & Cinema stabilization mode
        if let connection = videoOutput.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = mapStabilizationMode(newConfig.stabilization)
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

        // 7. Apply ISP focal-length zoom and 180-degree shutter lock if enabled
        let appliedZoom = (try? applyZoomLocked(factor: newConfig.zoomFactor, smooth: false)) ?? 1.0
        if newConfig.shutterAngle180 {
            try? applyShutterAngle180Locked(enabled: true, fps: appliedFormat.fps)
        }

        // Save actual applied parameters
        var finalConfig = newConfig
        finalConfig.width = appliedFormat.width
        finalConfig.height = appliedFormat.height
        finalConfig.fps = appliedFormat.fps
        finalConfig.colorProfile = appliedFormat.colorProfile
        finalConfig.zoomFactor = appliedZoom

        os_unfair_lock_lock(&stateLock)
        self.config = finalConfig
        if !finalConfig.shutterAngle180 {
            self.exposureMode = .auto
        }
        self.focusMode = .auto
        self.whiteBalanceMode = .auto
        os_unfair_lock_unlock(&stateLock)

        // 8. Create VideoToolbox hardware encoder (8-bit or 10-bit HEVC Main10) if using H.264 / HEVC
        if finalConfig.encoding == .h264 || finalConfig.encoding == .hevc {
            let isHEVC = (finalConfig.encoding == .hevc)
            videoOutputQueue.sync {
                self.encoder = HardwareVideoEncoder(
                    width: finalConfig.width,
                    height: finalConfig.height,
                    fps: finalConfig.fps,
                    isHEVC: isHEVC,
                    colorProfile: finalConfig.colorProfile,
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

    private func mapStabilizationMode(_ choice: StabilizationChoice) -> AVCaptureVideoStabilizationMode {
        switch choice {
        case .off:
            return .off
        case .standard:
            return .standard
        case .cinematic:
            return .cinematic
        case .cinematicExtended:
            return .cinematicExtended
        case .action:
            if #available(iOS 18.0, *) {
                return .cinematicExtendedEnhanced
            }
            return .cinematicExtended
        }
    }

    @discardableResult
    private func applyZoomLocked(factor: Double, smooth: Bool) throws -> Double {
        guard let device = activeVideoDevice else { return 1.0 }
        let maxAllowed = min(Double(device.activeFormat.videoMaxZoomFactor), 10.0)
        let clamped = CGFloat(max(1.0, min(maxAllowed, factor)))

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        if device.isRampingVideoZoom {
            device.cancelVideoZoomRamp()
        }
        if smooth {
            device.ramp(toVideoZoomFactor: clamped, withRate: 6.0)
        } else {
            device.videoZoomFactor = clamped
        }
        return Double(clamped)
    }

    private func applyShutterAngle180Locked(enabled: Bool, fps: Int) throws {
        guard let device = activeVideoDevice else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        if enabled, device.isExposureModeSupported(.custom) {
            let format = device.activeFormat
            let idealSec = 1.0 / (2.0 * Double(max(1, fps))) // 180-degree shutter rule
            let minSec = CMTimeGetSeconds(format.minExposureDuration)
            let maxSec = CMTimeGetSeconds(format.maxExposureDuration)
            let clampedSec = max(minSec, min(maxSec, idealSec))
            let duration = CMTimeMakeWithSeconds(clampedSec, preferredTimescale: 1_000_000)
            let currentISO = max(format.minISO, min(format.maxISO, device.iso))
            device.setExposureModeCustom(duration: duration, iso: currentISO, completionHandler: nil)

            os_unfair_lock_lock(&stateLock)
            exposureMode = .manual
            os_unfair_lock_unlock(&stateLock)
        } else if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
            os_unfair_lock_lock(&stateLock)
            exposureMode = .auto
            os_unfair_lock_unlock(&stateLock)
        }
    }

    private func selectBestFormat(
        on device: AVCaptureDevice,
        targetWidth: Int,
        targetHeight: Int,
        targetFPS: Int,
        requestedColorProfile: ColorProfileChoice
    ) throws -> (width: Int, height: Int, fps: Int, colorProfile: ColorProfileChoice) {
        let desiredFPS = Double(targetFPS)
        let wants10Bit = (requestedColorProfile == .appleLog || requestedColorProfile == .hlgHDR)

        let desiredColorSpace: AVCaptureColorSpace
        switch requestedColorProfile {
        case .appleLog:
            if #available(iOS 17.0, *) {
                desiredColorSpace = .appleLog
            } else {
                desiredColorSpace = .P3_D65
            }
        case .hlgHDR:
            desiredColorSpace = .HLG_BT2020
        case .p3Wide:
            desiredColorSpace = .P3_D65
        case .sdrRec709:
            desiredColorSpace = .sRGB
        }

        var bestFormat: AVCaptureDevice.Format?
        var bestScore: Int = Int.min
        var bestDims: (Int, Int) = (targetWidth, targetHeight)
        var bestFPS: Int = targetFPS

        for format in device.formats {
            let desc = format.formatDescription
            let subType = CMFormatDescriptionGetMediaSubType(desc)
            let is8Bit420 = (subType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || subType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            let is10Bit420 = (subType == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                || subType == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)

            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            let w = Int(dims.width)
            let h = Int(dims.height)

            let supportsExactFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= desiredFPS && desiredFPS <= $0.maxFrameRate
            }
            let maxSupportedFPS = format.videoSupportedFrameRateRanges.map { Int($0.maxFrameRate.rounded()) }.max() ?? 30
            let supportsColor = format.supportedColorSpaces.contains(desiredColorSpace)

            var score = 0
            if w == targetWidth && h == targetHeight {
                score += 100_000
            } else {
                let pixelDiff = abs((w * h) - (targetWidth * targetHeight)) / 1000
                score -= pixelDiff
            }
            if supportsExactFPS { score += 25_000 }
            if supportsColor { score += 30_000 }
            if wants10Bit {
                if is10Bit420 { score += 10_000 }
            } else {
                if is8Bit420 { score += 5_000 }
                if format.isVideoHDRSupported { score -= 250 }
            }
            if !format.isVideoBinned { score += 1_000 }

            if score > bestScore {
                bestScore = score
                bestFormat = format
                bestDims = (w, h)
                bestFPS = supportsExactFPS ? targetFPS : min(targetFPS, maxSupportedFPS)
            }
        }

        guard let chosen = bestFormat else {
            return (targetWidth, targetHeight, targetFPS, .sdrRec709)
        }

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        device.activeFormat = chosen

        // Resolve actual applied color space on the chosen sensor format
        let appliedProfile: ColorProfileChoice
        if chosen.supportedColorSpaces.contains(desiredColorSpace) {
            if chosen.isVideoHDRSupported {
                device.automaticallyAdjustsVideoHDREnabled = false
                device.isVideoHDREnabled = (requestedColorProfile == .hlgHDR)
            }
            device.activeColorSpace = desiredColorSpace
            appliedProfile = requestedColorProfile
        } else {
            if chosen.isVideoHDRSupported {
                device.automaticallyAdjustsVideoHDREnabled = false
                device.isVideoHDREnabled = false
            }
            if chosen.supportedColorSpaces.contains(.P3_D65) && requestedColorProfile != .sdrRec709 {
                device.activeColorSpace = .P3_D65
                appliedProfile = .p3Wide
            } else {
                device.activeColorSpace = .sRGB
                appliedProfile = .sdrRec709
            }
        }

        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, bestFPS)))
        device.activeVideoMinFrameDuration = frameDuration
        device.activeVideoMaxFrameDuration = frameDuration

        return (bestDims.0, bestDims.1, bestFPS, appliedProfile)
    }

    private func configureAudioSession() throws {
        let audioSession = AVAudioSession.sharedInstance()
        let cfg = currentConfigSnapshot()
        try audioSession.setCategory(.record, mode: .measurement, options: [])
        try audioSession.setPreferredSampleRate(Double(cfg.audioSampleRate))
        try audioSession.setPreferredIOBufferDuration(0.005)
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

    // MARK: - Uncompressed 48 kHz 16-bit LE PCM Audio Pipeline + Live Audio VU Meter

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        os_unfair_lock_lock(&stateLock)
        let enabled = config.audioEnabled && !isAudioInterrupted
        os_unfair_lock_unlock(&stateLock)

        guard enabled else {
            os_unfair_lock_lock(&stateLock)
            _audioLevelNormalized = 0
            os_unfair_lock_unlock(&stateLock)
            return
        }

        // Feed local recorder if user actively started recording.
        if isRecording {
            appendAudioSampleToWriter(sampleBuffer)
        }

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

        // Compute lightweight peak amplitude for Pro VU meter (samples strided by 4 for near-zero CPU cost).
        var peak: Float = 0.0
        if isSignedInt && asbd.mBitsPerChannel == 16 && !isBigEndian {
            let count = dataLength / 2
            let i16 = UnsafeRawPointer(rawPtr).assumingMemoryBound(to: Int16.self)
            var idx = 0
            while idx < count {
                let v = abs(Float(i16[idx])) / 32768.0
                if v > peak { peak = v }
                idx += 4
            }
        } else if isFloat && asbd.mBitsPerChannel == 32 {
            let count = dataLength / 4
            let f32 = UnsafeRawPointer(rawPtr).assumingMemoryBound(to: Float.self)
            var idx = 0
            while idx < count {
                let v = abs(f32[idx])
                if v > peak { peak = v }
                idx += 4
            }
        }
        let db = 20.0 * log10(max(peak, 0.0001))
        let normalized = max(0.0, min(1.0, (db + 55.0) / 55.0))
        os_unfair_lock_lock(&stateLock)
        _audioLevelNormalized = normalized
        os_unfair_lock_unlock(&stateLock)

        guard transport.isClientConnected else { return }

        let pcm16Data: Data
        if isSignedInt && asbd.mBitsPerChannel == 16 && !isBigEndian {
            pcm16Data = Data(bytes: rawPtr, count: dataLength)
        } else if isFloat && asbd.mBitsPerChannel == 32 {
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
            os_unfair_lock_lock(&stateLock)
            let blurEnabled = config.cinematicBlur
            let fStop = config.apertureFStop
            let studioLight = config.studioLight
            let fps = config.fps
            let visionOri = _visionOrientation
            os_unfair_lock_unlock(&stateLock)

            let effectiveBuffer: CMSampleBuffer
            if blurEnabled,
               let blurred = bokehProcessor.processVideoSampleBuffer(
                sampleBuffer,
                fStop: fStop,
                studioLight: studioLight,
                highFrameRate: fps >= 48,
                visionOrientation: visionOri
               ) {
                effectiveBuffer = blurred
                onProcessedVideoSampleBuffer?(blurred)
            } else {
                effectiveBuffer = sampleBuffer
            }

            // 1. Feed local hardware video recorder if user tapped Record.
            if isRecording {
                appendVideoSampleToWriter(effectiveBuffer)
            }

            // 2. Feed USB low-latency stream if PC is connected.
            guard transport.isClientConnected else { return }

            if let encoder = self.encoder {
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(effectiveBuffer) else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(effectiveBuffer)
                let duration = CMSampleBufferGetDuration(effectiveBuffer)
                encoder.encode(pixelBuffer: pixelBuffer, pts: pts, duration: duration)
            } else {
                handleRawVideoSample(effectiveBuffer)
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

// MARK: - PhotoCaptureProcessor (Saves HEIF / Portrait Bokeh / Apple ProRAW DNG to Photos)

private final class PhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate {
    private let isProRAW: Bool
    private let cinematicBlur: Bool
    private let apertureFStop: Double
    private let studioLight: Bool
    private let bokehProcessor: CinematicBokehProcessor
    private let completion: (PhotoCaptureProcessor, Result<UIImage?, Error>) -> Void
    private var rawPhotoData: Data?
    private var processedPhotoData: Data?
    private var thumbnail: UIImage?

    init(
        isProRAW: Bool,
        cinematicBlur: Bool,
        apertureFStop: Double,
        studioLight: Bool,
        bokehProcessor: CinematicBokehProcessor,
        completion: @escaping (PhotoCaptureProcessor, Result<UIImage?, Error>) -> Void
    ) {
        self.isProRAW = isProRAW
        self.cinematicBlur = cinematicBlur
        self.apertureFStop = apertureFStop
        self.studioLight = studioLight
        self.bokehProcessor = bokehProcessor
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            completion(self, .failure(error))
            return
        }
        guard let data = photo.fileDataRepresentation() else { return }
        if photo.isRawPhoto {
            rawPhotoData = data
        } else {
            processedPhotoData = data
            thumbnail = UIImage(data: data)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if let error {
            completion(self, .failure(error))
            return
        }

        // If Cinematic Portrait Blur is ON (and not ProRAW), render accurate Portrait bokeh onto the photo.
        if cinematicBlur, !isProRAW,
           let baseData = processedPhotoData,
           let srcImage = UIImage(data: baseData),
           let blurredImage = bokehProcessor.applyPortraitBokeh(to: srcImage, fStop: apertureFStop, studioLight: studioLight),
           let jpegData = blurredImage.jpegData(compressionQuality: 0.94) {
            processedPhotoData = jpegData
            thumbnail = blurredImage
        }

        let primaryData = rawPhotoData ?? processedPhotoData
        guard let primaryData else {
            completion(self, .failure(CaptureEngineError.unsupportedControl("No photo data captured.")))
            return
        }

        if thumbnail == nil, let data = processedPhotoData ?? rawPhotoData {
            thumbnail = UIImage(data: data)
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                self.completion(self, .failure(CaptureEngineError.unsupportedControl("Photos permission denied.")))
                return
            }

            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                if let rawData = self.rawPhotoData {
                    let rawOpts = PHAssetResourceCreationOptions()
                    rawOpts.uniformTypeIdentifier = "com.adobe.raw-image"
                    request.addResource(with: .photo, data: rawData, options: rawOpts)
                    if let altData = self.processedPhotoData {
                        request.addResource(with: .alternatePhoto, data: altData, options: nil)
                    }
                } else {
                    request.addResource(with: .photo, data: primaryData, options: nil)
                }
            }) { success, saveError in
                if success {
                    self.completion(self, .success(self.thumbnail))
                } else {
                    self.completion(self, .failure(saveError ?? CaptureEngineError.unsupportedControl("Failed to save photo.")))
                }
            }
        }
    }
}
