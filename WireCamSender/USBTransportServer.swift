import Foundation
import Network
import CoreMedia
import os

// MARK: - Transport Delegate & Stats

public enum USBTransportState: Equatable, Sendable {
    case stopped
    case listening(port: UInt16)
    case connected(port: UInt16)
    case failed(String)
}

public struct USBTransportMetrics: Sendable {
    public let sentVideoFrames: UInt64
    public let droppedVideoFrames: UInt64
    public let sentAudioPackets: UInt64
    public let estimatedBitrateMbps: Double
}

public protocol USBTransportServerDelegate: AnyObject {
    func usbTransport(_ server: USBTransportServer, didChangeState state: USBTransportState)
    func usbTransport(_ server: USBTransportServer, didReceiveCommand command: ControlCommandEnvelope)
    func usbTransportDidDropVideoFrame(_ server: USBTransportServer)
}

// MARK: - USB Loopback TCP Server (usbmuxd Tunnel Endpoint)

/// Lightweight localhost TCP server bound exclusively to `127.0.0.1:<port>` for Apple `usbmuxd`
/// USB tunneling. Uses non-blocking frame-drop backpressure so camera capture never stalls.
public final class USBTransportServer {

    public weak var delegate: USBTransportServerDelegate?
    public let port: UInt16

    private let transportQueue = DispatchQueue(
        label: "com.wirecam.usb.transport",
        qos: .userInteractive
    )

    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private let streamParser = InboundPacketStreamParser()
    private var isStarted = false
    private var pendingRestartWorkItem: DispatchWorkItem?

    // Lock-protected hot-path state shared with capture/encoder threads for zero-blocking drops.
    private var lock = os_unfair_lock()
    private var _isConnected: Bool = false
    private var _inFlightVideoFrames: Int = 0
    private var _inFlightAudioPackets: Int = 0
    private var _videoSequence: UInt32 = 0
    private var _audioSequence: UInt32 = 0
    private var _telemetrySequence: UInt32 = 0
    private var _heartbeatSequence: UInt32 = 0

    // Telemetry metrics (lock-protected)
    private var _sentVideoFrames: UInt64 = 0
    private var _droppedVideoFrames: UInt64 = 0
    private var _sentAudioPackets: UInt64 = 0
    private var _windowBytesSent: UInt64 = 0
    private var _windowStartTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var _lastBitrateMbps: Double = 0.0

    /// Maximum queued video frames waiting on USB socket write completion.
    /// Tight bounds guarantee deterministic low latency (drop rather than buffer).
    private let maxInFlightCompressedVideo = 2
    private let maxInFlightRawVideo = 1
    private let maxInFlightAudio = 8

