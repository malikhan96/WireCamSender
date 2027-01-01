import UIKit
import AVFoundation
import CoreMotion

// MARK: - Liquid Glass Visual Container (Native iOS 26/27 UIGlassEffect + iOS 16–18 Fallback)

private final class GlassPillView: UIVisualEffectView {
    init(cornerRadius: CGFloat, interactive: Bool = false) {
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = interactive
            super.init(effect: glass)
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            clipsToBounds = true
        } else {
            super.init(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
            clipsToBounds = true
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.65
            layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        }
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

// MARK: - Apple Camera-Style Animated Focus Reticle

private final class FocusReticleView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 76, height: 76))
        isUserInteractionEnabled = false
        backgroundColor = .clear
        alpha = 0

        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 10)
        let tick: CGFloat = 6
        let midX = rect.midX
        let midY = rect.midY
        path.move(to: CGPoint(x: midX, y: rect.minY)); path.addLine(to: CGPoint(x: midX, y: rect.minY + tick))
        path.move(to: CGPoint(x: midX, y: rect.maxY)); path.addLine(to: CGPoint(x: midX, y: rect.maxY - tick))
        path.move(to: CGPoint(x: rect.minX, y: midY)); path.addLine(to: CGPoint(x: rect.minX + tick, y: midY))
        path.move(to: CGPoint(x: rect.maxX, y: midY)); path.addLine(to: CGPoint(x: rect.maxX - tick, y: midY))

        shapeLayer.path = path.cgPath
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = UIColor.systemYellow.cgColor
        shapeLayer.lineWidth = 1.6
        layer.addSublayer(shapeLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func animate(at point: CGPoint, locked: Bool) {
        layer.removeAllAnimations()
        center = point
        shapeLayer.strokeColor = (locked ? UIColor.systemOrange : UIColor.systemYellow).cgColor
        transform = CGAffineTransform(scaleX: 1.45, y: 1.45)
        alpha = 1.0

        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 0.72,
            initialSpringVelocity: 0.8,
            options: [.beginFromCurrentState]
        ) {
            self.transform = .identity
        }

        UIView.animate(withDuration: 0.35, delay: locked ? 1.4 : 0.9, options: [.beginFromCurrentState]) {
            self.alpha = locked ? 0.55 : 0.0
        }
    }
}

// MARK: - Apple Camera-Style Horizon Level Indicator

private final class HorizonLevelView: UIView {
    private let leftTick = UIView()
    private let rightTick = UIView()
    private let rotatingBar = UIView()
    private var wasLevel = false
    private let feedback = UISelectionFeedbackGenerator()

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 150, height: 24))
        isUserInteractionEnabled = false
        backgroundColor = .clear

        for v in [leftTick, rightTick, rotatingBar] {
            v.backgroundColor = UIColor.white.withAlphaComponent(0.75)
            v.layer.cornerRadius = 0.75
            addSubview(v)
        }
        leftTick.frame = CGRect(x: 0, y: 11.25, width: 18, height: 1.5)
        rightTick.frame = CGRect(x: 132, y: 11.25, width: 18, height: 1.5)
        rotatingBar.frame = CGRect(x: 26, y: 11.25, width: 98, height: 1.5)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(angleRadians: Double) {
        // Normalize angle relative to nearest 90-degree cardinal (portrait or landscape)
        let quarter = Double.pi / 2.0
        let nearestCardinal = (angleRadians / quarter).rounded() * quarter
        let delta = angleRadians - nearestCardinal
        let isLevelNow = abs(delta) < (1.2 * Double.pi / 180.0)

        if isLevelNow && !wasLevel {
            feedback.selectionChanged()
        }
        wasLevel = isLevelNow

        let color: UIColor = isLevelNow ? .systemYellow : UIColor.white.withAlphaComponent(0.8)
        leftTick.backgroundColor = color
        rightTick.backgroundColor = color
        rotatingBar.backgroundColor = color

        let displayAngle = isLevelNow ? 0 : CGFloat(delta)
        rotatingBar.transform = CGAffineTransform(rotationAngle: displayAngle)
    }
}

// MARK: - MinimalViewController (iPhone 15 Pro Cinema + iOS 26/27 Liquid Glass UI/UX)

/// Native iOS 26/27 Liquid Glass Pro Cinema Camera UI for WireCamSender.
/// Features Apple Log 10-bit, HLG HDR, 24 fps cinema cadence, 180-degree shutter lock,
/// iPhone 15 Pro 24/28/35/48mm optical focal lengths, A-B optical rack-focus puller,
/// 2.39:1 Cinema Scope matte guides, CoreMotion horizon level, and zero-overhead OLED Blackout.
public final class MinimalViewController: UIViewController {

    private enum ProTab: Int {
        case exposure = 0
        case focus = 1
        case whiteBalance = 2
    }

    private enum AspectGuideMode: String {
        case off
        case scope239
        case vertical916
    }

    private struct FocalPreset {
        let label: String
        let lens: LensChoice
        let zoom: Double
    }

    private let transport: USBTransportServer
    private let captureEngine: CameraCaptureEngine

    // Viewfinder, Grid, Scope Guides & Horizon Level
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let gridLayer = CAShapeLayer()
    private let scopeMaskLayer = CAShapeLayer()
    private let scopeBorderLayer = CAShapeLayer()
    private let focusReticle = FocusReticleView()
    private let horizonLevelView = HorizonLevelView()
    private let motionManager = CMMotionManager()

    private var isGridVisible: Bool = false
    private var isHorizonLevelVisible: Bool = false
    private var aspectGuideMode: AspectGuideMode = .off
    private var isFillPreview: Bool = false

    // Top Liquid Glass Bar
    private let topBarStack = UIStackView()
    private let statusPill = GlassPillView(cornerRadius: 19, interactive: true)
    private let statusDot = UIView()
    private let statusTitleLabel = UILabel()
    private let statusSubLabel = UILabel()
    private let statusChevron = UIImageView()

    private let formatPill = GlassPillView(cornerRadius: 19, interactive: true)
    private let formatMenuButton = UIButton(type: .system)

    private let healthPill = GlassPillView(cornerRadius: 19, interactive: false)
    private let thermalIcon = UIImageView()
    private let batteryIcon = UIImageView()
    private let batteryLabel = UILabel()

    // AE/AF Lock Pill
    private let lockBadge = GlassPillView(cornerRadius: 13, interactive: true)
    private let lockBadgeButton = UIButton(type: .system)

    // Expandable Telemetry Glass Card
    private let telemetryCard = GlassPillView(cornerRadius: 18, interactive: false)
    private let telemetryTextLabel = UILabel()
    private var isTelemetryExpanded: Bool = false

    // Expandable Pro Cinema Controls Drawer
    private let proDrawer = GlassPillView(cornerRadius: 22, interactive: false)
    private let proSegmentedControl = UISegmentedControl(items: ["Exposure", "Focus A/B", "WB"])
    private let proModeButton = UIButton(type: .system)
    private let shutter180Button = UIButton(type: .system)
    private let proPrimaryLabel = UILabel()
    private let proPrimarySlider = UISlider()
    private let proSecondaryLabel = UILabel()
    private let proSecondarySlider = UISlider()
    private let proSecondaryStack = UIStackView()
    private let rackFocusRow = UIStackView()
    private let focusSetAButton = UIButton(type: .system)
    private let focusSetBButton = UIButton(type: .system)
    private let focusPullButton = UIButton(type: .system)
    private var focusPointA: Float = 0.25
    private var focusPointB: Float = 0.85
    private var focusNextTargetIsB: Bool = true
    private var isProDrawerOpen: Bool = false
    private var activeProTab: ProTab = .exposure

    // iPhone 15 Pro Optical Focal-Length Wheel (0.5×, 24/28/35mm, 2×, 3×) + Flip
    private let lensRowStack = UIStackView()
    private let lensPill = GlassPillView(cornerRadius: 22, interactive: true)
    private let lensStack = UIStackView()
    private var lensWheelButtons: [UIButton] = []
    private var lensWheelChoices: [LensChoice] = []
    private let wideFocalCycle: [(label: String, zoom: Double)] = [
        ("1×", 1.0),
        ("28mm", 1.17),
        ("35mm", 1.46)
    ]
    private var wideFocalIndex: Int = 0
    private var pinchBaseZoom: Double = 1.0
    private let flipPill = GlassPillView(cornerRadius: 22, interactive: true)
    private let flipButton = UIButton(type: .system)
    private var lastBackLens: LensChoice = .wide

    // Bottom Liquid Glass Pro Dock
    private let bottomDock = GlassPillView(cornerRadius: 31, interactive: true)
    private let torchButton = UIButton(type: .system)
    private let micButton = UIButton(type: .system)
    private let blackoutButton = UIButton(type: .system)
    private let proToggleButton = UIButton(type: .system)
    private let moreMenuButton = UIButton(type: .system)

