import UIKit
import AVFoundation

/// Ultra-lightweight UIKit host controller for WireCamSender.
/// Manages USB transport + camera capture orchestration, thermal/battery telemetry,
/// auto-lock prevention, and OLED blackout battery-saver mode (detaching preview rendering).
public final class MinimalViewController: UIViewController {

    private let transport: USBTransportServer
    private let captureEngine: CameraCaptureEngine

    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let hudContainer = UIView()
    private let statusBadge = UILabel()
    private let streamInfoLabel = UILabel()
    private let statsLabel = UILabel()
    private let thermalBatteryLabel = UILabel()
    private let blackoutButton = UIButton(type: .system)
    private let wakeHintLabel = UILabel()

    private var telemetryTimer: Timer?
    private var transportState: USBTransportState = .stopped
    private var isBlackoutActive: Bool = false
    private var savedScreenBrightness: CGFloat?
    private var observers: [NSObjectProtocol] = []

    public init(port: UInt16 = WireProtocol.defaultTCPPort) {
        self.transport = USBTransportServer(port: port)
        self.captureEngine = CameraCaptureEngine(transport: transport)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        telemetryTimer?.invalidate()
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        restoreBrightnessIfNeeded()
        UIApplication.shared.isIdleTimerDisabled = false
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    // MARK: - Status Bar & System Gestures

    public override var prefersStatusBarHidden: Bool { true }

    public override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    // MARK: - Lifecycle

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        // Keep device awake and monitor battery/thermal state continuously.
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true

        setupPreviewLayer()
        setupMinimalHUD()
        setupGestures()
        registerSystemObservers()

        transport.delegate = self
        captureEngine.delegate = self

        transport.start()
        captureEngine.start { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success:
                    self.refreshHUD()
                case .failure(let error):
                    self.statusBadge.text = "CAMERA ERROR: \(error.localizedDescription)"
                    self.statusBadge.textColor = .systemRed
                }
            }
        }

        startTelemetryTimer()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updatePreviewOrientation()
    }

    // MARK: - Minimal UI Setup

    private func setupPreviewLayer() {
        let layer = AVCaptureVideoPreviewLayer(session: captureEngine.captureSession)
        layer.videoGravity = .resizeAspect
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        self.previewLayer = layer
    }

    private func setupMinimalHUD() {
        hudContainer.translatesAutoresizingMaskIntoConstraints = false
        hudContainer.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        hudContainer.layer.cornerRadius = 10
        view.addSubview(hudContainer)

        let monoFont = UIFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        let titleFont = UIFont.monospacedSystemFont(ofSize: 13, weight: .bold)

        statusBadge.font = titleFont
        statusBadge.textColor = .systemYellow
        statusBadge.text = "USB LISTENING :\(transport.port)"

        streamInfoLabel.font = monoFont
        streamInfoLabel.textColor = .white
        streamInfoLabel.text = "Initializing sensor..."

        statsLabel.font = monoFont
        statsLabel.textColor = UIColor(white: 0.85, alpha: 1.0)
        statsLabel.text = "0.0 Mbps | Sent: 0 | Drop: 0"

        thermalBatteryLabel.font = monoFont
        thermalBatteryLabel.textColor = UIColor(white: 0.85, alpha: 1.0)
        thermalBatteryLabel.text = "Thermal: nominal | Batt: --%"

        var buttonConfig = UIButton.Configuration.filled()
        buttonConfig.title = "OLED Blackout"
        buttonConfig.baseForegroundColor = .white
        buttonConfig.baseBackgroundColor = UIColor(white: 0.16, alpha: 0.95)
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        buttonConfig.cornerStyle = .medium
        buttonConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
            return outgoing
        }
        blackoutButton.configuration = buttonConfig
        blackoutButton.layer.borderWidth = 1
        blackoutButton.layer.borderColor = UIColor(white: 0.35, alpha: 1.0).cgColor
        blackoutButton.layer.cornerRadius = 8
        blackoutButton.addTarget(self, action: #selector(didTapBlackoutButton), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            statusBadge,
            streamInfoLabel,
            statsLabel,
            thermalBatteryLabel,
            blackoutButton
        ])
        stack.axis = .vertical
        stack.spacing = 6
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        hudContainer.addSubview(stack)

        wakeHintLabel.translatesAutoresizingMaskIntoConstraints = false
        wakeHintLabel.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        wakeHintLabel.textColor = UIColor(white: 0.25, alpha: 1.0)
        wakeHintLabel.text = "Double-tap to wake screen"
        wakeHintLabel.alpha = 0
        view.addSubview(wakeHintLabel)

        NSLayoutConstraint.activate([
            hudContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            hudContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            hudContainer.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),

            stack.topAnchor.constraint(equalTo: hudContainer.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: hudContainer.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: hudContainer.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: hudContainer.trailingAnchor, constant: -12),

            wakeHintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            wakeHintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -18)
        ])
    }

    private func setupGestures() {
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTapInBlackout))
        singleTap.numberOfTapsRequired = 1

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2

        singleTap.require(toFail: doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(doubleTap)
    }

    // MARK: - OLED Blackout Battery-Saver Mode

    @objc private func didTapBlackoutButton() {
        setBlackoutMode(true)
    }

    @objc private func handleSingleTapInBlackout() {
        guard isBlackoutActive else { return }
        wakeHintLabel.alpha = 0.8
        UIView.animate(withDuration: 1.6, delay: 0.4, options: [.allowUserInteraction]) {
            self.wakeHintLabel.alpha = 0.0
        }
    }

    @objc private func handleDoubleTap() {
        if isBlackoutActive {
            setBlackoutMode(false)
        }
    }

    public func setBlackoutMode(_ enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.isBlackoutActive != enabled else { return }
            self.isBlackoutActive = enabled

            if enabled {
                // Detach AVCaptureVideoPreviewLayer completely so the GPU does zero preview compositing.
                self.previewLayer?.session = nil
                self.previewLayer?.isHidden = true
                self.hudContainer.isHidden = true
                self.wakeHintLabel.alpha = 0.0

                if self.savedScreenBrightness == nil {
                    self.savedScreenBrightness = UIScreen.main.brightness
                }
                UIScreen.main.brightness = 0.0
            } else {
                self.restoreBrightnessIfNeeded()
                self.previewLayer?.session = self.captureEngine.captureSession
                self.previewLayer?.isHidden = false
                self.hudContainer.isHidden = false
                self.updatePreviewOrientation()
                self.refreshHUD()
            }

            self.sendTelemetryNow()
        }
    }

    private func restoreBrightnessIfNeeded() {
        if let saved = savedScreenBrightness {
            UIScreen.main.brightness = saved
            savedScreenBrightness = nil
        }
    }

    private func updatePreviewOrientation() {
        guard let connection = previewLayer?.connection else { return }
        let interfaceOrientation = view.window?.windowScene?.interfaceOrientation ?? .landscapeRight

        if #available(iOS 17.0, *) {
            let angle: CGFloat
            switch interfaceOrientation {
            case .portrait:           angle = 90
            case .portraitUpsideDown: angle = 270
            case .landscapeLeft:      angle = 180
            case .landscapeRight:     angle = 0
            default:                  angle = 0
            }
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        } else if connection.isVideoOrientationSupported {
            switch interfaceOrientation {
            case .portrait:           connection.videoOrientation = .portrait
            case .portraitUpsideDown: connection.videoOrientation = .portraitUpsideDown
            case .landscapeLeft:      connection.videoOrientation = .landscapeLeft
            case .landscapeRight:     connection.videoOrientation = .landscapeRight
            default:                  connection.videoOrientation = .landscapeRight
            }
        }
    }

    // MARK: - Telemetry & HUD Updates

    private func startTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.sendTelemetryNow()
            if !self.isBlackoutActive {
                self.refreshHUD()
            }
        }
    }

    private func buildTelemetry() -> DeviceTelemetry {
        let sensor = captureEngine.snapshotSensorReadout()
        let metrics = transport.snapshotMetrics()
        let batteryLevel = UIDevice.current.batteryLevel
        let batteryStateStr: String
        switch UIDevice.current.batteryState {
        case .unplugged: batteryStateStr = "unplugged"
        case .charging:  batteryStateStr = "charging"
        case .full:      batteryStateStr = "full"
        default:         batteryStateStr = "unknown"
        }

        return DeviceTelemetry(
            timestampUnixMs: Int64(Date().timeIntervalSince1970 * 1000.0),
            batteryLevel: batteryLevel,
            batteryState: batteryStateStr,
            thermalState: thermalStateString(ProcessInfo.processInfo.thermalState),
            captureState: sensor.captureState,
            activeLens: sensor.config.lens,
            width: sensor.config.width,
            height: sensor.config.height,
            fps: sensor.config.fps,
            encoding: sensor.config.encoding,
            bitrateMbps: sensor.config.bitrateMbps,
            gopFrames: sensor.config.gopFrames,
            audioEnabled: sensor.config.audioEnabled,
            audioSampleRate: sensor.config.audioSampleRate,
            audioChannels: sensor.config.audioChannels,
            blackoutActive: isBlackoutActive,
            torchActive: sensor.torchActive,
            exposureMode: sensor.exposureMode,
            currentISO: sensor.iso,
            currentShutterSec: sensor.shutterSec,
            focusMode: sensor.focusMode,
            currentLensPosition: sensor.lensPosition,
            whiteBalanceMode: sensor.whiteBalanceMode,
            currentTempKelvin: sensor.tempKelvin,
            currentTint: sensor.tint,
            sentVideoFrames: metrics.sentVideoFrames,
            droppedVideoFrames: metrics.droppedVideoFrames,
            sentAudioPackets: metrics.sentAudioPackets,
            estimatedBitrateMbps: metrics.estimatedBitrateMbps
        )
    }

    private func sendTelemetryNow() {
        guard transport.isClientConnected else { return }
        transport.sendTelemetry(.telemetry(buildTelemetry()))
    }

    private func refreshHUD() {
        guard !isBlackoutActive else { return }

        let telemetry = buildTelemetry()

        switch transportState {
        case .connected(let port):
            statusBadge.text = "USB CONNECTED (127.0.0.1:\(port))"
            statusBadge.textColor = .systemGreen
        case .listening(let port):
            statusBadge.text = "USB LISTENING (127.0.0.1:\(port))"
            statusBadge.textColor = .systemYellow
        case .failed(let msg):
            statusBadge.text = "USB RECOVERING: \(msg)"
            statusBadge.textColor = .systemOrange
        case .stopped:
            statusBadge.text = "USB STOPPED"
            statusBadge.textColor = .systemRed
        }

        let audioDesc = telemetry.audioEnabled ? "PCM 48kHz" : "Audio OFF"
        streamInfoLabel.text = "\(telemetry.activeLens.rawValue) | \(telemetry.width)x\(telemetry.height)@\(telemetry.fps) | \(telemetry.encoding.rawValue.uppercased()) | \(audioDesc)"
        statsLabel.text = String(
            format: "%.1f Mbps | Sent: %llu | Drop: %llu | Audio: %llu",
            telemetry.estimatedBitrateMbps,
            telemetry.sentVideoFrames,
            telemetry.droppedVideoFrames,
            telemetry.sentAudioPackets
        )

        let battPct = telemetry.batteryLevel >= 0 ? "\(Int((telemetry.batteryLevel * 100).rounded()))%" : "--%"
        thermalBatteryLabel.text = "Thermal: \(telemetry.thermalState) | Batt: \(battPct) (\(telemetry.batteryState))"
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:  thermalBatteryLabel.textColor = UIColor(white: 0.85, alpha: 1.0)
        case .fair:     thermalBatteryLabel.textColor = .systemYellow
        case .serious:  thermalBatteryLabel.textColor = .systemOrange
        case .critical: thermalBatteryLabel.textColor = .systemRed
        @unknown default: thermalBatteryLabel.textColor = .white
        }
    }

    private func thermalStateString(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal:  return "nominal"
        case .fair:     return "fair"
        case .serious:  return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    // MARK: - System Lifecycle, Thermal & Battery Observers

    private func registerSystemObservers() {
        let nc = NotificationCenter.default

        observers.append(nc.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let state = self.thermalStateString(ProcessInfo.processInfo.thermalState)
            self.transport.sendTelemetry(.event("thermalStateChanged", detail: state))
            self.sendTelemetryNow()
            self.refreshHUD()
        })

        observers.append(nc.addObserver(
            forName: UIDevice.batteryLevelDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sendTelemetryNow()
            self?.refreshHUD()
        })

        observers.append(nc.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sendTelemetryNow()
            self?.refreshHUD()
        })

        observers.append(nc.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.restoreBrightnessIfNeeded()
            self.captureEngine.handleEnterBackground()
        })

        observers.append(nc.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            UIApplication.shared.isIdleTimerDisabled = true
            self.transport.ensureListening()
            self.captureEngine.handleEnterForeground()
            if self.isBlackoutActive {
                self.savedScreenBrightness = UIScreen.main.brightness
                UIScreen.main.brightness = 0.0
            }
        })

        observers.append(nc.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            UIApplication.shared.isIdleTimerDisabled = true
            self.transport.ensureListening()
            self.refreshHUD()
        })
    }
}