    public init(port: UInt16 = WireProtocol.defaultTCPPort) {
        self.port = port
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    public func start() {
        transportQueue.async { [weak self] in
            guard let self else { return }
            self.isStarted = true
            self.setupListenerLocked()
        }
    }

    /// Re-verifies listener health (e.g. after returning from iOS background / lock screen).
    public func ensureListening() {
        transportQueue.async { [weak self] in
            guard let self, self.isStarted else { return }
            if self.listener == nil {
                self.setupListenerLocked()
            }
        }
    }

    public func stop() {
        transportQueue.async { [weak self] in
            guard let self else { return }
            self.isStarted = false
            self.pendingRestartWorkItem?.cancel()
            self.pendingRestartWorkItem = nil
            self.teardownActiveConnection(notifyListening: false)
            self.listener?.stateUpdateHandler = nil
            self.listener?.newConnectionHandler = nil
            self.listener?.cancel()
            self.listener = nil
            self.notifyState(.stopped)
        }
    }

    // MARK: - Fast Lock-Protected Checks & Sequence Generators

    public var isClientConnected: Bool {
        os_unfair_lock_lock(&lock)
        let connected = _isConnected
        os_unfair_lock_unlock(&lock)
        return connected
    }

    /// Pre-flight backpressure check so `CameraCaptureEngine` can skip copying raw pixel buffers
    /// when the USB socket is saturated.
    public func canAcceptVideoFrame(isRaw: Bool) -> Bool {
        os_unfair_lock_lock(&lock)
        let limit = isRaw ? maxInFlightRawVideo : maxInFlightCompressedVideo
        let ok = _isConnected && (_inFlightVideoFrames < limit)
        os_unfair_lock_unlock(&lock)
        return ok
    }

    public func recordExternalVideoDrop() {
        os_unfair_lock_lock(&lock)
        _droppedVideoFrames &+= 1
        os_unfair_lock_unlock(&lock)
        delegate?.usbTransportDidDropVideoFrame(self)
    }

    public func nextVideoSequence() -> UInt32 {
        os_unfair_lock_lock(&lock)
        let seq = _videoSequence
        _videoSequence &+= 1
        os_unfair_lock_unlock(&lock)
        return seq
    }

    public func nextAudioSequence() -> UInt32 {
        os_unfair_lock_lock(&lock)
        let seq = _audioSequence
        _audioSequence &+= 1
        os_unfair_lock_unlock(&lock)
        return seq
    }

    public func snapshotMetrics() -> USBTransportMetrics {
        let now = CFAbsoluteTimeGetCurrent()
        os_unfair_lock_lock(&lock)
        let elapsed = now - _windowStartTime
        if elapsed >= 0.5 {
            _lastBitrateMbps = (Double(_windowBytesSent) * 8.0) / (elapsed * 1_000_000.0)
            _windowBytesSent = 0
            _windowStartTime = now
        }
        let metrics = USBTransportMetrics(
            sentVideoFrames: _sentVideoFrames,
            droppedVideoFrames: _droppedVideoFrames,
            sentAudioPackets: _sentAudioPackets,
            estimatedBitrateMbps: _lastBitrateMbps
        )
        os_unfair_lock_unlock(&lock)
        return metrics
    }

    // MARK: - Outbound Packet Transmission (Non-Blocking)

    /// Attempts to transmit a framed video packet without blocking.
    /// Drops immediately if the USB socket has reached the in-flight frame cap.
    @discardableResult
    public func sendVideoPacket(_ packet: Data, isRaw: Bool) -> Bool {
        let limit = isRaw ? maxInFlightRawVideo : maxInFlightCompressedVideo

        os_unfair_lock_lock(&lock)
        guard _isConnected else {
            os_unfair_lock_unlock(&lock)
            return false
        }
        if _inFlightVideoFrames >= limit {
            _droppedVideoFrames &+= 1
            os_unfair_lock_unlock(&lock)
            delegate?.usbTransportDidDropVideoFrame(self)
            return false
        }
        _inFlightVideoFrames += 1
        os_unfair_lock_unlock(&lock)

        let byteCount = UInt64(packet.count)
        transportQueue.async { [weak self] in
            guard let self else { return }
            guard let conn = self.activeConnection, conn.state == .ready else {
                self.decrementInFlightVideo(bytesSent: 0, succeeded: false)
                return
            }

            conn.send(content: packet, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if let error {
                    self.decrementInFlightVideo(bytesSent: 0, succeeded: false)
                    self.handleConnectionError(error, for: conn)
                } else {
                    self.decrementInFlightVideo(bytesSent: byteCount, succeeded: true)
                }
            })
        }
        return true
    }

