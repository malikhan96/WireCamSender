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

// MARK: - Live Pro Audio VU Meter Pill

private final class AudioLevelMeterView: UIView {
    private let segmentCount = 10
    private var segments: [UIView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 2
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        for _ in 0..<segmentCount {
            let bar = UIView()
            bar.layer.cornerRadius = 1.5
            bar.backgroundColor = UIColor.white.withAlphaComponent(0.16)
            stack.addArrangedSubview(bar)
            segments.append(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(level: Float, muted: Bool) {
        let litCount = muted ? 0 : Int((max(0, min(1, level)) * Float(segmentCount)).rounded())
        for i in 0..<segmentCount {
            if i < litCount {
                if i >= 8 {
                    segments[i].backgroundColor = .systemRed
                } else if i >= 6 {
                    segments[i].backgroundColor = .systemYellow
                } else {
                    segments[i].backgroundColor = .systemGreen
                }
            } else {
                segments[i].backgroundColor = UIColor.white.withAlphaComponent(0.15)
            }
        }
    }
}

// MARK: - Iconic Apple Pro Record Button (Morphs Red Circle <-> Rounded Stop Square)

private final class CinemaRecordButton: UIControl {
    private let outerRing = UIView()
    private let innerShape = UIView()
    private var innerWidthConstraint: NSLayoutConstraint!
    private var innerHeightConstraint: NSLayoutConstraint!

    var isRecordingActive: Bool = false {
        didSet {
            animateState()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        outerRing.translatesAutoresizingMaskIntoConstraints = false
        outerRing.isUserInteractionEnabled = false
        outerRing.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        outerRing.layer.cornerRadius = 36
        outerRing.layer.borderWidth = 3.5
        outerRing.layer.borderColor = UIColor.white.cgColor
        addSubview(outerRing)

        innerShape.translatesAutoresizingMaskIntoConstraints = false
        innerShape.isUserInteractionEnabled = false
        innerShape.backgroundColor = .systemRed
        innerShape.layer.cornerRadius = 28
        innerShape.layer.cornerCurve = .continuous
        addSubview(innerShape)

        innerWidthConstraint = innerShape.widthAnchor.constraint(equalToConstant: 56)
        innerHeightConstraint = innerShape.heightAnchor.constraint(equalToConstant: 56)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 72),
            heightAnchor.constraint(equalToConstant: 72),

            outerRing.topAnchor.constraint(equalTo: topAnchor),
            outerRing.bottomAnchor.constraint(equalTo: bottomAnchor),
            outerRing.leadingAnchor.constraint(equalTo: leadingAnchor),
            outerRing.trailingAnchor.constraint(equalTo: trailingAnchor),

            innerShape.centerXAnchor.constraint(equalTo: centerXAnchor),
            innerShape.centerYAnchor.constraint(equalTo: centerYAnchor),
            innerWidthConstraint,
            innerHeightConstraint
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.12) {
                self.innerShape.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.90, y: 0.90) : .identity
            }
        }
    }

    private func animateState() {
        let size: CGFloat = isRecordingActive ? 28 : 56
        let radius: CGFloat = isRecordingActive ? 7 : 28
        innerWidthConstraint.constant = size
        innerHeightConstraint.constant = size
        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 0.78,
            initialSpringVelocity: 0.6,
            options: [.beginFromCurrentState]
        ) {
            self.innerShape.layer.cornerRadius = radius
            self.layoutIfNeeded()
        }
    }
}

// MARK: - MinimalViewController (iPhone 15 Pro Camera + USB Sensor Bridge + iOS 26/27 Liquid Glass)

public final class MinimalViewController: UIViewController {

    private enum ProTab: Int {
        case blur = 0
        case exposure = 1
        case focus = 2
        case whiteBalance = 3
    }

    private enum AspectGuideMode: String {
        case off
        case scope239
        case vertical916
    }

    private let transport: USBTransportServer
    private let captureEngine: CameraCaptureEngine

    // Viewfinder, Live Cinematic Blur Layer, Grid, Scope Guides, Shutter Flash & Horizon Level
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let blurredPreviewLayer = AVSampleBufferDisplayLayer()
    private let gridLayer = CAShapeLayer()
    private let scopeMaskLayer = CAShapeLayer()
    private let scopeBorderLayer = CAShapeLayer()
    private let shutterFlashView = UIView()
    private let focusReticle = FocusReticleView()
    private let horizonLevelView = HorizonLevelView()
    private let countdownLabel = UILabel()
    private let motionManager = CMMotionManager()

    private var isGridVisible: Bool = false
    private var isHorizonLevelVisible: Bool = false
    private var aspectGuideMode: AspectGuideMode = .off
    private var isFillPreview: Bool = false

    // Photo Pro settings
    private var photoFlashMode: AVCaptureDevice.FlashMode = .off
    private var preferProRAW: Bool = false
    private var selfTimerSeconds: Int = 0 // 0, 3, 10
    private var countdownTimer: Timer?
    private var remainingCountdown: Int = 0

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

    // Live Audio VU Meter Pill + REC Timer Pill + AE/AF Lock Pill + Toast Pill
    private let audioMeterPill = GlassPillView(cornerRadius: 11, interactive: false)
    private let audioMeterIcon = UIImageView()
    private let audioMeterView = AudioLevelMeterView()

    private let recTimerPill = GlassPillView(cornerRadius: 14, interactive: false)
    private let recDot = UIView()
    private let recTimeLabel = UILabel()

    private let lockBadge = GlassPillView(cornerRadius: 13, interactive: true)
    private let lockBadgeButton = UIButton(type: .system)

    private let toastPill = GlassPillView(cornerRadius: 15, interactive: false)
    private let toastLabel = UILabel()

    // Expandable Telemetry Glass Card
    private let telemetryCard = GlassPillView(cornerRadius: 18, interactive: false)
    private let telemetryTextLabel = UILabel()
    private var isTelemetryExpanded: Bool = false

    // Expandable Pro Cinema Controls Drawer
    private let proDrawer = GlassPillView(cornerRadius: 22, interactive: false)
    private let proSegmentedControl = UISegmentedControl(items: ["Blur ƒ", "Exp", "Focus", "WB"])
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
    private var activeProTab: ProTab = .blur