    // OLED Blackout Overlay
    private let blackoutHintLabel = UILabel()

    // Haptics
    private let selectionFeedback = UISelectionFeedbackGenerator()
    private let impactLight = UIImpactFeedbackGenerator(style: .light)
    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)

    // State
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
        stopHorizonMotion()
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
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black

        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true

        setupPreviewAndGuides()
        setupTopBar()
        setupLockBadge()
        setupTelemetryCard()
        setupBottomDock()
        setupLensWheel()
        setupProDrawer()
        setupBlackoutHint()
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
                    self.populateAvailableLensButtons()
                    self.rebuildFormatMenu()
                    self.rebuildMoreMenu()
                    self.refreshUI()
                case .failure(let error):
                    self.statusDot.backgroundColor = .systemRed
                    self.statusTitleLabel.text = "CAM ERR"
                    self.statusSubLabel.text = error.localizedDescription
                }
            }
        }

        startTelemetryTimer()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        horizonLevelView.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        updatePreviewOrientation()
        updateGridPath()
        updateAspectGuidePaths()
    }

    // MARK: - Viewfinder, Rule-of-Thirds Grid, 2.39:1 Cinema Scope & Horizon Level

    private func setupPreviewAndGuides() {
        let layer = AVCaptureVideoPreviewLayer(session: captureEngine.captureSession)
        layer.videoGravity = .resizeAspect
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        self.previewLayer = layer

        // Translucent Cinema Scope / 9:16 matte guide (preview only — never touches USB stream!)
        scopeMaskLayer.fillRule = .evenOdd
        scopeMaskLayer.fillColor = UIColor.black.withAlphaComponent(0.55).cgColor
        scopeMaskLayer.isHidden = true
        view.layer.addSublayer(scopeMaskLayer)

        scopeBorderLayer.fillColor = UIColor.clear.cgColor
        scopeBorderLayer.strokeColor = UIColor.white.withAlphaComponent(0.35).cgColor
        scopeBorderLayer.lineWidth = 0.75
        scopeBorderLayer.isHidden = true
        view.layer.addSublayer(scopeBorderLayer)

        gridLayer.strokeColor = UIColor.white.withAlphaComponent(0.28).cgColor
        gridLayer.lineWidth = 0.6
        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.isHidden = true
        view.layer.addSublayer(gridLayer)

        horizonLevelView.isHidden = true
        view.addSubview(horizonLevelView)
        view.addSubview(focusReticle)
    }

    private func updateGridPath() {
        guard !gridLayer.isHidden else { return }
        let rect = view.bounds
        let path = UIBezierPath()
        for i in 1...2 {
            let x = rect.width * CGFloat(i) / 3.0
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: rect.height))

            let y = rect.height * CGFloat(i) / 3.0
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: rect.width, y: y))
        }
        gridLayer.frame = rect
        gridLayer.path = path.cgPath
    }

    private func updateAspectGuidePaths() {
        guard aspectGuideMode != .off, !isBlackoutActive else {
            scopeMaskLayer.isHidden = true
            scopeBorderLayer.isHidden = true
            return
        }
        let rect = view.bounds
        guard rect.width > 0, rect.height > 0 else { return }

        let targetRatio: CGFloat = (aspectGuideMode == .scope239) ? 2.39 : (9.0 / 16.0)
        let cutout: CGRect
        if rect.width / rect.height > targetRatio {
            let w = rect.height * targetRatio
            cutout = CGRect(x: (rect.width - w) / 2.0, y: 0, width: w, height: rect.height)
        } else {
            let h = rect.width / targetRatio
            cutout = CGRect(x: 0, y: (rect.height - h) / 2.0, width: rect.width, height: h)
        }

        let outer = UIBezierPath(rect: rect)
        outer.append(UIBezierPath(rect: cutout))
        scopeMaskLayer.frame = rect
        scopeMaskLayer.path = outer.cgPath
        scopeMaskLayer.isHidden = false

        scopeBorderLayer.frame = rect
        scopeBorderLayer.path = UIBezierPath(rect: cutout).cgPath
        scopeBorderLayer.isHidden = false
    }

    private func startHorizonMotionIfNeeded() {
        guard isHorizonLevelVisible, !isBlackoutActive, motionManager.isDeviceMotionAvailable else {
            stopHorizonMotion()
            return
        }
        horizonLevelView.isHidden = false
        guard !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 20.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let gravity = motion?.gravity else { return }
            let angle = atan2(gravity.x, -gravity.y)
            self.horizonLevelView.update(angleRadians: angle)
        }
    }

    private func stopHorizonMotion() {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        horizonLevelView.isHidden = true
    }

    // MARK: - Top Liquid Glass Status Bar

    private func setupTopBar() {
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.backgroundColor = .systemYellow
        statusDot.layer.cornerRadius = 4

        statusTitleLabel.font = .systemFont(ofSize: 12, weight: .bold)
        statusTitleLabel.textColor = .white
        statusTitleLabel.text = "USB"

        statusSubLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statusSubLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        statusSubLabel.text = ":\(transport.port)"

        statusChevron.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        statusChevron.tintColor = UIColor.white.withAlphaComponent(0.7)

        let statusTextStack = UIStackView(arrangedSubviews: [statusTitleLabel, statusSubLabel])
        statusTextStack.axis = .horizontal
        statusTextStack.spacing = 4
        statusTextStack.alignment = .center

        let statusInner = UIStackView(arrangedSubviews: [statusDot, statusTextStack, statusChevron])
        statusInner.axis = .horizontal
        statusInner.spacing = 6
        statusInner.alignment = .center
        statusInner.translatesAutoresizingMaskIntoConstraints = false
        statusPill.contentView.addSubview(statusInner)

        statusPill.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTapStatusPill)))

        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),
            statusPill.heightAnchor.constraint(equalToConstant: 38),
            statusInner.leadingAnchor.constraint(equalTo: statusPill.contentView.leadingAnchor, constant: 11),
            statusInner.trailingAnchor.constraint(equalTo: statusPill.contentView.trailingAnchor, constant: -10),
            statusInner.centerYAnchor.constraint(equalTo: statusPill.contentView.centerYAnchor)
        ])

        var fmtConfig = UIButton.Configuration.plain()
        fmtConfig.baseForegroundColor = .white
        fmtConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 11, bottom: 0, trailing: 11)
        formatMenuButton.configuration = fmtConfig
        formatMenuButton.showsMenuAsPrimaryAction = true
        formatMenuButton.translatesAutoresizingMaskIntoConstraints = false
        formatPill.contentView.addSubview(formatMenuButton)

        NSLayoutConstraint.activate([
            formatPill.heightAnchor.constraint(equalToConstant: 38),
            formatMenuButton.topAnchor.constraint(equalTo: formatPill.contentView.topAnchor),
            formatMenuButton.bottomAnchor.constraint(equalTo: formatPill.contentView.bottomAnchor),
            formatMenuButton.leadingAnchor.constraint(equalTo: formatPill.contentView.leadingAnchor),
            formatMenuButton.trailingAnchor.constraint(equalTo: formatPill.contentView.trailingAnchor)
        ])

        let symCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        thermalIcon.image = UIImage(systemName: "thermometer.medium", withConfiguration: symCfg)
        thermalIcon.tintColor = .systemGreen

        batteryIcon.image = UIImage(systemName: "battery.100percent", withConfiguration: symCfg)
        batteryIcon.tintColor = .white

        batteryLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        batteryLabel.textColor = .white
        batteryLabel.text = "--%"

        let healthInner = UIStackView(arrangedSubviews: [thermalIcon, batteryIcon, batteryLabel])
        healthInner.axis = .horizontal
        healthInner.spacing = 4
        healthInner.alignment = .center
        healthInner.translatesAutoresizingMaskIntoConstraints = false
        healthPill.contentView.addSubview(healthInner)

        NSLayoutConstraint.activate([
            healthPill.heightAnchor.constraint(equalToConstant: 38),
            healthInner.leadingAnchor.constraint(equalTo: healthPill.contentView.leadingAnchor, constant: 9),
            healthInner.trailingAnchor.constraint(equalTo: healthPill.contentView.trailingAnchor, constant: -9),
            healthInner.centerYAnchor.constraint(equalTo: healthPill.contentView.centerYAnchor)
        ])

        let rightGroup = UIStackView(arrangedSubviews: [formatPill, healthPill])
        rightGroup.axis = .horizontal
        rightGroup.spacing = 7
        rightGroup.alignment = .center

        topBarStack.axis = .horizontal
        topBarStack.distribution = .equalSpacing
        topBarStack.alignment = .center
        topBarStack.translatesAutoresizingMaskIntoConstraints = false
        topBarStack.addArrangedSubview(statusPill)
        topBarStack.addArrangedSubview(rightGroup)
        view.addSubview(topBarStack)

        NSLayoutConstraint.activate([
            topBarStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topBarStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            topBarStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12)
        ])

        rebuildFormatMenu()
    }

    // MARK: - AE/AF Lock / 180° Shutter Badge

    private func setupLockBadge() {
        var cfg = UIButton.Configuration.plain()
        cfg.baseForegroundColor = .systemYellow
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        lockBadgeButton.configuration = cfg
        lockBadgeButton.addTarget(self, action: #selector(didTapUnlockAEAF), for: .touchUpInside)
        lockBadgeButton.translatesAutoresizingMaskIntoConstraints = false

        lockBadge.isHidden = true
        lockBadge.contentView.addSubview(lockBadgeButton)
        view.addSubview(lockBadge)

        NSLayoutConstraint.activate([
            lockBadge.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lockBadge.topAnchor.constraint(equalTo: topBarStack.bottomAnchor, constant: 10),
            lockBadgeButton.topAnchor.constraint(equalTo: lockBadge.contentView.topAnchor),
            lockBadgeButton.bottomAnchor.constraint(equalTo: lockBadge.contentView.bottomAnchor),
            lockBadgeButton.leadingAnchor.constraint(equalTo: lockBadge.contentView.leadingAnchor),
            lockBadgeButton.trailingAnchor.constraint(equalTo: lockBadge.contentView.trailingAnchor)
        ])
    }

    // MARK: - Expandable Telemetry Glass Card

    private func setupTelemetryCard() {
        telemetryCard.isHidden = true
        telemetryCard.alpha = 0
        view.addSubview(telemetryCard)

        telemetryTextLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .medium)
        telemetryTextLabel.textColor = UIColor.white.withAlphaComponent(0.92)
        telemetryTextLabel.numberOfLines = 0
        telemetryTextLabel.translatesAutoresizingMaskIntoConstraints = false
        telemetryCard.contentView.addSubview(telemetryTextLabel)

        NSLayoutConstraint.activate([
            telemetryCard.topAnchor.constraint(equalTo: topBarStack.bottomAnchor, constant: 10),
            telemetryCard.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            telemetryCard.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),

            telemetryTextLabel.topAnchor.constraint(equalTo: telemetryCard.contentView.topAnchor, constant: 12),
            telemetryTextLabel.bottomAnchor.constraint(equalTo: telemetryCard.contentView.bottomAnchor, constant: -12),
            telemetryTextLabel.leadingAnchor.constraint(equalTo: telemetryCard.contentView.leadingAnchor, constant: 14),
            telemetryTextLabel.trailingAnchor.constraint(equalTo: telemetryCard.contentView.trailingAnchor, constant: -14)
        ])
    }

    // MARK: - Bottom Liquid Glass Pro Dock

    private func setupBottomDock() {
        view.addSubview(bottomDock)

        configureDockIconButton(torchButton, symbol: "flashlight.off.fill", tint: .white)
        torchButton.addTarget(self, action: #selector(didTapTorchToggle), for: .touchUpInside)

        configureDockIconButton(micButton, symbol: "mic.fill", tint: .systemTeal)
        micButton.addTarget(self, action: #selector(didTapMicToggle), for: .touchUpInside)

        var blackoutCfg = UIButton.Configuration.filled()
        blackoutCfg.image = UIImage(
            systemName: "moon.stars.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        )
        blackoutCfg.title = "Blackout"
        blackoutCfg.imagePadding = 6
        blackoutCfg.baseForegroundColor = .black
        blackoutCfg.baseBackgroundColor = .white
        blackoutCfg.cornerStyle = .capsule
        blackoutCfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        blackoutCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13.5, weight: .bold)
            return out
        }
        blackoutButton.configuration = blackoutCfg
        blackoutButton.addTarget(self, action: #selector(didTapBlackoutButton), for: .touchUpInside)

        configureDockIconButton(proToggleButton, symbol: "slider.horizontal.3", tint: .white)
        proToggleButton.addTarget(self, action: #selector(didTapProDrawerToggle), for: .touchUpInside)

        configureDockIconButton(moreMenuButton, symbol: "ellipsis", tint: .white)
        moreMenuButton.showsMenuAsPrimaryAction = true

        let dockStack = UIStackView(arrangedSubviews: [
            torchButton,
            micButton,
            blackoutButton,
            proToggleButton,
            moreMenuButton
        ])
        dockStack.axis = .horizontal
        dockStack.spacing = 10
        dockStack.alignment = .center
        dockStack.distribution = .equalSpacing
        dockStack.translatesAutoresizingMaskIntoConstraints = false
        bottomDock.contentView.addSubview(dockStack)

        NSLayoutConstraint.activate([
            bottomDock.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomDock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            bottomDock.heightAnchor.constraint(equalToConstant: 62),
            bottomDock.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            bottomDock.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),

            dockStack.leadingAnchor.constraint(equalTo: bottomDock.contentView.leadingAnchor, constant: 14),
            dockStack.trailingAnchor.constraint(equalTo: bottomDock.contentView.trailingAnchor, constant: -14),
            dockStack.centerYAnchor.constraint(equalTo: bottomDock.contentView.centerYAnchor)
        ])

        rebuildMoreMenu()
    }

    private func configureDockIconButton(_ button: UIButton, symbol: String, tint: UIColor, highlightedBg: UIColor? = nil) {
        var cfg = UIButton.Configuration.filled()
        cfg.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        cfg.baseForegroundColor = tint
        cfg.baseBackgroundColor = highlightedBg ?? UIColor.white.withAlphaComponent(0.10)
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        button.configuration = cfg
    }

    // MARK: - iPhone 15 Pro Optical Focal-Length Wheel (0.5×, 24/28/35mm, 2×, 3×) & Flip

    private func setupLensWheel() {
        lensStack.axis = .horizontal
        lensStack.spacing = 4
        lensStack.alignment = .center
        lensStack.translatesAutoresizingMaskIntoConstraints = false
        lensPill.contentView.addSubview(lensStack)

        var flipCfg = UIButton.Configuration.plain()
        flipCfg.image = UIImage(
            systemName: "arrow.triangle.2.circlepath.camera.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        flipCfg.baseForegroundColor = .white
        flipButton.configuration = flipCfg
        flipButton.addTarget(self, action: #selector(didTapFlipCamera), for: .touchUpInside)
        flipButton.translatesAutoresizingMaskIntoConstraints = false
        flipPill.contentView.addSubview(flipButton)

        lensRowStack.axis = .horizontal
        lensRowStack.spacing = 10
        lensRowStack.alignment = .center
        lensRowStack.translatesAutoresizingMaskIntoConstraints = false
        lensRowStack.addArrangedSubview(lensPill)
        lensRowStack.addArrangedSubview(flipPill)
        view.addSubview(lensRowStack)

        NSLayoutConstraint.activate([
            lensPill.heightAnchor.constraint(equalToConstant: 44),
            lensStack.leadingAnchor.constraint(equalTo: lensPill.contentView.leadingAnchor, constant: 6),
            lensStack.trailingAnchor.constraint(equalTo: lensPill.contentView.trailingAnchor, constant: -6),
            lensStack.centerYAnchor.constraint(equalTo: lensPill.contentView.centerYAnchor),

            flipPill.widthAnchor.constraint(equalToConstant: 44),
            flipPill.heightAnchor.constraint(equalToConstant: 44),
            flipButton.topAnchor.constraint(equalTo: flipPill.contentView.topAnchor),
            flipButton.bottomAnchor.constraint(equalTo: flipPill.contentView.bottomAnchor),
            flipButton.leadingAnchor.constraint(equalTo: flipPill.contentView.leadingAnchor),
            flipButton.trailingAnchor.constraint(equalTo: flipPill.contentView.trailingAnchor),

            lensRowStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lensRowStack.bottomAnchor.constraint(equalTo: bottomDock.topAnchor, constant: -14)
        ])

        populateAvailableLensButtons()
    }

    /// Populates iPhone 15 Pro-style focal stops: 0.5× (Ultra-Wide), 1× (cycles 24/28/35mm), 2× (48mm Wide crop), 3× (Telephoto).
    private func populateAvailableLensButtons() {
        for subview in lensStack.arrangedSubviews {
            lensStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        lensWheelButtons.removeAll()
        lensWheelChoices.removeAll()

        let available = Set(captureEngine.collectCapabilities().availableLenses.map(\.lens))

        var stops: [(tag: Int, lens: LensChoice, title: String)] = []
        if available.contains(.ultraWide) {
            stops.append((0, .ultraWide, "0.5"))
        }
        stops.append((1, .wide, "1×"))     // Tap again when active to cycle 24mm -> 28mm -> 35mm!
        stops.append((2, .wide, "2×"))     // 48mm optical-quality sensor crop on Wide lens
        if available.contains(.telephoto) {
            stops.append((3, .telephoto, "3×"))
        }

        for stop in stops {
            let btn = UIButton(type: .system)
            btn.tag = stop.tag
            btn.addTarget(self, action: #selector(didTapFocalStop(_:)), for: .touchUpInside)
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
                btn.heightAnchor.constraint(equalToConstant: 34)
            ])
            styleLensButton(btn, title: stop.title, active: false)
            lensStack.addArrangedSubview(btn)
            lensWheelButtons.append(btn)
            lensWheelChoices.append(stop.lens)
        }
    }

    private func styleLensButton(_ button: UIButton, title: String, active: Bool) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.baseForegroundColor = active ? .systemYellow : UIColor.white.withAlphaComponent(0.85)
        cfg.baseBackgroundColor = active ? UIColor.white.withAlphaComponent(0.20) : .clear
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedDigitSystemFont(ofSize: active ? 12.5 : 11.5, weight: active ? .bold : .semibold)
            return out
        }
        button.configuration = cfg
    }

    // MARK: - Expandable Pro Cinema Controls Drawer (Exposure/180° + Optical A/B Rack Focus + WB)

    private func setupProDrawer() {
        proDrawer.isHidden = true
        proDrawer.alpha = 0
        view.addSubview(proDrawer)

        proSegmentedControl.selectedSegmentIndex = 0
        proSegmentedControl.selectedSegmentTintColor = UIColor.white.withAlphaComponent(0.22)
        proSegmentedControl.setTitleTextAttributes([.foregroundColor: UIColor.white.withAlphaComponent(0.75), .font: UIFont.systemFont(ofSize: 11.5, weight: .semibold)], for: .normal)
        proSegmentedControl.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 11.5, weight: .bold)], for: .selected)
        proSegmentedControl.addTarget(self, action: #selector(didChangeProTab), for: .valueChanged)

        styleMiniCapsule(proModeButton, title: "AUTO", active: false)
        proModeButton.addTarget(self, action: #selector(didTapProAutoLockToggle), for: .touchUpInside)

        styleMiniCapsule(shutter180Button, title: "180°", active: false)
        shutter180Button.addTarget(self, action: #selector(didTapShutter180Toggle), for: .touchUpInside)

        let headerRow = UIStackView(arrangedSubviews: [proSegmentedControl, shutter180Button, proModeButton])
        headerRow.axis = .horizontal
        headerRow.spacing = 6
        headerRow.alignment = .center

        proPrimaryLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        proPrimaryLabel.textColor = .white
        proPrimarySlider.minimumTrackTintColor = .systemYellow
        proPrimarySlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.22)
        proPrimarySlider.addTarget(self, action: #selector(didSlidePrimaryProControl), for: .valueChanged)

        proSecondaryLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        proSecondaryLabel.textColor = .white
        proSecondarySlider.minimumTrackTintColor = .systemTeal
        proSecondarySlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.22)
        proSecondarySlider.addTarget(self, action: #selector(didSlideSecondaryProControl), for: .valueChanged)

        proSecondaryStack.axis = .vertical
        proSecondaryStack.spacing = 2
        proSecondaryStack.addArrangedSubview(proSecondaryLabel)
        proSecondaryStack.addArrangedSubview(proSecondarySlider)

        // Optical Cinema Rack-Focus A <-> B Row
        styleMiniCapsule(focusSetAButton, title: "Set A", active: false)
        focusSetAButton.addTarget(self, action: #selector(didTapSetFocusA), for: .touchUpInside)

        styleMiniCapsule(focusSetBButton, title: "Set B", active: false)
        focusSetBButton.addTarget(self, action: #selector(didTapSetFocusB), for: .touchUpInside)

        styleMiniCapsule(focusPullButton, title: "Pull A → B", active: true)
        focusPullButton.addTarget(self, action: #selector(didTapRackFocusPull), for: .touchUpInside)

        rackFocusRow.axis = .horizontal
        rackFocusRow.spacing = 8
        rackFocusRow.distribution = .fillEqually
        rackFocusRow.addArrangedSubview(focusSetAButton)
        rackFocusRow.addArrangedSubview(focusSetBButton)
        rackFocusRow.addArrangedSubview(focusPullButton)
        rackFocusRow.isHidden = true

        let mainStack = UIStackView(arrangedSubviews: [headerRow, proPrimaryLabel, proPrimarySlider, proSecondaryStack, rackFocusRow])
        mainStack.axis = .vertical
        mainStack.spacing = 8
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        proDrawer.contentView.addSubview(mainStack)

        NSLayoutConstraint.activate([
            proDrawer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            proDrawer.bottomAnchor.constraint(equalTo: lensRowStack.topAnchor, constant: -12),
            proDrawer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            proDrawer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),

            mainStack.topAnchor.constraint(equalTo: proDrawer.contentView.topAnchor, constant: 12),
            mainStack.bottomAnchor.constraint(equalTo: proDrawer.contentView.bottomAnchor, constant: -12),
            mainStack.leadingAnchor.constraint(equalTo: proDrawer.contentView.leadingAnchor, constant: 14),
            mainStack.trailingAnchor.constraint(equalTo: proDrawer.contentView.trailingAnchor, constant: -14)
        ])

        syncProDrawerControls()
    }

    private func styleMiniCapsule(_ button: UIButton, title: String, active: Bool) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.baseForegroundColor = active ? .black : .white
        cfg.baseBackgroundColor = active ? .systemYellow : UIColor.white.withAlphaComponent(0.16)
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedSystemFont(ofSize: 11, weight: .bold)
            return out
        }
        button.configuration = cfg
    }

    private func setupBlackoutHint() {
        blackoutHintLabel.translatesAutoresizingMaskIntoConstraints = false
        blackoutHintLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        blackoutHintLabel.textColor = UIColor.white.withAlphaComponent(0.38)
        blackoutHintLabel.textAlignment = .center
        blackoutHintLabel.alpha = 0
        view.addSubview(blackoutHintLabel)

        NSLayoutConstraint.activate([
            blackoutHintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            blackoutHintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24)
        ])
    }

    // MARK: - Gestures (Tap-to-Focus, Long-Press AE/AF Lock, Pinch-to-Zoom, Blackout Wake)

    private func setupGestures() {
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleViewfinderTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.delegate = self

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleViewfinderLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.delegate = self

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinchZoom(_:)))
        pinch.delegate = self

        singleTap.require(toFail: doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(pinch)
    }

    @objc private func handleViewfinderTap(_ gesture: UITapGestureRecognizer) {
        if isBlackoutActive {
            let t = buildTelemetry()
            let batt = t.batteryLevel >= 0 ? "\(Int((t.batteryLevel * 100).rounded()))%" : "--%"
            let link = transport.isClientConnected ? "USB LIVE" : "USB READY"
            blackoutHintLabel.text = "\(link) · \(t.height)p\(t.fps) · \(batt) · Double-tap to wake"
            blackoutHintLabel.layer.removeAllAnimations()
            blackoutHintLabel.alpha = 1.0
            UIView.animate(withDuration: 1.4, delay: 1.2, options: [.allowUserInteraction]) {
                self.blackoutHintLabel.alpha = 0.0
            }
            return
        }

        guard let previewLayer else { return }
        let pt = gesture.location(in: view)
        let devicePt = previewLayer.captureDevicePointConverted(fromLayerPoint: pt)
        impactLight.impactOccurred()
        focusReticle.animate(at: pt, locked: false)
        captureEngine.setFocusAndExposurePoint(devicePt, lock: false) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshUI() }
        }
    }

    @objc private func handleViewfinderLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard !isBlackoutActive, gesture.state == .began, let previewLayer else { return }
        let pt = gesture.location(in: view)
        let devicePt = previewLayer.captureDevicePointConverted(fromLayerPoint: pt)
        impactMedium.impactOccurred()
        focusReticle.animate(at: pt, locked: true)
        captureEngine.setFocusAndExposurePoint(devicePt, lock: true) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshUI() }
        }
    }

    @objc private func handlePinchZoom(_ gesture: UIPinchGestureRecognizer) {
        guard !isBlackoutActive else { return }
        switch gesture.state {
        case .began:
            pinchBaseZoom = captureEngine.currentConfigSnapshot().zoomFactor
        case .changed:
            let nextZoom = max(1.0, min(8.0, pinchBaseZoom * Double(gesture.scale)))
            captureEngine.setZoomFactor(nextZoom, smooth: false)
        default:
            break
        }
    }

    @objc private func handleDoubleTap() {
        if isBlackoutActive {
            impactMedium.impactOccurred()
            setBlackoutMode(false)
        }
    }

    // MARK: - Native iOS Pull-Down Menus (Cinema Format / Apple Log / Stabilization / Scope)

    private func rebuildFormatMenu() {
        let cfg = captureEngine.currentConfigSnapshot()
        let logSupported = captureEngine.activeLensSupportsAppleLog()
        let hlgSupported = captureEngine.activeLensSupportsHLG()

        let presets: [(String, Int, Int, Int, Double)] = [
            ("4K · 24 fps (Cinema)", 3840, 2160, 24, 65.0),
            ("4K · 30 fps", 3840, 2160, 30, 70.0),
            ("4K · 60 fps", 3840, 2160, 60, 90.0),
            ("1080p · 24 fps (Cinema)", 1920, 1080, 24, 30.0),
            ("1080p · 60 fps", 1920, 1080, 60, 35.0),
            ("720p · 60 fps", 1280, 720, 60, 20.0)
        ]

        let presetActions = presets.map { (title, w, h, fps, mbps) in
            UIAction(
                title: title,
                state: (cfg.width == w && cfg.height == h && cfg.fps == fps) ? .on : .off
            ) { [weak self] _ in
                self?.selectionFeedback.selectionChanged()
                self?.captureEngine.applyVideoConfig(
                    VideoConfigPayload(width: w, height: h, fps: fps, bitrateMbps: mbps)
                ) { _ in
                    DispatchQueue.main.async {
                        self?.rebuildFormatMenu()
                        self?.syncProDrawerControls()
                        self?.refreshUI()
                    }
                }
            }
        }

        let colorActions: [UIAction] = [
            UIAction(
                title: logSupported ? "Apple Log (10-bit Pro)" : "Apple Log (iPhone 15 Pro+ Only)",
                attributes: logSupported ? [] : [.disabled],
                state: cfg.colorProfile == .appleLog ? .on : .off
            ) { [weak self] _ in
                self?.selectionFeedback.selectionChanged()
                self?.captureEngine.applyVideoConfig(
                    VideoConfigPayload(encoding: .hevc, colorProfile: .appleLog)
                ) { _ in
                    DispatchQueue.main.async { self?.rebuildFormatMenu(); self?.refreshUI() }
                }
            },
            UIAction(
                title: "HLG HDR (10-bit BT.2020)",
                attributes: hlgSupported ? [] : [.disabled],
                state: cfg.colorProfile == .hlgHDR ? .on : .off
            ) { [weak self] _ in
                self?.selectionFeedback.selectionChanged()
                self?.captureEngine.applyVideoConfig(
                    VideoConfigPayload(encoding: .hevc, colorProfile: .hlgHDR)
                ) { _ in
                    DispatchQueue.main.async { self?.rebuildFormatMenu(); self?.refreshUI() }
                }
            },
            UIAction(
                title: "P3 Wide Color",
                state: cfg.colorProfile == .p3Wide ? .on : .off
            ) { [weak self] _ in
                self?.selectionFeedback.selectionChanged()
                self?.captureEngine.applyVideoConfig(VideoConfigPayload(colorProfile: .p3Wide)) { _ in
                    DispatchQueue.main.async { self?.rebuildFormatMenu(); self?.refreshUI() }
                }
            },
            UIAction(
                title: "Rec.709 (Standard SDR)",
                state: cfg.colorProfile == .sdrRec709 ? .on : .off
            ) { [weak self] _ in
                self?.selectionFeedback.selectionChanged()
                self?.captureEngine.applyVideoConfig(VideoConfigPayload(colorProfile: .sdrRec709)) { _ in
                    DispatchQueue.main.async { self?.rebuildFormatMenu(); self?.refreshUI() }
                }
            }
        ]

        let encodings: [(String, VideoEncodingMode)] = [
            ("HEVC / H.265 (10-bit / Low Heat)", .hevc),
            ("H.264 (Zero B-Frame · USB 2.0)", .h264),
            ("Raw NV12 (USB-C 3.0)", .rawNV12),
            ("Raw BGRA (USB-C 3.0)", .rawBGRA)
        ]

        let encodingActions = encodings.map { (title, mode) in
            UIAction(title: title, state: cfg.encoding == mode ? .on : .off) { [weak self] _ in
                self?.selectionFeedback.selectionChanged()
                self?.captureEngine.applyVideoConfig(VideoConfigPayload(encoding: mode)) { _ in
                    DispatchQueue.main.async {
                        self?.rebuildFormatMenu()
                        self?.refreshUI()
                    }
                }
            }
        }

        let gopActions: [UIAction] = [
            UIAction(title: "Intra-Only All-I (GOP 1)", state: cfg.gopFrames == 1 ? .on : .off) { [weak self] _ in
                self?.captureEngine.applyVideoConfig(VideoConfigPayload(gopFrames: 1)) { _ in
                    DispatchQueue.main.async { self?.rebuildFormatMenu(); self?.refreshUI() }
                }
            },
            UIAction(title: "Low-Latency IPPP (GOP 30)", state: cfg.gopFrames == 30 ? .on : .off) { [weak self] _ in
                self?.captureEngine.applyVideoConfig(VideoConfigPayload(gopFrames: 30)) { _ in
                    DispatchQueue.main.async { self?.rebuildFormatMenu(); self?.refreshUI() }
                }
            }
        ]

        formatMenuButton.menu = UIMenu(title: "Pro Cinema Format", children: [
            UIMenu(title: "Resolution & Cinema FPS", options: .displayInline, children: presetActions),
            UIMenu(title: "Color Space Profile", options: .displayInline, children: colorActions),
            UIMenu(title: "Codec / USB Transport", options: .displayInline, children: encodingActions),
            UIMenu(title: "Latency Profile", options: .displayInline, children: gopActions)
        ])
    }

    private func rebuildMoreMenu() {
        let cfg = captureEngine.currentConfigSnapshot()

        let stabOptions: [(String, StabilizationChoice)] = [
            ("Off (0-Frame Latency)", .off),
            ("Standard", .standard),
            ("Cinematic", .cinematic),
            ("Cinematic Extended", .cinematicExtended),
            ("Action Enhanced", .action)
        ]
        let stabMenu = UIMenu(
            title: "Stabilization",
            image: UIImage(systemName: "gyroscope"),
            children: stabOptions.map { (title, mode) in
                UIAction(title: title, state: cfg.stabilization == mode ? .on : .off) { [weak self] _ in
                    self?.selectionFeedback.selectionChanged()
                    self?.captureEngine.applyVideoConfig(VideoConfigPayload(stabilization: mode)) { _ in
                        DispatchQueue.main.async { self?.rebuildMoreMenu(); self?.refreshUI() }
                    }
                }
            }
        )

        let guideOptions: [(String, AspectGuideMode)] = [
            ("Off (Full 16:9)", .off),
            ("2.39:1 Cinema Scope", .scope239),
            ("9:16 Vertical Safe", .vertical916)
        ]
        let guideMenu = UIMenu(
            title: "Cinema Framing Guides",
            image: UIImage(systemName: "aspectratio"),
            children: guideOptions.map { (title, mode) in
                UIAction(title: title, state: aspectGuideMode == mode ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    self.selectionFeedback.selectionChanged()
                    self.aspectGuideMode = mode
                    self.updateAspectGuidePaths()
                    self.rebuildMoreMenu()
                }
            }
        )

        let gridAction = UIAction(
            title: isGridVisible ? "Rule-of-Thirds Grid: ON" : "Rule-of-Thirds Grid: OFF",
            image: UIImage(systemName: "grid")
        ) { [weak self] _ in
            guard let self else { return }
            self.selectionFeedback.selectionChanged()
            self.isGridVisible.toggle()
            self.gridLayer.isHidden = !self.isGridVisible
            self.updateGridPath()
            self.rebuildMoreMenu()
        }

        let levelAction = UIAction(
            title: isHorizonLevelVisible ? "Horizon Level: ON" : "Horizon Level: OFF",
            image: UIImage(systemName: "level")
        ) { [weak self] _ in
            guard let self else { return }
            self.selectionFeedback.selectionChanged()
            self.isHorizonLevelVisible.toggle()
            self.startHorizonMotionIfNeeded()
            self.rebuildMoreMenu()
        }

        let previewScaleAction = UIAction(
            title: isFillPreview ? "Preview: Fit Full Frame" : "Preview: Fill Screen",
            image: UIImage(systemName: isFillPreview ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        ) { [weak self] _ in
            guard let self else { return }
            self.selectionFeedback.selectionChanged()
            self.isFillPreview.toggle()
            self.previewLayer?.videoGravity = self.isFillPreview ? .resizeAspectFill : .resizeAspect
            self.rebuildMoreMenu()
        }

        let idrAction = UIAction(
            title: "Send Keyframe (IDR)",
            image: UIImage(systemName: "bolt.horizontal.circle")
        ) { [weak self] _ in
            self?.impactLight.impactOccurred()
            self?.captureEngine.requestKeyframe(discontinuity: false)
        }

        moreMenuButton.menu = UIMenu(title: "Cinema Tools", children: [
            stabMenu,
            guideMenu,
            gridAction,
            levelAction,
            previewScaleAction,
            idrAction
        ])
    }

    // MARK: - Actions

    @objc private func didTapStatusPill() {
        impactLight.impactOccurred()
        isTelemetryExpanded.toggle()

        if isTelemetryExpanded {
            telemetryCard.isHidden = false
            telemetryCard.transform = CGAffineTransform(translationX: 0, y: -8)
        }

        UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.5) {
            self.telemetryCard.alpha = self.isTelemetryExpanded ? 1.0 : 0.0
            self.telemetryCard.transform = self.isTelemetryExpanded ? .identity : CGAffineTransform(translationX: 0, y: -8)
            self.statusChevron.transform = self.isTelemetryExpanded ? CGAffineTransform(rotationAngle: .pi) : .identity
        } completion: { _ in
            if !self.isTelemetryExpanded {
                self.telemetryCard.isHidden = true
            }
        }
        refreshUI()
    }

    @objc private func didTapUnlockAEAF() {
        impactLight.impactOccurred()
        captureEngine.applyVideoConfig(VideoConfigPayload(shutterAngle180: false)) { _ in }
        captureEngine.applyExposure(ExposurePayload(mode: .auto, iso: nil, shutterDurationSec: nil, exposureBias: 0)) { _ in }
        captureEngine.applyFocus(FocusPayload(mode: .auto, lensPosition: nil)) { _ in
            DispatchQueue.main.async {
                self.syncProDrawerControls()
                self.refreshUI()
            }
        }
    }

    /// iPhone 15 Pro focal stop selector:
    /// tag 0 = 0.5x Ultra-Wide, tag 1 = 1x Wide (cycles 24mm/28mm/35mm when tapped repeatedly!), tag 2 = 2x (48mm crop), tag 3 = 3x Telephoto.
    @objc private func didTapFocalStop(_ sender: UIButton) {
        selectionFeedback.selectionChanged()
        let current = captureEngine.currentConfigSnapshot()

        switch sender.tag {
        case 0:
            lastBackLens = .ultraWide
            captureEngine.applyVideoConfig(VideoConfigPayload(lens: .ultraWide, zoomFactor: 1.0)) { [weak self] _ in
                DispatchQueue.main.async { self?.syncProDrawerControls(); self?.rebuildFormatMenu(); self?.refreshUI() }
            }
        case 1:
            lastBackLens = .wide
            if current.lens == .wide && current.zoomFactor < 1.85 {
                wideFocalIndex = (wideFocalIndex + 1) % wideFocalCycle.count
            } else {
                wideFocalIndex = 0
            }
            let targetZoom = wideFocalCycle[wideFocalIndex].zoom
            captureEngine.applyVideoConfig(VideoConfigPayload(lens: .wide, zoomFactor: targetZoom)) { [weak self] _ in
                DispatchQueue.main.async { self?.syncProDrawerControls(); self?.rebuildFormatMenu(); self?.refreshUI() }
            }
        case 2:
            lastBackLens = .wide
            wideFocalIndex = 0
            captureEngine.applyVideoConfig(VideoConfigPayload(lens: .wide, zoomFactor: 2.0)) { [weak self] _ in
                DispatchQueue.main.async { self?.syncProDrawerControls(); self?.rebuildFormatMenu(); self?.refreshUI() }
            }
        case 3:
            lastBackLens = .telephoto
            captureEngine.applyVideoConfig(VideoConfigPayload(lens: .telephoto, zoomFactor: 1.0)) { [weak self] _ in
                DispatchQueue.main.async { self?.syncProDrawerControls(); self?.rebuildFormatMenu(); self?.refreshUI() }
            }
        default:
            break
        }
    }

    @objc private func didTapFlipCamera() {
        impactLight.impactOccurred()
        let current = captureEngine.currentConfigSnapshot().lens
        let nextLens: LensChoice = (current == .front) ? lastBackLens : .front
        captureEngine.applyVideoConfig(VideoConfigPayload(lens: nextLens, zoomFactor: 1.0)) { [weak self] _ in
            DispatchQueue.main.async {
                self?.syncProDrawerControls()
                self?.rebuildFormatMenu()
                self?.refreshUI()
            }
        }
    }

    @objc private func didTapTorchToggle() {
        impactLight.impactOccurred()
        let readout = captureEngine.snapshotSensorReadout()
        captureEngine.applyTorch(TorchPayload(enabled: !readout.torchActive, level: 0.5)) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshUI() }
        }
    }

    @objc private func didTapMicToggle() {
        impactLight.impactOccurred()
        let cfg = captureEngine.currentConfigSnapshot()
        captureEngine.applyAudioConfig(AudioConfigPayload(enabled: !cfg.audioEnabled, sampleRate: nil, channels: nil)) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshUI() }
        }
    }

    @objc private func didTapProDrawerToggle() {
        impactLight.impactOccurred()
        isProDrawerOpen.toggle()

        if isProDrawerOpen {
            syncProDrawerControls()
            proDrawer.isHidden = false
            proDrawer.transform = CGAffineTransform(translationX: 0, y: 12)
        }

        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.84, initialSpringVelocity: 0.6) {
            self.proDrawer.alpha = self.isProDrawerOpen ? 1.0 : 0.0
            self.proDrawer.transform = self.isProDrawerOpen ? .identity : CGAffineTransform(translationX: 0, y: 12)
        } completion: { _ in
            if !self.isProDrawerOpen {
                self.proDrawer.isHidden = true
            }
        }
        refreshUI()
    }

    @objc private func didChangeProTab() {
        selectionFeedback.selectionChanged()
        activeProTab = ProTab(rawValue: proSegmentedControl.selectedSegmentIndex) ?? .exposure
        syncProDrawerControls()
    }

    @objc private func didTapShutter180Toggle() {
        impactLight.impactOccurred()
        let cfg = captureEngine.currentConfigSnapshot()
        captureEngine.applyVideoConfig(VideoConfigPayload(shutterAngle180: !cfg.shutterAngle180)) { [weak self] _ in
            DispatchQueue.main.async {
                self?.syncProDrawerControls()
                self?.refreshUI()
            }
        }
    }

    @objc private func didTapProAutoLockToggle() {
        impactLight.impactOccurred()
        let readout = captureEngine.snapshotSensorReadout()
        switch activeProTab {
        case .exposure:
            let nextMode: CameraControlMode = (readout.exposureMode == .auto) ? .locked : .auto
            captureEngine.applyExposure(ExposurePayload(mode: nextMode, iso: nil, shutterDurationSec: nil, exposureBias: nil)) { [weak self] _ in
                DispatchQueue.main.async { self?.syncProDrawerControls(); self?.refreshUI() }
            }
        case .focus:
            let nextMode: CameraControlMode = (readout.focusMode == .auto) ? .locked : .auto
            captureEngine.applyFocus(FocusPayload(mode: nextMode, lensPosition: nil)) { [weak self] _ in
                DispatchQueue.main.async { self?.syncProDrawerControls(); self?.refreshUI() }
            }
        case .whiteBalance:
            let nextMode: CameraControlMode = (readout.whiteBalanceMode == .auto) ? .locked : .auto
            captureEngine.applyWhiteBalance(WhiteBalancePayload(mode: nextMode, temperatureKelvin: nil, tint: nil)) { [weak self] _ in
                DispatchQueue.main.async { self?.syncProDrawerControls(); self?.refreshUI() }
            }
        }
    }

    @objc private func didTapSetFocusA() {
        impactLight.impactOccurred()
        focusPointA = captureEngine.snapshotSensorReadout().lensPosition
        styleMiniCapsule(focusSetAButton, title: String(format: "A %.2f", focusPointA), active: true)
    }

    @objc private func didTapSetFocusB() {
        impactLight.impactOccurred()
        focusPointB = captureEngine.snapshotSensorReadout().lensPosition
        styleMiniCapsule(focusSetBButton, title: String(format: "B %.2f", focusPointB), active: true)
    }

    @objc private func didTapRackFocusPull() {
        impactMedium.impactOccurred()
        let target = focusNextTargetIsB ? focusPointB : focusPointA
        focusNextTargetIsB.toggle()
        styleMiniCapsule(focusPullButton, title: focusNextTargetIsB ? "Pull A → B" : "Pull B → A", active: true)
        captureEngine.rackFocus(to: target, durationSec: 0.85) { [weak self] _ in
            DispatchQueue.main.async {
                self?.proPrimarySlider.setValue(target, animated: true)
                self?.proPrimaryLabel.text = String(format: "Optical Focus %.2f", target)
                self?.refreshUI()
            }
        }
    }

    @objc private func didSlidePrimaryProControl() {
        switch activeProTab {
        case .exposure:
            let readout = captureEngine.snapshotSensorReadout()
            if readout.exposureMode == .auto {
                let ev = proPrimarySlider.value
                proPrimaryLabel.text = String(format: "Exposure Comp %+.1f EV", ev)
                captureEngine.applyExposure(ExposurePayload(mode: .auto, iso: nil, shutterDurationSec: nil, exposureBias: ev)) { _ in }
            } else {
                let iso = proPrimarySlider.value
                let shutter = Double(proSecondarySlider.value)
                proPrimaryLabel.text = String(format: "ISO %.0f", iso)
                captureEngine.applyExposure(ExposurePayload(mode: .manual, iso: iso, shutterDurationSec: shutter, exposureBias: nil)) { _ in }
            }
        case .focus:
            let pos = proPrimarySlider.value
            proPrimaryLabel.text = String(format: "Optical Focus %.2f", pos)
            captureEngine.applyFocus(FocusPayload(mode: .manual, lensPosition: pos)) { _ in }
        case .whiteBalance:
            let kelvin = proPrimarySlider.value
            let tint = proSecondarySlider.value
            proPrimaryLabel.text = String(format: "Temperature %.0f K", kelvin)
            captureEngine.applyWhiteBalance(WhiteBalancePayload(mode: .manual, temperatureKelvin: kelvin, tint: tint)) { _ in }
        }
    }

    @objc private func didSlideSecondaryProControl() {
        switch activeProTab {
        case .exposure:
            let iso = proPrimarySlider.value
            let shutter = Double(proSecondarySlider.value)
            proSecondaryLabel.text = "Shutter \(formatShutter(shutter))"
            captureEngine.applyExposure(ExposurePayload(mode: .manual, iso: iso, shutterDurationSec: shutter, exposureBias: nil)) { _ in }
        case .focus:
            break
        case .whiteBalance:
            let kelvin = proPrimarySlider.value
            let tint = proSecondarySlider.value
            proSecondaryLabel.text = String(format: "Tint %+.0f", tint)
            captureEngine.applyWhiteBalance(WhiteBalancePayload(mode: .manual, temperatureKelvin: kelvin, tint: tint)) { _ in }
        }
    }

    private func syncProDrawerControls() {
        let readout = captureEngine.snapshotSensorReadout()
        let ranges = captureEngine.activeSensorRanges()

        let mode: CameraControlMode
        switch activeProTab {
        case .exposure:
            mode = readout.exposureMode
            shutter180Button.isHidden = false
            rackFocusRow.isHidden = true
            styleMiniCapsule(shutter180Button, title: "180°", active: readout.config.shutterAngle180)

            if mode == .auto {
                proSecondaryStack.isHidden = true
                proPrimarySlider.minimumValue = -2.0
                proPrimarySlider.maximumValue = 2.0
                proPrimarySlider.value = max(-2.0, min(2.0, readout.exposureBias))
                proPrimaryLabel.text = String(format: "Exposure Comp %+.1f EV", proPrimarySlider.value)
            } else {
                proSecondaryStack.isHidden = false
                proPrimarySlider.minimumValue = ranges.minISO
                proPrimarySlider.maximumValue = ranges.maxISO
                proPrimarySlider.value = max(ranges.minISO, min(ranges.maxISO, readout.iso))
                proPrimaryLabel.text = String(format: "ISO %.0f", proPrimarySlider.value)

                proSecondarySlider.minimumValue = Float(ranges.minShutterSec)
                proSecondarySlider.maximumValue = Float(ranges.maxShutterSec)
                let clampedShutter = max(ranges.minShutterSec, min(ranges.maxShutterSec, readout.shutterSec))
                proSecondarySlider.value = Float(clampedShutter)
                proSecondaryLabel.text = "Shutter \(formatShutter(clampedShutter))"
            }

        case .focus:
            mode = readout.focusMode
            shutter180Button.isHidden = true
            proSecondaryStack.isHidden = true
            rackFocusRow.isHidden = false
            proPrimarySlider.minimumValue = 0.0
            proPrimarySlider.maximumValue = 1.0
            proPrimarySlider.value = max(0.0, min(1.0, readout.lensPosition))
            proPrimaryLabel.text = String(format: "Optical Focus %.2f", proPrimarySlider.value)

        case .whiteBalance:
            mode = readout.whiteBalanceMode
            shutter180Button.isHidden = true
            rackFocusRow.isHidden = true
            proSecondaryStack.isHidden = false
            proPrimarySlider.minimumValue = 2500
            proPrimarySlider.maximumValue = 9000
            proPrimarySlider.value = max(2500, min(9000, readout.tempKelvin))
            proPrimaryLabel.text = String(format: "Temperature %.0f K", proPrimarySlider.value)

            proSecondarySlider.minimumValue = -100
            proSecondarySlider.maximumValue = 100
            proSecondarySlider.value = max(-100, min(100, readout.tint))
            proSecondaryLabel.text = String(format: "Tint %+.0f", proSecondarySlider.value)
        }

        styleMiniCapsule(proModeButton, title: mode.rawValue.uppercased(), active: mode != .auto)
    }

    // MARK: - OLED Blackout Mode (Zero Preview / Zero Blur / Zero Motion GPU Overhead)

    @objc private func didTapBlackoutButton() {
        impactMedium.impactOccurred()
        setBlackoutMode(true)
    }

    public func setBlackoutMode(_ enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.isBlackoutActive != enabled else { return }
            self.isBlackoutActive = enabled

            if enabled {
                self.stopHorizonMotion()
                self.previewLayer?.session = nil
                self.previewLayer?.isHidden = true
                self.gridLayer.isHidden = true
                self.scopeMaskLayer.isHidden = true
                self.scopeBorderLayer.isHidden = true
                self.topBarStack.isHidden = true
                self.lockBadge.isHidden = true
                self.telemetryCard.isHidden = true
                self.proDrawer.isHidden = true
                self.lensRowStack.isHidden = true
                self.bottomDock.isHidden = true
                self.focusReticle.alpha = 0
                self.blackoutHintLabel.alpha = 0

                if self.savedScreenBrightness == nil {
                    self.savedScreenBrightness = UIScreen.main.brightness
                }
                UIScreen.main.brightness = 0.0
            } else {
                self.restoreBrightnessIfNeeded()
                self.previewLayer?.session = self.captureEngine.captureSession
                self.previewLayer?.isHidden = false
                self.gridLayer.isHidden = !self.isGridVisible
                self.topBarStack.isHidden = false
                self.telemetryCard.isHidden = !self.isTelemetryExpanded
                self.proDrawer.isHidden = !self.isProDrawerOpen
                self.lensRowStack.isHidden = false
                self.bottomDock.isHidden = false
                self.blackoutHintLabel.alpha = 0
                self.updatePreviewOrientation()
                self.updateGridPath()
                self.updateAspectGuidePaths()
                self.startHorizonMotionIfNeeded()
                self.refreshUI()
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

    // MARK: - Telemetry & Live UI Sync

    private func startTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.sendTelemetryNow()
            if !self.isBlackoutActive {
                self.refreshUI()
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
            colorProfile: sensor.config.colorProfile,
            stabilization: sensor.config.stabilization,
            zoomFactor: sensor.config.zoomFactor,
            shutterAngle180: sensor.config.shutterAngle180,
            bitrateMbps: sensor.config.bitrateMbps,
            gopFrames: sensor.config.gopFrames,
            audioEnabled: sensor.config.audioEnabled,
            audioSampleRate: sensor.config.audioSampleRate,
            audioChannels: sensor.config.audioChannels,
            blackoutActive: isBlackoutActive,
            torchActive: sensor.torchActive,
            exposureMode: sensor.exposureMode,
            exposureBias: sensor.exposureBias,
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

    private func refreshUI() {
        guard !isBlackoutActive else { return }

        let t = buildTelemetry()

        // 1. USB Status Pill
        switch transportState {
        case .connected:
            statusDot.backgroundColor = .systemGreen
            statusTitleLabel.text = "LIVE"
            statusSubLabel.text = String(format: "%.1fM", t.estimatedBitrateMbps)
        case .listening(let port):
            statusDot.backgroundColor = .systemYellow
            statusTitleLabel.text = "USB"
            statusSubLabel.text = ":\(port)"
        case .failed:
            statusDot.backgroundColor = .systemOrange
            statusTitleLabel.text = "RETRY"
            statusSubLabel.text = ""
        case .stopped:
            statusDot.backgroundColor = .systemRed
            statusTitleLabel.text = "OFF"
            statusSubLabel.text = ""
        }

        // 2. Cinema Format & Color Profile Pill
        let resTag = t.width >= 3840 ? "4K" : "\(t.height)p"
        let modeTag: String
        switch t.colorProfile {
        case .appleLog:  modeTag = "LOG"
        case .hlgHDR:    modeTag = "HLG"
        case .p3Wide:    modeTag = "P3"
        case .sdrRec709:
            switch t.encoding {
            case .h264:    modeTag = "H264"
            case .hevc:    modeTag = "HEVC"
            case .rawNV12: modeTag = "NV12"
            case .rawBGRA: modeTag = "BGRA"
            }
        }
        let isProHighlight = (t.colorProfile == .appleLog || t.colorProfile == .hlgHDR)
        var fmtCfg = formatMenuButton.configuration
        fmtCfg?.baseForegroundColor = isProHighlight ? .systemYellow : .white
        fmtCfg?.attributedTitle = AttributedString(
            "\(resTag)\(t.fps) · \(modeTag)",
            attributes: AttributeContainer([
                .font: UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
            ])
        )
        formatMenuButton.configuration = fmtCfg

        // 3. Thermal & Battery Pill
        let symCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:  thermalIcon.tintColor = .systemGreen
        case .fair:     thermalIcon.tintColor = .systemYellow
        case .serious:  thermalIcon.tintColor = .systemOrange
        case .critical: thermalIcon.tintColor = .systemRed
        @unknown default: thermalIcon.tintColor = .white
        }

        let battPct = t.batteryLevel >= 0 ? Int((t.batteryLevel * 100).rounded()) : -1
        batteryLabel.text = battPct >= 0 ? "\(battPct)%" : "--%"
        let isCharging = (t.batteryState == "charging" || t.batteryState == "full")
        let battSymbol: String
        if isCharging {
            battSymbol = "battery.100percent.bolt"
            batteryIcon.tintColor = .systemGreen
        } else if battPct >= 75 {
            battSymbol = "battery.100percent"
            batteryIcon.tintColor = .white
        } else if battPct >= 40 {
            battSymbol = "battery.50percent"
            batteryIcon.tintColor = .white
        } else {
            battSymbol = "battery.25percent"
            batteryIcon.tintColor = .systemRed
        }
        batteryIcon.image = UIImage(systemName: battSymbol, withConfiguration: symCfg)

        // 4. AE/AF Lock / 180° Shutter Badge
        let showLock = (t.shutterAngle180 || t.exposureMode != .auto || t.focusMode != .auto)
        lockBadge.isHidden = !showLock
        if showLock {
            let label: String
            if t.shutterAngle180 {
                label = "180° SHUTTER (\(formatShutter(t.currentShutterSec))) · TAP AUTO"
            } else if t.exposureMode == .manual || t.focusMode == .manual {
                label = "MANUAL · TAP FOR AUTO"
            } else {
                label = "AE/AF LOCK · TAP TO UNLOCK"
            }
            var lcfg = lockBadgeButton.configuration
            lcfg?.attributedTitle = AttributedString(
                label,
                attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 10.5, weight: .bold)])
            )
            lockBadgeButton.configuration = lcfg
        }

        // 5. Expanded Telemetry Card
        if isTelemetryExpanded {
            let audioStr = t.audioEnabled ? "\(t.audioSampleRate / 1000)kHz PCM" : "Muted"
            telemetryTextLabel.text = String(
                format: "USB Loopback : 127.0.0.1:%d\nCinema Feed  : %dx%d @ %dfps %@ (%@)\nStabilization: %@  |  Zoom %.2fx  |  GOP %d\nThroughput   : %.1f Mbps  |  Sent %llu  |  Drop %llu\nAudio Stream : %@ (%llu pkts)\nSensor Live  : ISO %.0f · %@ · %dK · Foc %.2f\nThermal      : %@",
                transport.port,
                t.width, t.height, t.fps, t.encoding.rawValue.uppercased(), t.colorProfile.rawValue,
                t.stabilization.rawValue, t.zoomFactor, t.gopFrames,
                t.estimatedBitrateMbps, t.sentVideoFrames, t.droppedVideoFrames,
                audioStr, t.sentAudioPackets,
                t.currentISO, formatShutter(t.currentShutterSec), Int(t.currentTempKelvin.rounded()), t.currentLensPosition,
                t.thermalState.uppercased()
            )
        }

        // 6. iPhone 15 Pro Optical Focal Wheel & Flip Button
        let isFront = (t.activeLens == .front)
        for btn in lensWheelButtons {
            switch btn.tag {
            case 0:
                styleLensButton(btn, title: "0.5", active: !isFront && t.activeLens == .ultraWide)
            case 1:
                let isWideStandard = (!isFront && t.activeLens == .wide && t.zoomFactor < 1.85)
                let title = isWideStandard ? wideFocalCycle[wideFocalIndex].label : "1×"
                styleLensButton(btn, title: title, active: isWideStandard)
            case 2:
                let is2x = (!isFront && t.activeLens == .wide && t.zoomFactor >= 1.85)
                styleLensButton(btn, title: is2x ? "48mm" : "2×", active: is2x)
            case 3:
                styleLensButton(btn, title: "3×", active: !isFront && t.activeLens == .telephoto)
            default:
                break
            }
        }
        var flipCfg = flipButton.configuration
        flipCfg?.baseForegroundColor = isFront ? .systemYellow : .white
        flipButton.configuration = flipCfg

        // 7. Bottom Dock Icons
        configureDockIconButton(
            torchButton,
            symbol: t.torchActive ? "flashlight.on.fill" : "flashlight.off.fill",
            tint: t.torchActive ? .black : .white,
            highlightedBg: t.torchActive ? .systemYellow : nil
        )
        configureDockIconButton(
            micButton,
            symbol: t.audioEnabled ? "mic.fill" : "mic.slash.fill",
            tint: t.audioEnabled ? .systemTeal : UIColor.white.withAlphaComponent(0.55),
            highlightedBg: t.audioEnabled ? UIColor.systemTeal.withAlphaComponent(0.18) : nil
        )
        configureDockIconButton(
            proToggleButton,
            symbol: "slider.horizontal.3",
            tint: isProDrawerOpen ? .black : .white,
            highlightedBg: isProDrawerOpen ? .systemYellow : nil
        )
    }

    private func formatShutter(_ seconds: Double) -> String {
        guard seconds > 0 else { return "--" }
        if seconds >= 0.5 {
            return String(format: "%.2fs", seconds)
        }
        let denom = max(1, Int((1.0 / seconds).rounded()))
        return "1/\(denom)s"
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
            self.refreshUI()
        })

        observers.append(nc.addObserver(
            forName: UIDevice.batteryLevelDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sendTelemetryNow()
            self?.refreshUI()
        })

        observers.append(nc.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sendTelemetryNow()
            self?.refreshUI()
        })

        observers.append(nc.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.stopHorizonMotion()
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
            } else {
                self.startHorizonMotionIfNeeded()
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
            self.refreshUI()
        })
    }
}