// MARK: - USBTransportServerDelegate

extension MinimalViewController: USBTransportServerDelegate {

    public func usbTransport(_ server: USBTransportServer, didChangeState state: USBTransportState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.transportState = state
            self.refreshHUD()

            if case .connected = state {
                // Immediately send IDR keyframe + device capabilities + initial telemetry to the newly attached PC.
                self.captureEngine.requestKeyframe(discontinuity: true)
                let caps = self.captureEngine.collectCapabilities()
                self.transport.sendTelemetry(.capabilities(caps))
                self.sendTelemetryNow()
            }
        }
    }

    public func usbTransportDidDropVideoFrame(_ server: USBTransportServer) {
        // Request an IDR keyframe on the next accepted frame so the PC decoder recovers immediately without macroblock artifacts.
        captureEngine.requestKeyframe(discontinuity: true)
    }

    public func usbTransport(_ server: USBTransportServer, didReceiveCommand command: ControlCommandEnvelope) {
        let cmdId = command.id

        let reply: (Result<Void, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.transport.sendTelemetry(.ack(id: cmdId, ok: true))
                DispatchQueue.main.async {
                    self.sendTelemetryNow()
                    self.refreshHUD()
                }
            case .failure(let error):
                self.transport.sendTelemetry(.ack(id: cmdId, ok: false, error: error.localizedDescription))
            }
        }

        switch command.type {
        case .configureVideo:
            guard let payload = command.video else {
                reply(.failure(CaptureEngineError.unsupportedControl("Missing 'video' payload.")))
                return
            }
            captureEngine.applyVideoConfig(payload) { result in
                reply(result.map { _ in () })
            }

        case .configureAudio:
            guard let payload = command.audio else {
                reply(.failure(CaptureEngineError.unsupportedControl("Missing 'audio' payload.")))
                return
            }
            captureEngine.applyAudioConfig(payload, completion: reply)

        case .setExposure:
            guard let payload = command.exposure else {
                reply(.failure(CaptureEngineError.unsupportedControl("Missing 'exposure' payload.")))
                return
            }
            captureEngine.applyExposure(payload, completion: reply)

        case .setFocus:
            guard let payload = command.focus else {
                reply(.failure(CaptureEngineError.unsupportedControl("Missing 'focus' payload.")))
                return
            }
            captureEngine.applyFocus(payload, completion: reply)

        case .setWhiteBalance:
            guard let payload = command.whiteBalance else {
                reply(.failure(CaptureEngineError.unsupportedControl("Missing 'whiteBalance' payload.")))
                return
            }
            captureEngine.applyWhiteBalance(payload, completion: reply)

        case .setTorch:
            guard let payload = command.torch else {
                reply(.failure(CaptureEngineError.unsupportedControl("Missing 'torch' payload.")))
                return
            }
            captureEngine.applyTorch(payload, completion: reply)

        case .setBlackoutMode:
            guard let payload = command.blackout else {
                reply(.failure(CaptureEngineError.unsupportedControl("Missing 'blackout' payload.")))
                return
            }
            setBlackoutMode(payload.enabled)
            transport.sendTelemetry(.ack(id: cmdId, ok: true))

        case .requestKeyframe:
            captureEngine.requestKeyframe(discontinuity: false)
            transport.sendTelemetry(.ack(id: cmdId, ok: true))

        case .getCapabilities:
            let caps = captureEngine.collectCapabilities()
            transport.sendTelemetry(.capabilities(caps, commandId: cmdId))
        }
    }
}

// MARK: - CameraCaptureEngineDelegate

extension MinimalViewController: CameraCaptureEngineDelegate {

    public func captureEngine(_ engine: CameraCaptureEngine, didUpdateConfig config: ActiveCaptureConfig) {
        DispatchQueue.main.async { [weak self] in
            self?.refreshHUD()
            self?.sendTelemetryNow()
        }
    }

    public func captureEngine(_ engine: CameraCaptureEngine, didEmitEvent name: String, detail: String?) {
        transport.sendTelemetry(.event(name, detail: detail))
        DispatchQueue.main.async { [weak self] in
            self?.refreshHUD()
        }
    }
}