    // iPhone 15 Pro Optical Focal-Length Wheel + Flip
    private let lensRowStack = UIStackView()
    private let lensPill = GlassPillView(cornerRadius: 21, interactive: true)
    private let lensStack = UIStackView()
    private var lensWheelButtons: [UIButton] = []
    private let wideFocalCycle: [(label: String, zoom: Double)] = [
        ("1×", 1.0),
        ("28mm", 1.17),
        ("35mm", 1.46)
    ]
    private var wideFocalIndex: Int = 0
    private var pinchBaseZoom: Double = 1.0
    private let flipPill = GlassPillView(cornerRadius: 21, interactive: true)
    private let flipButton = UIButton(type: .system)
    private var lastBackLens: LensChoice = .wide

    // Pro Camera Capture Row (Last Thumbnail | Record Button | Click Picture Shutter)
    private let captureRowStack = UIStackView()
    private let thumbnailButton = UIButton(type: .custom)
    private let recordButton = CinemaRecordButton()
    private let photoShutterPill = GlassPillView(cornerRadius: 28, interactive: true)
    private let photoShutterButton = UIButton(type: .system)

    // Bottom Liquid Glass Pro Utility Dock
    private let bottomDock = GlassPillView(cornerRadius: 26, interactive: true)
    private let torchButton = UIButton(type: .system)
    private let blurButton = UIButton(type: .system)
    private let blackoutButton = UIButton(type: .system)
    private let proToggleButton = UIButton(type: .system)
    private let moreMenuButton = UIButton(type: .system)

    // OLED Blackout Overlay
    private let blackoutHintLabel = UILabel()

    // Haptics
    private let selectionFeedback = UISelectionFeedbackGenerator()
    private let impactLight = UIImpactFeedbackGenerator(style: .light)
    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private let notificationFeedback = UINotificationFeedbackGenerator()

    // Timers & State
    private var telemetryTimer: Timer?
    private var meterAndRecTimer: Timer?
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
        meterAndRecTimer?.invalidate()
        countdownTimer?.invalidate()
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
        setupAudioMeterAndStatusBadges()
        setupTelemetryCard()
        setupBottomDock()
        setupCaptureRow()
        setupLensWheel()
        setupProDrawer()
        setupBlackoutHint()
        setupGestures()
        registerSystemObservers()

        transport.delegate = self
        captureEngine.delegate = self
        captureEngine.onProcessedVideoSampleBuffer = { [weak self] sampleBuffer in
            self?.enqueueBlurredPreviewSample(sampleBuffer)
        }