// MARK: - UIGestureRecognizerDelegate

extension MinimalViewController: UIGestureRecognizerDelegate {
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if isBlackoutActive { return true }
        guard let touched = touch.view else { return true }
        let interactiveContainers: [UIView] = [
            topBarStack, lockBadge, telemetryCard, proDrawer, lensRowStack, bottomDock
        ]
        for container in interactiveContainers where !container.isHidden {
            if touched.isDescendant(of: container) {
                return false
            }
        }
        return true
    }
}

// MARK: - USBTransportServerDelegate

extension MinimalViewController: USBTransportServerDelegate {

    public func usbTransport(_ server: USBTransportServer, didChangeState state: USBTransportState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.transportState = state
            self.refreshUI()

            if case .connected = state {
                self.captureEngine.requestKeyframe(discontinuity: true)
                let caps = self.captureEngine.collectCapabilities()
                self.transport.sendTelemetry(.capabilities(caps))
                self.sendTelemetryNow()
            }
        }
    }

    public func usbTransportDidDropVideoFrame(_ server: USBTransportServer) {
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
                    self.rebuildFormatMenu()
                    self.rebuildMoreMenu()
                    self.syncProDrawerControls()
                    self.sendTelemetryNow()
                    self.refreshUI()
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

        case .rackFocus:
            guard let payload = command.rackFocus else {
                reply(.failure(CaptureEngineError.unsupportedControl("Missing 'rackFocus' payload.")))
                return
            }
            captureEngine.rackFocus(
                to: payload.targetLensPosition,
                durationSec: payload.durationSec ?? 0.85,
                completion: reply
            )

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
            self?.rebuildFormatMenu()
            self?.rebuildMoreMenu()
            self?.refreshUI()
            self?.sendTelemetryNow()
        }
    }

    public func captureEngine(_ engine: CameraCaptureEngine, didEmitEvent name: String, detail: String?) {
        transport.sendTelemetry(.event(name, detail: detail))
        DispatchQueue.main.async { [weak self] in
            self?.refreshUI()
        }
    }
}
