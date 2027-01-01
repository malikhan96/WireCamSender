import UIKit
import AVFoundation

// MARK: - Liquid Glass Visual Container (iOS 26/27 Aesthetic, iOS 16+ Compatible)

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

// MARK: - MinimalViewController (Native iOS Pro Camera UI/UX)

/// Native iOS Liquid Glass Pro Camera UI for WireCamSender.
/// Keeps zero on-device recording and zero CoreImage/Metal filters on the stream,
/// and detaches all preview/blur rendering completely during OLED Blackout mode.
public final class MinimalViewController: UIViewController {

    private enum ProTab: Int {
        case exposure = 0
        case focus = 1
        case whiteBalance = 2
    }

    private let transport: USBTransportServer
    private let captureEngine: CameraCaptureEngine

    // Viewfinder & Overlays
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let gridLayer = CAShapeLayer()
    private let focusReticle = FocusReticleView()
    private var isGridVisible: Bool = false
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

    // Expandable Pro Manual Controls Drawer
    private let proDrawer = GlassPillView(cornerRadius: 22, interactive: false)
    private let proSegmentedControl = UISegmentedControl(items: ["Exposure", "Focus", "WB"])
    private let proModeButton = UIButton(type: .system)
    private let proPrimaryLabel = UILabel()
    private let proPrimarySlider = UISlider()
    private let proSecondaryLabel = UILabel()
    private let proSecondarySlider = UISlider()
    private let proSecondaryStack = UIStackView()
    private var isProDrawerOpen: Bool = false
    private var activeProTab: ProTab = .exposure

    // Optical Lens Wheel & Flip Button
    private let lensRowStack = UIStackView()
    private let lensPill = GlassPillView(cornerRadius: 22, interactive: true)
    private let lensStack = UIStackView()
    private var backLensButtons: [LensChoice: UIButton] = [:]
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