        transport.start()
        captureEngine.start { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success:
                    self.populateAvailableLensButtons()
                    self.rebuildFormatMenu()
                    self.rebuildMoreMenu()
                    self.updatePreviewOrientation()
                    self.refreshUI()
                case .failure(let error):
                    self.statusDot.backgroundColor = .systemRed
                    self.statusTitleLabel.text = "CAM ERR"
                    self.statusSubLabel.text = error.localizedDescription
                }
            }
        }

        startTimers()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        shutterFlashView.frame = view.bounds
        horizonLevelView.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        updatePreviewOrientation()
        updateGridPath()
        updateAspectGuidePaths()
    }

    // MARK: - Viewfinder, Live Cinematic Blur Layer, Guides, Shutter Flash & Countdown

    private func setupPreviewAndGuides() {
        let layer = AVCaptureVideoPreviewLayer(session: captureEngine.captureSession)
        layer.videoGravity = .resizeAspect
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        self.previewLayer = layer

        blurredPreviewLayer.videoGravity = .resizeAspect
        blurredPreviewLayer.backgroundColor = UIColor.black.cgColor
        blurredPreviewLayer.isHidden = true
        view.layer.insertSublayer(blurredPreviewLayer, at: 1)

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

        shutterFlashView.backgroundColor = .black
        shutterFlashView.alpha = 0
        shutterFlashView.isUserInteractionEnabled = false
        view.addSubview(shutterFlashView)

        horizonLevelView.isHidden = true
        view.addSubview(horizonLevelView)
        view.addSubview(focusReticle)

        countdownLabel.translatesAutoresizingMaskIntoConstraints = false
        countdownLabel.font = .monospacedDigitSystemFont(ofSize: 78, weight: .bold)
        countdownLabel.textColor = .white
        countdownLabel.layer.shadowColor = UIColor.black.cgColor
        countdownLabel.layer.shadowOpacity = 0.6
        countdownLabel.layer.shadowRadius = 8
        countdownLabel.layer.shadowOffset = .zero
        countdownLabel.alpha = 0
        view.addSubview(countdownLabel)

        NSLayoutConstraint.activate([
            countdownLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            countdownLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func enqueueBlurredPreviewSample(_ sampleBuffer: CMSampleBuffer) {
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard !self.isBlackoutActive, self.captureEngine.currentConfigSnapshot().cinematicBlur else {
                return
            }
            if self.blurredPreviewLayer.isHidden {
                self.blurredPreviewLayer.isHidden = false
                self.updateBlurredPreviewLayout()
            }
            if #available(iOS 17.0, *) {
                let renderer = self.blurredPreviewLayer.sampleBufferRenderer
                if renderer.status == .failed {
                    renderer.flush()
                }
                if renderer.isReadyForMoreMediaData {
                    renderer.enqueue(sampleBuffer)
                }
            } else {
                if self.blurredPreviewLayer.status == .failed {
                    self.blurredPreviewLayer.flush()
                }
                if self.blurredPreviewLayer.isReadyForMoreMediaData {
                    self.blurredPreviewLayer.enqueue(sampleBuffer)
                }
            }
        }
    }

    private func flushBlurredPreviewLayer() {
        if #available(iOS 17.0, *) {
            blurredPreviewLayer.sampleBufferRenderer.flush()
        } else {
            blurredPreviewLayer.flush()
        }
    }

    private func updateBlurredPreviewLayout() {
        let interfaceOrientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        captureEngine.updateDeviceInterfaceOrientation(interfaceOrientation)

        let angle: CGFloat
        switch interfaceOrientation {
        case .portrait:           angle = .pi / 2.0
        case .portraitUpsideDown: angle = -.pi / 2.0
        case .landscapeLeft:      angle = .pi
        case .landscapeRight:     angle = 0
        default:                  angle = .pi / 2.0
        }

        let isFront = (captureEngine.currentConfigSnapshot().lens == .front)
        var transform = CGAffineTransform(rotationAngle: angle)
        if isFront {
            // Mirror horizontally in screen space after rotating upright so front selfie preview feels natural.
            transform = transform.concatenating(CGAffineTransform(scaleX: -1.0, y: 1.0))
        }

        let isPortrait = (interfaceOrientation == .portrait || interfaceOrientation == .portraitUpsideDown)
        let targetBounds = isPortrait
            ? CGRect(x: 0, y: 0, width: view.bounds.height, height: view.bounds.width)
            : view.bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blurredPreviewLayer.setAffineTransform(transform)
        blurredPreviewLayer.bounds = targetBounds
        blurredPreviewLayer.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        blurredPreviewLayer.videoGravity = isFillPreview ? .resizeAspectFill : .resizeAspect
        CATransaction.commit()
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

    // MARK: - Top Liquid Glass Bar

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

    // MARK: - Live Audio VU Meter, REC Timer Pill, AE/AF Lock Pill & Toast

    private func setupAudioMeterAndStatusBadges() {
        // 1. Compact live audio VU meter right under USB pill
        audioMeterIcon.image = UIImage(
            systemName: "mic.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        audioMeterIcon.tintColor = .systemTeal

        let meterRow = UIStackView(arrangedSubviews: [audioMeterIcon, audioMeterView])
        meterRow.axis = .horizontal
        meterRow.spacing = 6
        meterRow.alignment = .center
        meterRow.translatesAutoresizingMaskIntoConstraints = false
        audioMeterPill.contentView.addSubview(meterRow)
        view.addSubview(audioMeterPill)

        // 2. Glowing red REC 00:00 pill (top center while recording)
        recDot.translatesAutoresizingMaskIntoConstraints = false
        recDot.backgroundColor = .systemRed
        recDot.layer.cornerRadius = 4

        recTimeLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .bold)
        recTimeLabel.textColor = .white
        recTimeLabel.text = "00:00"

        let recStack = UIStackView(arrangedSubviews: [recDot, recTimeLabel])
        recStack.axis = .horizontal
        recStack.spacing = 6
        recStack.alignment = .center
        recStack.translatesAutoresizingMaskIntoConstraints = false
        recTimerPill.contentView.addSubview(recStack)
        recTimerPill.isHidden = true
        view.addSubview(recTimerPill)

        // 3. AE/AF Lock / 180° Shutter Badge
        var cfg = UIButton.Configuration.plain()
        cfg.baseForegroundColor = .systemYellow
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 11, bottom: 4, trailing: 11)
        lockBadgeButton.configuration = cfg
        lockBadgeButton.addTarget(self, action: #selector(didTapUnlockAEAF), for: .touchUpInside)
        lockBadgeButton.translatesAutoresizingMaskIntoConstraints = false
        lockBadge.isHidden = true
        lockBadge.contentView.addSubview(lockBadgeButton)
        view.addSubview(lockBadge)

        // 4. Floating Toast Capsule ("Photo Saved", "Video Saved to Photos", etc.)
        toastLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastPill.contentView.addSubview(toastLabel)
        toastPill.alpha = 0
        toastPill.isUserInteractionEnabled = false
        view.addSubview(toastPill)

        NSLayoutConstraint.activate([
            audioMeterView.widthAnchor.constraint(equalToConstant: 56),
            audioMeterView.heightAnchor.constraint(equalToConstant: 7),
            audioMeterPill.heightAnchor.constraint(equalToConstant: 22),
            audioMeterPill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            audioMeterPill.topAnchor.constraint(equalTo: topBarStack.bottomAnchor, constant: 8),
            meterRow.leadingAnchor.constraint(equalTo: audioMeterPill.contentView.leadingAnchor, constant: 8),
            meterRow.trailingAnchor.constraint(equalTo: audioMeterPill.contentView.trailingAnchor, constant: -8),
            meterRow.centerYAnchor.constraint(equalTo: audioMeterPill.contentView.centerYAnchor),

            recDot.widthAnchor.constraint(equalToConstant: 8),
            recDot.heightAnchor.constraint(equalToConstant: 8),
            recTimerPill.heightAnchor.constraint(equalToConstant: 28),
            recTimerPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            recTimerPill.topAnchor.constraint(equalTo: topBarStack.bottomAnchor, constant: 8),
            recStack.leadingAnchor.constraint(equalTo: recTimerPill.contentView.leadingAnchor, constant: 11),
            recStack.trailingAnchor.constraint(equalTo: recTimerPill.contentView.trailingAnchor, constant: -11),
            recStack.centerYAnchor.constraint(equalTo: recTimerPill.contentView.centerYAnchor),

            lockBadge.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lockBadge.topAnchor.constraint(equalTo: recTimerPill.bottomAnchor, constant: 6),
            lockBadgeButton.topAnchor.constraint(equalTo: lockBadge.contentView.topAnchor),
            lockBadgeButton.bottomAnchor.constraint(equalTo: lockBadge.contentView.bottomAnchor),
            lockBadgeButton.leadingAnchor.constraint(equalTo: lockBadge.contentView.leadingAnchor),
            lockBadgeButton.trailingAnchor.constraint(equalTo: lockBadge.contentView.trailingAnchor),

            toastPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastPill.topAnchor.constraint(equalTo: topBarStack.bottomAnchor, constant: 46),
            toastPill.heightAnchor.constraint(equalToConstant: 30),
            toastLabel.leadingAnchor.constraint(equalTo: toastPill.contentView.leadingAnchor, constant: 14),
            toastLabel.trailingAnchor.constraint(equalTo: toastPill.contentView.trailingAnchor, constant: -14),
            toastLabel.centerYAnchor.constraint(equalTo: toastPill.contentView.centerYAnchor)
        ])
    }

    private func showToast(_ text: String) {
        toastLabel.text = text
        toastPill.layer.removeAllAnimations()
        toastPill.alpha = 0
        toastPill.transform = CGAffineTransform(translationX: 0, y: -6)
        UIView.animate(withDuration: 0.22) {
            self.toastPill.alpha = 1
            self.toastPill.transform = .identity
        } completion: { _ in
            UIView.animate(withDuration: 0.35, delay: 1.5, options: [.beginFromCurrentState]) {
                self.toastPill.alpha = 0
            }
        }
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
            telemetryCard.topAnchor.constraint(equalTo: audioMeterPill.bottomAnchor, constant: 8),
            telemetryCard.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            telemetryCard.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),

            telemetryTextLabel.topAnchor.constraint(equalTo: telemetryCard.contentView.topAnchor, constant: 12),
            telemetryTextLabel.bottomAnchor.constraint(equalTo: telemetryCard.contentView.bottomAnchor, constant: -12),
            telemetryTextLabel.leadingAnchor.constraint(equalTo: telemetryCard.contentView.leadingAnchor, constant: 14),
            telemetryTextLabel.trailingAnchor.constraint(equalTo: telemetryCard.contentView.trailingAnchor, constant: -14)
        ])
    }

    // MARK: - Bottom Liquid Glass Utility Dock

    private func setupBottomDock() {
        view.addSubview(bottomDock)

        configureDockIconButton(torchButton, symbol: "flashlight.off.fill", tint: .white)
        torchButton.addTarget(self, action: #selector(didTapTorchToggle), for: .touchUpInside)

        configureDockTextButton(blurButton, title: "ƒ", active: false)
        blurButton.addTarget(self, action: #selector(didTapCinematicBlurToggle), for: .touchUpInside)

        configureDockIconButton(blackoutButton, symbol: "moon.stars.fill", tint: .white)
        blackoutButton.addTarget(self, action: #selector(didTapBlackoutButton), for: .touchUpInside)

        configureDockIconButton(proToggleButton, symbol: "slider.horizontal.3", tint: .white)
        proToggleButton.addTarget(self, action: #selector(didTapProDrawerToggle), for: .touchUpInside)

        configureDockIconButton(moreMenuButton, symbol: "ellipsis", tint: .white)
        moreMenuButton.showsMenuAsPrimaryAction = true

        let dockStack = UIStackView(arrangedSubviews: [
            torchButton,
            blurButton,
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
            bottomDock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),
            bottomDock.heightAnchor.constraint(equalToConstant: 52),
            bottomDock.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            bottomDock.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),

            dockStack.leadingAnchor.constraint(equalTo: bottomDock.contentView.leadingAnchor, constant: 12),
            dockStack.trailingAnchor.constraint(equalTo: bottomDock.contentView.trailingAnchor, constant: -12),
            dockStack.centerYAnchor.constraint(equalTo: bottomDock.contentView.centerYAnchor)
        ])

        rebuildMoreMenu()
    }

    private func configureDockIconButton(_ button: UIButton, symbol: String, tint: UIColor, highlightedBg: UIColor? = nil) {
        var cfg = UIButton.Configuration.filled()
        cfg.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        cfg.baseForegroundColor = tint
        cfg.baseBackgroundColor = highlightedBg ?? UIColor.white.withAlphaComponent(0.10)
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        button.configuration = cfg
    }

    private func configureDockTextButton(_ button: UIButton, title: String, active: Bool) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.baseForegroundColor = active ? .black : UIColor.white.withAlphaComponent(0.85)
        cfg.baseBackgroundColor = active ? .systemYellow : UIColor.white.withAlphaComponent(0.10)
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 11, bottom: 8, trailing: 11)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedSystemFont(ofSize: 11.5, weight: .bold)
            return out
        }
        button.configuration = cfg
    }

    // MARK: - Hero Pro Camera Capture Row (Thumbnail | Record Button | Click Picture Shutter)

    private func setupCaptureRow() {
        // 1. Left: Last Captured Photo/Video Thumbnail
        thumbnailButton.translatesAutoresizingMaskIntoConstraints = false
        thumbnailButton.backgroundColor = UIColor.white.withAlphaComponent(0.10)
        thumbnailButton.layer.cornerRadius = 12
        thumbnailButton.layer.cornerCurve = .continuous
        thumbnailButton.layer.borderWidth = 1.2
        thumbnailButton.layer.borderColor = UIColor.white.withAlphaComponent(0.32).cgColor
        thumbnailButton.clipsToBounds = true
        thumbnailButton.imageView?.contentMode = .scaleAspectFill
        thumbnailButton.setImage(
            UIImage(systemName: "photo.on.rectangle.angled", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)),
            for: .normal
        )
        thumbnailButton.tintColor = UIColor.white.withAlphaComponent(0.65)
        thumbnailButton.addTarget(self, action: #selector(didTapThumbnail), for: .touchUpInside)

        // 2. Center: Iconic Red Cinema Record Button
        recordButton.addTarget(self, action: #selector(didTapRecordButton), for: .touchUpInside)

        // 3. Right: Dedicated Click Picture (Photo Shutter) Glass Button
        var photoCfg = UIButton.Configuration.filled()
        photoCfg.image = UIImage(
            systemName: "camera.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        )
        photoCfg.baseForegroundColor = .black
        photoCfg.baseBackgroundColor = .white
        photoCfg.cornerStyle = .capsule
        photoShutterButton.configuration = photoCfg
        photoShutterButton.translatesAutoresizingMaskIntoConstraints = false
        photoShutterButton.addTarget(self, action: #selector(didTapClickPictureButton), for: .touchUpInside)
        photoShutterPill.contentView.addSubview(photoShutterButton)

        captureRowStack.axis = .horizontal
        captureRowStack.spacing = 30
        captureRowStack.alignment = .center
        captureRowStack.translatesAutoresizingMaskIntoConstraints = false
        captureRowStack.addArrangedSubview(thumbnailButton)
        captureRowStack.addArrangedSubview(recordButton)
        captureRowStack.addArrangedSubview(photoShutterPill)
        view.addSubview(captureRowStack)

        NSLayoutConstraint.activate([
            thumbnailButton.widthAnchor.constraint(equalToConstant: 48),
            thumbnailButton.heightAnchor.constraint(equalToConstant: 48),

            photoShutterPill.widthAnchor.constraint(equalToConstant: 56),
            photoShutterPill.heightAnchor.constraint(equalToConstant: 56),
            photoShutterButton.topAnchor.constraint(equalTo: photoShutterPill.contentView.topAnchor, constant: 4),
            photoShutterButton.bottomAnchor.constraint(equalTo: photoShutterPill.contentView.bottomAnchor, constant: -4),
            photoShutterButton.leadingAnchor.constraint(equalTo: photoShutterPill.contentView.leadingAnchor, constant: 4),
            photoShutterButton.trailingAnchor.constraint(equalTo: photoShutterPill.contentView.trailingAnchor, constant: -4),

            captureRowStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            captureRowStack.bottomAnchor.constraint(equalTo: bottomDock.topAnchor, constant: -12)
        ])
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
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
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
            lensPill.heightAnchor.constraint(equalToConstant: 42),
            lensStack.leadingAnchor.constraint(equalTo: lensPill.contentView.leadingAnchor, constant: 6),
            lensStack.trailingAnchor.constraint(equalTo: lensPill.contentView.trailingAnchor, constant: -6),
            lensStack.centerYAnchor.constraint(equalTo: lensPill.contentView.centerYAnchor),

            flipPill.widthAnchor.constraint(equalToConstant: 42),
            flipPill.heightAnchor.constraint(equalToConstant: 42),
            flipButton.topAnchor.constraint(equalTo: flipPill.contentView.topAnchor),
            flipButton.bottomAnchor.constraint(equalTo: flipPill.contentView.bottomAnchor),
            flipButton.leadingAnchor.constraint(equalTo: flipPill.contentView.leadingAnchor),
            flipButton.trailingAnchor.constraint(equalTo: flipPill.contentView.trailingAnchor),

            lensRowStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lensRowStack.bottomAnchor.constraint(equalTo: captureRowStack.topAnchor, constant: -12)
        ])

        populateAvailableLensButtons()
    }

    private func populateAvailableLensButtons() {
        for subview in lensStack.arrangedSubviews {
            lensStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        lensWheelButtons.removeAll()

        let available = Set(captureEngine.collectCapabilities().availableLenses.map(\.lens))

        var stops: [(tag: Int, title: String)] = []
        if available.contains(.ultraWide) { stops.append((0, "0.5")) }
        stops.append((1, "1×"))
        stops.append((2, "2×"))
        if available.contains(.telephoto) { stops.append((3, "3×")) }

        for stop in stops {
            let btn = UIButton(type: .system)
            btn.tag = stop.tag
            btn.addTarget(self, action: #selector(didTapFocalStop(_:)), for: .touchUpInside)
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
                btn.heightAnchor.constraint(equalToConstant: 32)
            ])
            styleLensButton(btn, title: stop.title, active: false)
            lensStack.addArrangedSubview(btn)
            lensWheelButtons.append(btn)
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

    // MARK: - Expandable Pro Cinema Controls Drawer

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
            proDrawer.bottomAnchor.constraint(equalTo: lensRowStack.topAnchor, constant: -10),
            proDrawer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            proDrawer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),

            mainStack.topAnchor.constraint(equalTo: proDrawer.contentView.topAnchor, constant: 11),
            mainStack.bottomAnchor.constraint(equalTo: proDrawer.contentView.bottomAnchor, constant: -11),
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

    // MARK: - Gestures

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
            let link = transport.isClientConnected ? "USB LIVE" : (captureEngine.isRecording ? "REC" : "USB READY")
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

    // MARK: - Record Video & Click Picture Actions

    @objc private func didTapRecordButton() {
        impactMedium.impactOccurred()
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait

        if captureEngine.isRecording {
            recordButton.isRecordingActive = false
            recTimerPill.isHidden = true
            captureEngine.stopRecording { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch result {
                    case .success(let thumb):
                        self.notificationFeedback.notificationOccurred(.success)
                        if let thumb { self.updateThumbnail(thumb) }
                        self.showToast("Video Saved to Photos")
                    case .failure(let error):
                        self.notificationFeedback.notificationOccurred(.error)
                        self.showToast("Save Failed: \(error.localizedDescription)")
                    }
                    self.refreshUI()
                }
            }
        } else {
            captureEngine.startRecording(interfaceOrientation: orientation) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch result {
                    case .success:
                        self.recordButton.isRecordingActive = true
                        self.recTimerPill.isHidden = false
                        self.recTimeLabel.text = "00:00"
                    case .failure(let error):
                        self.notificationFeedback.notificationOccurred(.error)
                        self.showToast("Record Error: \(error.localizedDescription)")
                    }
                    self.refreshUI()
                }
            }
        }
    }

    @objc private func didTapClickPictureButton() {
        // If a countdown is already running, cancel it.
        if countdownTimer != nil {
            countdownTimer?.invalidate()
            countdownTimer = nil
            countdownLabel.alpha = 0
            showToast("Timer Cancelled")
            return
        }

        if selfTimerSeconds > 0 {
            startPhotoCountdown(seconds: selfTimerSeconds)
        } else {
            executePhotoCapture()
        }
    }

    private func startPhotoCountdown(seconds: Int) {
        remainingCountdown = seconds
        showCountdownNumber(remainingCountdown)
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.remainingCountdown -= 1
            if self.remainingCountdown > 0 {
                self.showCountdownNumber(self.remainingCountdown)
            } else {
                timer.invalidate()
                self.countdownTimer = nil
                self.countdownLabel.alpha = 0
                self.executePhotoCapture()
            }
        }
    }

    private func showCountdownNumber(_ num: Int) {
        impactLight.impactOccurred()
        countdownLabel.text = "\(num)"
        countdownLabel.alpha = 1.0
        countdownLabel.transform = CGAffineTransform(scaleX: 1.35, y: 1.35)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.72, initialSpringVelocity: 0.7) {
            self.countdownLabel.transform = .identity
        }
    }

    private func executePhotoCapture() {
        impactMedium.impactOccurred()
        animateShutterBlink()

        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        captureEngine.capturePhoto(
            flashMode: photoFlashMode,
            preferProRAW: preferProRAW,
            interfaceOrientation: orientation
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let image):
                    self.notificationFeedback.notificationOccurred(.success)
                    if let image { self.updateThumbnail(image) }
                    let cfg = self.captureEngine.currentConfigSnapshot()
                    let tag: String
                    if self.preferProRAW && self.captureEngine.isProRAWSupported {
                        tag = "ProRAW Photo Saved"
                    } else if cfg.cinematicBlur {
                        tag = String(format: "Cinematic Portrait Saved · ƒ/%.1f", cfg.apertureFStop)
                    } else {
                        tag = "Photo Saved to Photos"
                    }
                    self.showToast(tag)
                case .failure(let error):
                    self.notificationFeedback.notificationOccurred(.error)
                    self.showToast("Photo Error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func animateShutterBlink() {
        shutterFlashView.alpha = 0.85
        UIView.animate(withDuration: 0.14) {
            self.shutterFlashView.alpha = 0.0
        }
    }

    private func updateThumbnail(_ image: UIImage) {
        thumbnailButton.setImage(image, for: .normal)
        thumbnailButton.transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.8) {
            self.thumbnailButton.transform = .identity
        }
    }

    @objc private func didTapThumbnail() {
        impactLight.impactOccurred()
        if let url = URL(string: "photos-redirect://"), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        } else {
            showToast("Captures are saved in your Photos app")
        }
    }

    @objc private func didTapCinematicBlurToggle() {
        impactLight.impactOccurred()
        let cfg = captureEngine.currentConfigSnapshot()
        let nextEnabled = !cfg.cinematicBlur

        if nextEnabled {
            updateBlurredPreviewLayout()
            blurredPreviewLayer.isHidden = false
        } else {
            blurredPreviewLayer.isHidden = true
            flushBlurredPreviewLayer()
        }

        captureEngine.applyVideoConfig(VideoConfigPayload(cinematicBlur: nextEnabled)) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let updated = self.captureEngine.currentConfigSnapshot()
                self.showToast(
                    updated.cinematicBlur
                        ? String(format: "Cinematic Blur ON · ƒ/%.1f", updated.apertureFStop)
                        : "Cinematic Blur OFF"
                )
                self.syncProDrawerControls()
                self.refreshUI()
            }
        }
    }

    @objc private func didTapProRAWToggle() {
        selectionFeedback.selectionChanged()
        if !captureEngine.isProRAWSupported {
            preferProRAW = false
            showToast("ProRAW requires iPhone 12 Pro+ in Photo/HEVC mode")
        } else {
            preferProRAW.toggle()
            showToast(preferProRAW ? "Apple ProRAW ON" : "Apple ProRAW OFF (HEIF)")
        }
        rebuildMoreMenu()
        refreshUI()
    }

    // MARK: - Native iOS Pull-Down Menus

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

        let flashOptions: [(String, AVCaptureDevice.FlashMode)] = [
            ("Photo Flash: Off", .off),
            ("Photo Flash: Auto", .auto),
            ("Photo Flash: On", .on)
        ]
        let flashMenu = UIMenu(
            title: "Photo Flash",
            image: UIImage(systemName: photoFlashMode == .off ? "bolt.slash" : "bolt.fill"),
            children: flashOptions.map { (title, mode) in
                UIAction(title: title, state: photoFlashMode == mode ? .on : .off) { [weak self] _ in
                    self?.selectionFeedback.selectionChanged()
                    self?.photoFlashMode = mode
                    self?.rebuildMoreMenu()
                }
            }
        )

        let timerOptions: [(String, Int)] = [
            ("Self-Timer: Off", 0),
            ("Self-Timer: 3 Seconds", 3),
            ("Self-Timer: 10 Seconds", 10)
        ]
        let timerMenu = UIMenu(
            title: "Photo Self-Timer",
            image: UIImage(systemName: "timer"),
            children: timerOptions.map { (title, sec) in
                UIAction(title: title, state: selfTimerSeconds == sec ? .on : .off) { [weak self] _ in
                    self?.selectionFeedback.selectionChanged()
                    self?.selfTimerSeconds = sec
                    self?.rebuildMoreMenu()
                }
            }
        )

        let micAction = UIAction(
            title: cfg.audioEnabled ? "48 kHz Mic Audio: ON" : "48 kHz Mic Audio: MUTED",
            image: UIImage(systemName: cfg.audioEnabled ? "mic.fill" : "mic.slash.fill")
        ) { [weak self] _ in
            guard let self else { return }
            self.selectionFeedback.selectionChanged()
            self.captureEngine.applyAudioConfig(AudioConfigPayload(enabled: !cfg.audioEnabled, sampleRate: nil, channels: nil)) { _ in
                DispatchQueue.main.async { self.rebuildMoreMenu(); self.refreshUI() }
            }
        }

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
            let gravity: AVLayerVideoGravity = self.isFillPreview ? .resizeAspectFill : .resizeAspect
            self.previewLayer?.videoGravity = gravity
            self.blurredPreviewLayer.videoGravity = gravity
            self.rebuildMoreMenu()
        }

        let proRawSupported = captureEngine.isProRAWSupported
        let proRawAction = UIAction(
            title: proRawSupported
                ? (preferProRAW ? "Apple ProRAW (DNG): ON" : "Apple ProRAW (DNG): OFF")
                : "Apple ProRAW (iPhone Pro Only)",
            image: UIImage(systemName: "camera.aperture"),
            attributes: proRawSupported ? [] : [.disabled],
            state: (preferProRAW && proRawSupported) ? .on : .off
        ) { [weak self] _ in
            self?.didTapProRAWToggle()
        }

        let idrAction = UIAction(
            title: "Send Keyframe (IDR)",
            image: UIImage(systemName: "bolt.horizontal.circle")
        ) { [weak self] _ in
            self?.impactLight.impactOccurred()
            self?.captureEngine.requestKeyframe(discontinuity: false)
        }

        moreMenuButton.menu = UIMenu(title: "Pro Camera Tools", children: [
            proRawAction,
            flashMenu,
            timerMenu,
            micAction,
            stabMenu,
            guideMenu,
            gridAction,
            levelAction,
            previewScaleAction,
            idrAction
        ])
    }

    // MARK: - Other Actions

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

    @objc private func didTapFocalStop(_ sender: UIButton) {
        selectionFeedback.selectionChanged()
        let current = captureEngine.currentConfigSnapshot()

        switch sender.tag {
        case 0:
            lastBackLens = .ultraWide
            captureEngine.applyVideoConfig(VideoConfigPayload(lens: .ultraWide, zoomFactor: 1.0)) { [weak self] _ in
                DispatchQueue.main.async { self?.updateBlurredPreviewLayout(); self?.syncProDrawerControls(); self?.rebuildFormatMenu(); self?.refreshUI() }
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
                DispatchQueue.main.async { self?.updateBlurredPreviewLayout(); self?.syncProDrawerControls(); self?.rebuildFormatMenu(); self?.refreshUI() }
            }
        case 2:
            lastBackLens = .wide
            wideFocalIndex = 0
            captureEngine.applyVideoConfig(VideoConfigPayload(lens: .wide, zoomFactor: 2.0)) { [weak self] _ in
                DispatchQueue.main.async { self?.updateBlurredPreviewLayout(); self?.syncProDrawerControls(); self?.rebuildFormatMenu(); self?.refreshUI() }
            }
        case 3:
            lastBackLens = .telephoto
            captureEngine.applyVideoConfig(VideoConfigPayload(lens: .telephoto, zoomFactor: 1.0)) { [weak self] _ in
                DispatchQueue.main.async { self?.updateBlurredPreviewLayout(); self?.syncProDrawerControls(); self?.rebuildFormatMenu(); self?.refreshUI() }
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
                self?.updateBlurredPreviewLayout()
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
        activeProTab = ProTab(rawValue: proSegmentedControl.selectedSegmentIndex) ?? .blur
        syncProDrawerControls()
    }

    @objc private func didTapShutter180Toggle() {
        impactLight.impactOccurred()
        let cfg = captureEngine.currentConfigSnapshot()
        if activeProTab == .blur {
            let nextStudio = !cfg.studioLight
            if !cfg.cinematicBlur && nextStudio {
                updateBlurredPreviewLayout()
                blurredPreviewLayer.isHidden = false
            }
            captureEngine.applyVideoConfig(
                VideoConfigPayload(cinematicBlur: cfg.cinematicBlur || nextStudio, studioLight: nextStudio)
            ) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.showToast(nextStudio ? "Studio Light ON · Subject Pop" : "Studio Light OFF")
                    self?.syncProDrawerControls()
                    self?.refreshUI()
                }
            }
        } else {
            captureEngine.applyVideoConfig(VideoConfigPayload(shutterAngle180: !cfg.shutterAngle180)) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.syncProDrawerControls()
                    self?.refreshUI()
                }
            }
        }
    }

    @objc private func didTapProAutoLockToggle() {
        impactLight.impactOccurred()
        let readout = captureEngine.snapshotSensorReadout()
        switch activeProTab {
        case .blur:
            didTapCinematicBlurToggle()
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
        case .blur:
            let fStop = Double((proPrimarySlider.value * 10.0).rounded() / 10.0)
            proPrimaryLabel.text = String(format: "Aperture ƒ/%.1f  ·  %@", fStop, blurStrengthLabel(for: fStop))
            if blurredPreviewLayer.isHidden && !isBlackoutActive {
                updateBlurredPreviewLayout()
                blurredPreviewLayer.isHidden = false
            }
            captureEngine.applyVideoConfig(VideoConfigPayload(cinematicBlur: true, apertureFStop: fStop)) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.styleMiniCapsule(self.proModeButton, title: "ON", active: true)
                    self.configureDockTextButton(self.blurButton, title: String(format: "ƒ%.1f", fStop), active: true)
                }
            }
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
        case .blur:
            break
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

    private func blurStrengthLabel(for fStop: Double) -> String {
        switch fStop {
        case ..<2.0:  return "Max Bokeh"
        case ..<3.2:  return "Cinema"
        case ..<6.0:  return "Natural"
        case ..<10.5: return "Soft"
        default:      return "Subtle"
        }
    }

    private func syncProDrawerControls() {
        let readout = captureEngine.snapshotSensorReadout()
        let ranges = captureEngine.activeSensorRanges()

        switch activeProTab {
        case .blur:
            shutter180Button.isHidden = false
            proSecondaryStack.isHidden = true
            rackFocusRow.isHidden = true
            styleMiniCapsule(shutter180Button, title: "Studio", active: readout.config.studioLight)
            styleMiniCapsule(proModeButton, title: readout.config.cinematicBlur ? "ON" : "OFF", active: readout.config.cinematicBlur)

            proPrimarySlider.minimumValue = 1.4
            proPrimarySlider.maximumValue = 16.0
            let fStop = max(1.4, min(16.0, readout.config.apertureFStop))
            proPrimarySlider.value = Float(fStop)
            proPrimaryLabel.text = String(format: "Aperture ƒ/%.1f  ·  %@", fStop, blurStrengthLabel(for: fStop))

        case .exposure:
            let mode = readout.exposureMode
            shutter180Button.isHidden = false
            rackFocusRow.isHidden = true
            styleMiniCapsule(shutter180Button, title: "180°", active: readout.config.shutterAngle180)
            styleMiniCapsule(proModeButton, title: mode.rawValue.uppercased(), active: mode != .auto)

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
            let mode = readout.focusMode
            shutter180Button.isHidden = true
            proSecondaryStack.isHidden = true
            rackFocusRow.isHidden = false
            styleMiniCapsule(proModeButton, title: mode.rawValue.uppercased(), active: mode != .auto)
            proPrimarySlider.minimumValue = 0.0
            proPrimarySlider.maximumValue = 1.0
            proPrimarySlider.value = max(0.0, min(1.0, readout.lensPosition))
            proPrimaryLabel.text = String(format: "Optical Focus %.2f", proPrimarySlider.value)

        case .whiteBalance:
            let mode = readout.whiteBalanceMode
            shutter180Button.isHidden = true
            rackFocusRow.isHidden = true
            proSecondaryStack.isHidden = false
            styleMiniCapsule(proModeButton, title: mode.rawValue.uppercased(), active: mode != .auto)
            proPrimarySlider.minimumValue = 2500
            proPrimarySlider.maximumValue = 9000
            proPrimarySlider.value = max(2500, min(9000, readout.tempKelvin))
            proPrimaryLabel.text = String(format: "Temperature %.0f K", proPrimarySlider.value)

            proSecondarySlider.minimumValue = -100
            proSecondarySlider.maximumValue = 100
            proSecondarySlider.value = max(-100, min(100, readout.tint))
            proSecondaryLabel.text = String(format: "Tint %+.0f", proSecondarySlider.value)
        }
    }

    // MARK: - OLED Blackout Mode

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
                self.blurredPreviewLayer.isHidden = true
                self.flushBlurredPreviewLayer()
                self.gridLayer.isHidden = true
                self.scopeMaskLayer.isHidden = true
                self.scopeBorderLayer.isHidden = true
                self.topBarStack.isHidden = true
                self.audioMeterPill.isHidden = true
                self.recTimerPill.isHidden = true
                self.lockBadge.isHidden = true
                self.telemetryCard.isHidden = true
                self.proDrawer.isHidden = true
                self.lensRowStack.isHidden = true
                self.captureRowStack.isHidden = true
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
                let blurOn = self.captureEngine.currentConfigSnapshot().cinematicBlur
                self.blurredPreviewLayer.isHidden = !blurOn
                self.gridLayer.isHidden = !self.isGridVisible
                self.topBarStack.isHidden = false
                self.audioMeterPill.isHidden = false
                self.recTimerPill.isHidden = !self.captureEngine.isRecording
                self.telemetryCard.isHidden = !self.isTelemetryExpanded
                self.proDrawer.isHidden = !self.isProDrawerOpen
                self.lensRowStack.isHidden = false
                self.captureRowStack.isHidden = false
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
        updateBlurredPreviewLayout()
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

    // MARK: - Timers, Audio VU Meter & Live UI Sync

    private func startTimers() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.sendTelemetryNow()
            if !self.isBlackoutActive {
                self.refreshUI()
            }
        }

        // Lightweight 15 Hz timer for smooth Audio VU meter & live REC 00:00 clock (idle in blackout).
        meterAndRecTimer?.invalidate()
        meterAndRecTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            guard let self, !self.isBlackoutActive else { return }
            let cfg = self.captureEngine.currentConfigSnapshot()
            self.audioMeterView.update(level: self.captureEngine.currentAudioLevel, muted: !cfg.audioEnabled)
            if self.captureEngine.isRecording {
                let sec = Int(self.captureEngine.recordingDurationSec)
                let mins = sec / 60
                let rem = sec % 60
                self.recTimeLabel.text = String(format: "%02d:%02d", mins, rem)
                self.recDot.alpha = (Int(self.captureEngine.recordingDurationSec * 2) % 2 == 0) ? 1.0 : 0.3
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
            cinematicBlur: sensor.config.cinematicBlur,
            apertureFStop: sensor.config.apertureFStop,
            studioLight: sensor.config.studioLight,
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

        // Keep live blurred viewfinder layer synchronized with both local taps and remote PC commands.
        if !t.cinematicBlur && !blurredPreviewLayer.isHidden {
            blurredPreviewLayer.isHidden = true
            flushBlurredPreviewLayer()
        } else if t.cinematicBlur && blurredPreviewLayer.isHidden {
            updateBlurredPreviewLayout()
            blurredPreviewLayer.isHidden = false
        }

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

        // 4. Audio meter mic tint & REC pill
        audioMeterIcon.image = UIImage(
            systemName: t.audioEnabled ? "mic.fill" : "mic.slash.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        audioMeterIcon.tintColor = t.audioEnabled ? .systemTeal : UIColor.white.withAlphaComponent(0.45)
        recTimerPill.isHidden = !captureEngine.isRecording
        recordButton.isRecordingActive = captureEngine.isRecording

        // 5. AE/AF Lock / 180° Shutter Badge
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

        // 6. Expanded Telemetry Card
        if isTelemetryExpanded {
            let audioStr = t.audioEnabled ? "\(t.audioSampleRate / 1000)kHz PCM" : "Muted"
            let blurStr = t.cinematicBlur
                ? String(format: "ƒ/%.1f%@", t.apertureFStop, t.studioLight ? " + Studio" : "")
                : "Off"
            telemetryTextLabel.text = String(
                format: "USB Loopback : 127.0.0.1:%d\nCinema Feed  : %dx%d @ %dfps %@ (%@)\nBokeh Blur   : %@  |  Stab %@  |  Zoom %.2fx\nThroughput   : %.1f Mbps  |  Sent %llu  |  Drop %llu\nAudio Stream : %@ (%llu pkts)\nSensor Live  : ISO %.0f · %@ · %dK · Foc %.2f\nThermal      : %@",
                transport.port,
                t.width, t.height, t.fps, t.encoding.rawValue.uppercased(), t.colorProfile.rawValue,
                blurStr, t.stabilization.rawValue, t.zoomFactor,
                t.estimatedBitrateMbps, t.sentVideoFrames, t.droppedVideoFrames,
                audioStr, t.sentAudioPackets,
                t.currentISO, formatShutter(t.currentShutterSec), Int(t.currentTempKelvin.rounded()), t.currentLensPosition,
                t.thermalState.uppercased()
            )
        }

        // 7. iPhone 15 Pro Optical Focal Wheel & Flip Button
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

        // 8. Bottom Utility Dock Icons
        configureDockIconButton(
            torchButton,
            symbol: t.torchActive ? "flashlight.on.fill" : "flashlight.off.fill",
            tint: t.torchActive ? .black : .white,
            highlightedBg: t.torchActive ? .systemYellow : nil
        )
        let blurTitle = t.cinematicBlur ? String(format: "ƒ%.1f", t.apertureFStop) : "ƒ"
        configureDockTextButton(blurButton, title: blurTitle, active: t.cinematicBlur)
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
            if self.captureEngine.isRecording {
                self.captureEngine.stopRecording { _ in }
            }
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
            topBarStack, audioMeterPill, recTimerPill, lockBadge, telemetryCard, proDrawer, lensRowStack, captureRowStack, bottomDock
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