    /// Transmits a framed 48kHz PCM audio packet. Drops only if the audio backlog exceeds `maxInFlightAudio`.
    @discardableResult
    public func sendAudioPacket(_ packet: Data) -> Bool {
        os_unfair_lock_lock(&lock)
        guard _isConnected else {
            os_unfair_lock_unlock(&lock)
            return false
        }
        if _inFlightAudioPackets >= maxInFlightAudio {
            os_unfair_lock_unlock(&lock)
            return false
        }
        _inFlightAudioPackets += 1
        os_unfair_lock_unlock(&lock)

        let byteCount = UInt64(packet.count)
        transportQueue.async { [weak self] in
            guard let self else { return }
            guard let conn = self.activeConnection, conn.state == .ready else {
                self.decrementInFlightAudio(bytesSent: 0, succeeded: false)
                return
            }

            conn.send(content: packet, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if let error {
                    self.decrementInFlightAudio(bytesSent: 0, succeeded: false)
                    self.handleConnectionError(error, for: conn)
                } else {
                    self.decrementInFlightAudio(bytesSent: byteCount, succeeded: true)
                }
            })
        }
        return true
    }

    /// Sends a JSON telemetry / ACK / capabilities / event envelope over stream type `0x21`.
    public func sendTelemetry(_ envelope: TelemetryEnvelope) {
        guard isClientConnected else { return }
        guard let jsonData = try? ControlCodec.encodeEnvelope(envelope) else { return }

        os_unfair_lock_lock(&lock)
        let seq = _telemetrySequence
        _telemetrySequence &+= 1
        os_unfair_lock_unlock(&lock)

        let hostPTS = CMClockGetTime(CMClockGetHostTimeClock())
        let packet = PacketFramer.makePacket(
            streamType: .telemetryJSON,
            flags: [],
            sequenceNumber: seq,
            pts: hostPTS,
            payload: jsonData
        )
        sendControlOrHeartbeatPacket(packet)
    }

    private func sendHeartbeatPong(echoPayload: Data, pts: CMTime) {
        os_unfair_lock_lock(&lock)
        let seq = _heartbeatSequence
        _heartbeatSequence &+= 1
        os_unfair_lock_unlock(&lock)

        let packet = PacketFramer.makePacket(
            streamType: .heartbeat,
            flags: [],
            sequenceNumber: seq,
            pts: pts,
            payload: echoPayload
        )
        sendControlOrHeartbeatPacket(packet)
    }

    private func sendControlOrHeartbeatPacket(_ packet: Data) {
        let byteCount = UInt64(packet.count)
        transportQueue.async { [weak self] in
            guard let self, let conn = self.activeConnection, conn.state == .ready else { return }
            conn.send(content: packet, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if let error {
                    self.handleConnectionError(error, for: conn)
                } else {
                    os_unfair_lock_lock(&self.lock)
                    self._windowBytesSent &+= byteCount
                    os_unfair_lock_unlock(&self.lock)
                }
            })
        }
    }

    // MARK: - Internal Listener & Connection Management

    private func setupListenerLocked() {
        pendingRestartWorkItem?.cancel()
        pendingRestartWorkItem = nil

        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            notifyState(.failed("Invalid TCP port \(port)"))
            return
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true                // Disable Nagle's algorithm for minimal latency.
        tcpOptions.enableKeepalive = true        // Detect dead USB cable quickly.
        tcpOptions.keepaliveIdle = 2             // Seconds before first probe.
        tcpOptions.keepaliveInterval = 1         // Seconds between probes.
        tcpOptions.keepaliveCount = 3            // Probes before declaring disconnect.
        tcpOptions.connectionTimeout = 5

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        // Bind strictly to IPv4 loopback (127.0.0.1) so ONLY Apple usbmuxd over USB can reach it.
        // This also prevents triggering the iOS Local Network permission dialog.
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: nwPort
        )

        do {
            let newListener = try NWListener(using: params)
            self.listener = newListener

            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self, self.listener === newListener else { return }
                switch state {
                case .ready:
                    if !self.isClientConnected {
                        self.notifyState(.listening(port: self.port))
                    }
                case .failed(let error):
                    self.teardownActiveConnection(notifyListening: false)
                    self.listener?.cancel()
                    self.listener = nil
                    self.notifyState(.failed("Listener failed: \(error.localizedDescription)"))
                    self.scheduleListenerRestart()
                case .cancelled:
                    break
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] incoming in
                self?.acceptConnection(incoming)
            }

            newListener.start(queue: transportQueue)
        } catch {
            notifyState(.failed("Unable to bind 127.0.0.1:\(port): \(error.localizedDescription)"))
            scheduleListenerRestart()
        }
    }

    private func scheduleListenerRestart() {
        guard isStarted else { return }
        pendingRestartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isStarted else { return }
            self.setupListenerLocked()
        }
        pendingRestartWorkItem = item
        transportQueue.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func acceptConnection(_ connection: NWConnection) {
        // Replace any stale connection cleanly so rapid PC reconnects always succeed immediately.
        if activeConnection != nil {
            teardownActiveConnection(notifyListening: false)
        }

        activeConnection = connection
        streamParser.reset()

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.activeConnection === connection else { return }
            switch state {
            case .ready:
                os_unfair_lock_lock(&self.lock)
                self._isConnected = true
                self._inFlightVideoFrames = 0
                self._inFlightAudioPackets = 0
                self._sentVideoFrames = 0
                self._droppedVideoFrames = 0
                self._sentAudioPackets = 0
                self._windowBytesSent = 0
                self._windowStartTime = CFAbsoluteTimeGetCurrent()
                self._lastBitrateMbps = 0
                os_unfair_lock_unlock(&self.lock)

                self.notifyState(.connected(port: self.port))
                self.receiveNextChunk(on: connection)

            case .failed, .cancelled:
                self.teardownActiveConnection(notifyListening: true)

            default:
                break
            }
        }

        connection.start(queue: transportQueue)
    }

    private func receiveNextChunk(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.activeConnection === connection else { return }

            if let data, !data.isEmpty {
                do {
                    let packets = try self.streamParser.append(data)
                    for (header, payload) in packets {
                        self.handleInboundPacket(header: header, payload: payload)
                    }
                } catch {
                    // Malformed framing from client; reset socket cleanly.
                    self.teardownActiveConnection(notifyListening: true)
                    return
                }
            }

            if let error {
                self.handleConnectionError(error, for: connection)
                return
            }

            if isComplete {
                self.teardownActiveConnection(notifyListening: true)
                return
            }

            self.receiveNextChunk(on: connection)
        }
    }

    private func handleInboundPacket(header: WirePacketHeader, payload: Data) {
        switch header.streamType {
        case .controlJSON:
            do {
                let command = try ControlCodec.decodeCommand(from: payload)
                delegate?.usbTransport(self, didReceiveCommand: command)
            } catch {
                sendTelemetry(.ack(id: nil, ok: false, error: "Invalid JSON command: \(error.localizedDescription)"))
            }

        case .heartbeat:
            let pts = CMTime(value: header.ptsValue, timescale: header.ptsTimescale)
            sendHeartbeatPong(echoPayload: payload, pts: pts)

        default:
            break
        }
    }

    private func handleConnectionError(_ error: NWError, for connection: NWConnection) {
        transportQueue.async { [weak self, weak connection] in
            guard let self, let connection, self.activeConnection === connection else { return }
            self.teardownActiveConnection(notifyListening: true)
        }
    }

    private func teardownActiveConnection(notifyListening: Bool) {
        if let conn = activeConnection {
            conn.stateUpdateHandler = nil
            conn.cancel()
            activeConnection = nil
        }
        streamParser.reset()

        os_unfair_lock_lock(&lock)
        _isConnected = false
        _inFlightVideoFrames = 0
        _inFlightAudioPackets = 0
        os_unfair_lock_unlock(&lock)

        if notifyListening && isStarted && listener != nil {
            notifyState(.listening(port: port))
        }
    }

    private func decrementInFlightVideo(bytesSent: UInt64, succeeded: Bool) {
        os_unfair_lock_lock(&lock)
        _inFlightVideoFrames = max(0, _inFlightVideoFrames - 1)
        if succeeded {
            _sentVideoFrames &+= 1
            _windowBytesSent &+= bytesSent
        }
        os_unfair_lock_unlock(&lock)
    }

    private func decrementInFlightAudio(bytesSent: UInt64, succeeded: Bool) {
        os_unfair_lock_lock(&lock)
        _inFlightAudioPackets = max(0, _inFlightAudioPackets - 1)
        if succeeded {
            _sentAudioPackets &+= 1
            _windowBytesSent &+= bytesSent
        }
        os_unfair_lock_unlock(&lock)
    }

    private func notifyState(_ state: USBTransportState) {
        delegate?.usbTransport(self, didChangeState: state)
    }
}