        setupPreviewAndGrid()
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
                    self.statusTitleLabel.text = "CAM ERROR"
                    self.statusSubLabel.text = error.localizedDescription
                }
            }
        }

        startTelemetryTimer()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updatePreviewOrientation()
        updateGridPath()
    }

    // MARK: - Viewfinder & Rule-of-Thirds Grid

    private func setupPreviewAndGrid() {
        let layer = AVCaptureVideoPreviewLayer(session: captureEngine.captureSession)
        layer.videoGravity = .resizeAspect
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        self.previewLayer = layer

        gridLayer.strokeColor = UIColor.white.withAlphaComponent(0.28).cgColor
        gridLayer.lineWidth = 0.6
        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.isHidden = true
        view.layer.addSublayer(gridLayer)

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

    // MARK: - Top Liquid Glass Status Bar

    private func setupTopBar() {
        // Left: USB Live Status Pill
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.backgroundColor = .systemYellow
        statusDot.layer.cornerRadius = 4

        statusTitleLabel.font = .systemFont(ofSize: 12, weight: .bold)
        statusTitleLabel.textColor = .white
        statusTitleLabel.text = "USB READY"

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
        statusTextStack.spacing = 5
        statusTextStack.alignment = .center

        let statusInner = UIStackView(arrangedSubviews: [statusDot, statusTextStack, statusChevron])
        statusInner.axis = .horizontal
        statusInner.spacing = 7
        statusInner.alignment = .center
        statusInner.translatesAutoresizingMaskIntoConstraints = false
        statusPill.contentView.addSubview(statusInner)

        let statusTap = UITapGestureRecognizer(target: self, action: #selector(didTapStatusPill))
        statusPill.addGestureRecognizer(statusTap)

        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),
            statusPill.heightAnchor.constraint(equalToConstant: 38),
            statusInner.leadingAnchor.constraint(equalTo: statusPill.contentView.leadingAnchor, constant: 12),
            statusInner.trailingAnchor.constraint(equalTo: statusPill.contentView.trailingAnchor, constant: -11),
            statusInner.centerYAnchor.constraint(equalTo: statusPill.contentView.centerYAnchor)
        ])

        // Center-Right: Native UIMenu Format & Codec Pill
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

        // Far-Right: Thermal & Battery Pill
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
        healthInner.spacing = 5
        healthInner.alignment = .center
        healthInner.translatesAutoresizingMaskIntoConstraints = false
        healthPill.contentView.addSubview(healthInner)

        NSLayoutConstraint.activate([
            healthPill.heightAnchor.constraint(equalToConstant: 38),
            healthInner.leadingAnchor.constraint(equalTo: healthPill.contentView.leadingAnchor, constant: 10),
            healthInner.trailingAnchor.constraint(equalTo: healthPill.contentView.trailingAnchor, constant: -10),
            healthInner.centerYAnchor.constraint(equalTo: healthPill.contentView.centerYAnchor)
        ])

        let rightGroup = UIStackView(arrangedSubviews: [formatPill, healthPill])
        rightGroup.axis = .horizontal
        rightGroup.spacing = 8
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
            topBarStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            topBarStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14)
        ])

        rebuildFormatMenu()
    }

    // MARK: - AE/AF Lock Badge

    private func setupLockBadge() {
        var cfg = UIButton.Configuration.plain()
        cfg.baseForegroundColor = .systemYellow
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        lockBadgeButton.configuration = cfg
        lockBadgeButton.addTarget(self, action: #selector(didTapUnlockAEAF), for: .touchUpInside)
        lockBadgeButton.translatesAutoresizingMaskIntoConstraints = false

        lockBadge.layer.borderColor = UIColor.systemYellow.withAlphaComponent(0.55).cgColor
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

    // MARK: - Optical Lens Wheel & Camera Flip

    private func setupLensWheel() {
        lensStack.axis = .horizontal
        lensStack.spacing = 6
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

    private func populateAvailableLensButtons() {
        for subview in lensStack.arrangedSubviews {
            lensStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        backLensButtons.removeAll()

        let available = captureEngine.collectCapabilities().availableLenses.map(\.lens)
        let backChoices = available.filter { $0 != .front }
        let choices: [LensChoice] = backChoices.isEmpty ? [.wide] : backChoices

        for lens in choices {
            let btn = UIButton(type: .system)
            btn.tag = LensChoice.allCases.firstIndex(of: lens) ?? 0
            btn.addTarget(self, action: #selector(didTapLensButton(_:)), for: .touchUpInside)
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
                btn.heightAnchor.constraint(equalToConstant: 34)
            ])
            lensStack.addArrangedSubview(btn)
            backLensButtons[lens] = btn
        }
    }

    private func styleLensButton(_ button: UIButton, title: String, active: Bool) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.baseForegroundColor = active ? .systemYellow : UIColor.white.withAlphaComponent(0.85)
        cfg.baseBackgroundColor = active ? UIColor.white.withAlphaComponent(0.18) : .clear
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 9, bottom: 0, trailing: 9)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedDigitSystemFont(ofSize: active ? 13 : 12, weight: active ? .bold : .semibold)
            return out
        }
        button.configuration = cfg
    }

    private func shortLensLabel(_ lens: LensChoice) -> String {
        switch lens {
        case .ultraWide: return "0.5"
        case .wide:      return "1×"
        case .telephoto: return "3×"
        case .front:     return "Front"
        }
    }

    // MARK: - Expandable Pro Manual Controls Drawer (Exposure / Focus / WB)

    private func setupProDrawer() {
        proDrawer.isHidden = true
        proDrawer.alpha = 0
        view.addSubview(proDrawer)

        proSegmentedControl.selectedSegmentIndex = 0
        proSegmentedControl.selectedSegmentTintColor = UIColor.white.withAlphaComponent(0.22)
        proSegmentedControl.setTitleTextAttributes([.foregroundColor: UIColor.white.withAlphaComponent(0.75), .font: UIFont.systemFont(ofSize: 12, weight: .semibold)], for: .normal)
        proSegmentedControl.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 12, weight: .bold)], for: .selected)
        proSegmentedControl.addTarget(self, action: #selector(didChangeProTab), for: .valueChanged)

        var modeCfg = UIButton.Configuration.filled()
        modeCfg.title = "AUTO"
        modeCfg.baseForegroundColor = .black
        modeCfg.baseBackgroundColor = .systemYellow
        modeCfg.cornerStyle = .capsule
        modeCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12)
        modeCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedSystemFont(ofSize: 11, weight: .bold)
            return out
        }
        proModeButton.configuration = modeCfg
        proModeButton.addTarget(self, action: #selector(didTapProAutoLockToggle), for: .touchUpInside)

        let headerRow = UIStackView(arrangedSubviews: [proSegmentedControl, proModeButton])
        headerRow.axis = .horizontal
        headerRow.spacing = 10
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

        let mainStack = UIStackView(arrangedSubviews: [headerRow, proPrimaryLabel, proPrimarySlider, proSecondaryStack])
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

    // MARK: - Gestures (Tap-to-Focus, Long-Press AE/AF Lock, Blackout Wake)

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

        singleTap.require(toFail: doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(longPress)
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

    @objc private func handleDoubleTap() {
        if isBlackoutActive {
            impactMedium.impactOccurred()
            setBlackoutMode(false)
        }
    }

    // MARK: - Native iOS Pull-Down Menus (Format / Codec / Options)

    private func rebuildFormatMenu() {
        let cfg = captureEngine.currentConfigSnapshot()

        let presets: [(String, Int, Int, Int, Double)] = [
            ("720p · 60 fps", 1280, 720, 60, 20.0),
            ("1080p · 30 fps", 1920, 1080, 30, 25.0),
            ("1080p · 60 fps", 1920, 1080, 60, 35.0),
            ("4K · 30 fps", 3840, 2160, 30, 55.0),
            ("4K · 60 fps", 3840, 2160, 60, 80.0)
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
                        self?.refreshUI()
                    }
                }
            }
        }

        let encodings: [(String, VideoEncodingMode)] = [
            ("H.264 (Zero B-Frame · USB 2.0)", .h264),
            ("HEVC / H.265 (Low Heat)", .hevc),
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

        formatMenuButton.menu = UIMenu(title: "Sensor Format", children: [
            UIMenu(title: "Resolution & FPS", options: .displayInline, children: presetActions),
            UIMenu(title: "Codec / Transport", options: .displayInline, children: encodingActions),
            UIMenu(title: "Latency Profile", options: .displayInline, children: gopActions)
        ])
    }

    private func rebuildMoreMenu() {
        let cfg = captureEngine.currentConfigSnapshot()

        let gridAction = UIAction(
            title: isGridVisible ? "Hide Rule-of-Thirds Grid" : "Show Rule-of-Thirds Grid",
            image: UIImage(systemName: "grid")
        ) { [weak self] _ in
            guard let self else { return }
            self.selectionFeedback.selectionChanged()
            self.isGridVisible.toggle()
            self.gridLayer.isHidden = !self.isGridVisible
            self.updateGridPath()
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

        let stabOff = cfg.stabilization == .off
        let stabAction = UIAction(
            title: stabOff ? "Stabilization: Off (0-Delay)" : "Stabilization: Standard",
            image: UIImage(systemName: "gyroscope")
        ) { [weak self] _ in
            let next: StabilizationChoice = stabOff ? .standard : .off
            self?.captureEngine.applyVideoConfig(VideoConfigPayload(stabilization: next)) { _ in
                DispatchQueue.main.async {
                    self?.rebuildMoreMenu()
                    self?.refreshUI()
                }
            }
        }

        moreMenuButton.menu = UIMenu(title: "Camera Options", children: [
            gridAction,
            previewScaleAction,
            stabAction,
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
        captureEngine.applyExposure(ExposurePayload(mode: .auto, iso: nil, shutterDurationSec: nil, exposureBias: nil)) { _ in }
        captureEngine.applyFocus(FocusPayload(mode: .auto, lensPosition: nil)) { _ in
            DispatchQueue.main.async { self.refreshUI() }
        }
    }

    @objc private func didTapLensButton(_ sender: UIButton) {
        guard sender.tag >= 0, sender.tag < LensChoice.allCases.count else { return }
        let selected = LensChoice.allCases[sender.tag]
        if selected != .front { lastBackLens = selected }
        selectionFeedback.selectionChanged()
        captureEngine.applyVideoConfig(VideoConfigPayload(lens: selected)) { [weak self] _ in
            DispatchQueue.main.async {
                self?.syncProDrawerControls()
                self?.refreshUI()
            }
        }
    }

    @objc private func didTapFlipCamera() {
        impactLight.impactOccurred()
        let current = captureEngine.currentConfigSnapshot().lens
        let nextLens: LensChoice = (current == .front) ? lastBackLens : .front
        captureEngine.applyVideoConfig(VideoConfigPayload(lens: nextLens)) { [weak self] _ in
            DispatchQueue.main.async {
                self?.syncProDrawerControls()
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

    @objc private func didSlidePrimaryProControl() {
        switch activeProTab {
        case .exposure:
            let iso = proPrimarySlider.value
            let shutter = Double(proSecondarySlider.value)
            proPrimaryLabel.text = String(format: "ISO %.0f", iso)
            captureEngine.applyExposure(ExposurePayload(mode: .manual, iso: iso, shutterDurationSec: shutter, exposureBias: nil)) { _ in }
        case .focus:
            let pos = proPrimarySlider.value
            proPrimaryLabel.text = String(format: "Focus Position %.2f", pos)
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

        case .focus:
            mode = readout.focusMode
            proSecondaryStack.isHidden = true
            proPrimarySlider.minimumValue = 0.0
            proPrimarySlider.maximumValue = 1.0
            proPrimarySlider.value = max(0.0, min(1.0, readout.lensPosition))
            proPrimaryLabel.text = String(format: "Focus Position %.2f", proPrimarySlider.value)

        case .whiteBalance:
            mode = readout.whiteBalanceMode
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

        var cfg = proModeButton.configuration
        cfg?.title = mode.rawValue.uppercased()
        cfg?.baseBackgroundColor = (mode == .auto) ? UIColor.white.withAlphaComponent(0.18) : .systemYellow
        cfg?.baseForegroundColor = (mode == .auto) ? .white : .black
        proModeButton.configuration = cfg
    }

    // MARK: - OLED Blackout Mode (Zero Preview / Zero Blur GPU Overhead)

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
                // Detach preview layer and hide every glass/blur surface so CoreAnimation does zero work.
                self.previewLayer?.session = nil
                self.previewLayer?.isHidden = true
                self.gridLayer.isHidden = true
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

    private func refreshUI() {
        guard !isBlackoutActive else { return }

        let t = buildTelemetry()

        // 1. USB Status Pill (compact for all iPhone screen widths)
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

        // 2. Format Pill (compact, tap opens full native UIMenu for Res/FPS/Codec/GOP)
        let resTag = t.width >= 3840 ? "4K" : "\(t.height)p"
        let codecTag: String
        switch t.encoding {
        case .h264:    codecTag = "H264"
        case .hevc:    codecTag = "HEVC"
        case .rawNV12: codecTag = "NV12"
        case .rawBGRA: codecTag = "BGRA"
        }
        var fmtCfg = formatMenuButton.configuration
        fmtCfg?.attributedTitle = AttributedString(
            "\(resTag)\(t.fps) · \(codecTag)",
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

        // 4. AE/AF Lock Badge
        let showLock = (t.exposureMode != .auto || t.focusMode != .auto)
        lockBadge.isHidden = !showLock
        if showLock {
            let label = (t.exposureMode == .manual || t.focusMode == .manual) ? "MANUAL · TAP FOR AUTO" : "AE/AF LOCK · TAP TO UNLOCK"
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
                format: "USB Loopback : 127.0.0.1:%d\nVideo Stream : %dx%d @ %dfps %@ (GOP %d)\nThroughput   : %.1f Mbps  |  Sent %llu  |  Drop %llu\nAudio Stream : %@ (%llu pkts)\nSensor Live  : ISO %.0f · %@ · %dK · Foc %.2f\nThermal      : %@",
                transport.port,
                t.width, t.height, t.fps, codecTag, t.gopFrames,
                t.estimatedBitrateMbps, t.sentVideoFrames, t.droppedVideoFrames,
                audioStr, t.sentAudioPackets,
                t.currentISO, formatShutter(t.currentShutterSec), Int(t.currentTempKelvin.rounded()), t.currentLensPosition,
                t.thermalState.uppercased()
            )
        }

        // 6. Optical Lens Wheel & Flip Button
        let isFront = (t.activeLens == .front)
        for (lens, btn) in backLensButtons {
            styleLensButton(btn, title: shortLensLabel(lens), active: !isFront && lens == t.activeLens)
        }
        flipPill.layer.borderColor = (isFront ? UIColor.systemYellow.withAlphaComponent(0.65) : UIColor.white.withAlphaComponent(0.22)).cgColor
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
            self.refreshUI()
        })
    }
}

// MARK: - UIGestureRecognizerDelegate (Prevent Controls From Triggering Tap-to-Focus)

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
