import Foundation
import CoreMedia
import CoreVideo

// MARK: - Wire Protocol Constants

public enum WireProtocol {
    /// ASCII "WCM1" transmitted in exact byte order [0x57, 0x43, 0x4D, 0x31].
    public static let magicBytes: (UInt8, UInt8, UInt8, UInt8) = (0x57, 0x43, 0x4D, 0x31)
    public static let version: UInt8 = 0x01
    public static let headerByteSize: Int = 32
    public static let rawSubheaderByteSize: Int = 16
    /// Maximum allowed inbound control packet payload from PC (256 KiB).
    public static let maxInboundPayloadBytes: Int = 256 * 1024
    /// Default TCP loopback port tunneled over Apple usbmuxd.
    public static let defaultTCPPort: UInt16 = 23456
    /// 4-byte Annex-B start code.
    public static let annexBStartCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
}

// MARK: - Stream Types & Flags

public enum WireStreamType: UInt8, Sendable {
    case videoH264     = 0x01
    case videoHEVC     = 0x02
    case videoRawNV12  = 0x03
    case videoRawBGRA  = 0x04
    case audioPCM      = 0x10
    case controlJSON   = 0x20
    case telemetryJSON = 0x21
    case heartbeat     = 0xFF
}

public struct WirePacketFlags: OptionSet, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    /// Video frame is an IDR / sync keyframe.
    public static let keyframe      = WirePacketFlags(rawValue: 1 << 0)
    /// Annex-B parameter sets (SPS/PPS or VPS/SPS/PPS) are prepended to this payload.
    public static let codecConfig   = WirePacketFlags(rawValue: 1 << 1)
    /// Preceding frame(s) were dropped or capture restarted; receiver should reset decoder/jitter state.
    public static let discontinuity = WirePacketFlags(rawValue: 1 << 2)
    /// Payload begins with a 16-byte `RawVideoSubheader`.
    public static let rawSubheader  = WirePacketFlags(rawValue: 1 << 3)
    /// Audio PCM payload is 2-channel stereo interleaved (when unset: 1-channel mono).
    public static let audioStereo   = WirePacketFlags(rawValue: 1 << 4)
}

public enum RawVideoColorSpace: UInt8, Sendable {
    case rec709VideoRange = 0
    case rec709FullRange  = 1
    case rec2020OrP3      = 2
}

public enum RawVideoPixelFormat: UInt8, Sendable {
    case nv12VideoRange = 1 // kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ('420v')
    case nv12FullRange  = 2 // kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ('420f')
    case bgra32         = 3 // kCVPixelFormatType_32BGRA ('BGRA')
}

// MARK: - Fixed 32-Byte Packet Header

public struct WirePacketHeader: Sendable {
    public let version: UInt8
    public let streamType: WireStreamType
    public let flags: WirePacketFlags
    public let sequenceNumber: UInt32
    public let payloadLength: UInt32
    public let ptsValue: Int64
    public let ptsTimescale: Int32
    public let reserved: UInt32

    public init(
        streamType: WireStreamType,
        flags: WirePacketFlags = [],
        sequenceNumber: UInt32,
        payloadLength: UInt32,
        pts: CMTime,
        reserved: UInt32 = 0
    ) {
        self.version = WireProtocol.version
        self.streamType = streamType
        self.flags = flags
        self.sequenceNumber = sequenceNumber
        self.payloadLength = payloadLength
        if pts.isValid && !pts.isIndefinite {
            self.ptsValue = pts.value
            self.ptsTimescale = pts.timescale
        } else {
            self.ptsValue = 0
            self.ptsTimescale = 0
        }
        self.reserved = reserved
    }

    public init?(parsing bytes: UnsafeRawBufferPointer) {
        guard bytes.count >= WireProtocol.headerByteSize else { return nil }
        guard bytes[0] == WireProtocol.magicBytes.0,
              bytes[1] == WireProtocol.magicBytes.1,
              bytes[2] == WireProtocol.magicBytes.2,
              bytes[3] == WireProtocol.magicBytes.3 else {
            return nil
        }

        let version = bytes[4]
        guard version == WireProtocol.version else { return nil }
        guard let streamType = WireStreamType(rawValue: bytes[5]) else { return nil }

        let flagsRaw = Self.readUInt16LE(bytes, offset: 6)
        let seq = Self.readUInt32LE(bytes, offset: 8)
        let length = Self.readUInt32LE(bytes, offset: 12)
        let ptsVal = Int64(bitPattern: Self.readUInt64LE(bytes, offset: 16))
        let ptsScale = Int32(bitPattern: Self.readUInt32LE(bytes, offset: 24))
        let reserved = Self.readUInt32LE(bytes, offset: 28)

        self.version = version
        self.streamType = streamType
        self.flags = WirePacketFlags(rawValue: flagsRaw)
        self.sequenceNumber = seq
        self.payloadLength = length
        self.ptsValue = ptsVal
        self.ptsTimescale = ptsScale
        self.reserved = reserved
    }

    /// Writes the 32-byte header directly into `dst` (must have >= 32 bytes available).
    public func write(to dst: UnsafeMutableRawPointer) {
        let p = dst.assumingMemoryBound(to: UInt8.self)
        p[0] = WireProtocol.magicBytes.0
        p[1] = WireProtocol.magicBytes.1
        p[2] = WireProtocol.magicBytes.2
        p[3] = WireProtocol.magicBytes.3
        p[4] = version
        p[5] = streamType.rawValue
        Self.writeUInt16LE(flags.rawValue, to: p, offset: 6)
        Self.writeUInt32LE(sequenceNumber, to: p, offset: 8)
        Self.writeUInt32LE(payloadLength, to: p, offset: 12)
        Self.writeUInt64LE(UInt64(bitPattern: ptsValue), to: p, offset: 16)
        Self.writeUInt32LE(UInt32(bitPattern: ptsTimescale), to: p, offset: 24)
        Self.writeUInt32LE(reserved, to: p, offset: 28)
    }

    @inline(__always)
    private static func readUInt16LE(_ b: UnsafeRawBufferPointer, offset: Int) -> UInt16 {
        UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
    }

    @inline(__always)
    private static func readUInt32LE(_ b: UnsafeRawBufferPointer, offset: Int) -> UInt32 {
        UInt32(b[offset])
            | (UInt32(b[offset + 1]) << 8)
            | (UInt32(b[offset + 2]) << 16)
            | (UInt32(b[offset + 3]) << 24)
    }

    @inline(__always)
    private static func readUInt64LE(_ b: UnsafeRawBufferPointer, offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(b, offset: offset))
        let hi = UInt64(readUInt32LE(b, offset: offset + 4))
        return lo | (hi << 32)
    }

    @inline(__always)
    private static func writeUInt16LE(_ value: UInt16, to p: UnsafeMutablePointer<UInt8>, offset: Int) {
        p[offset]     = UInt8(truncatingIfNeeded: value)
        p[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    @inline(__always)
    private static func writeUInt32LE(_ value: UInt32, to p: UnsafeMutablePointer<UInt8>, offset: Int) {
        p[offset]     = UInt8(truncatingIfNeeded: value)
        p[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        p[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        p[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    @inline(__always)
    private static func writeUInt64LE(_ value: UInt64, to p: UnsafeMutablePointer<UInt8>, offset: Int) {
        writeUInt32LE(UInt32(truncatingIfNeeded: value), to: p, offset: offset)
        writeUInt32LE(UInt32(truncatingIfNeeded: value >> 32), to: p, offset: offset + 4)
    }
}

// MARK: - 16-Byte Raw Video Subheader (NV12 / BGRA)

public struct RawVideoSubheader: Sendable {
    public let width: UInt16
    public let height: UInt16
    public let plane0Stride: UInt32
    public let plane1Stride: UInt32
    public let colorSpace: RawVideoColorSpace
    public let pixelFormat: RawVideoPixelFormat

    public func write(to dst: UnsafeMutableRawPointer) {
        let p = dst.assumingMemoryBound(to: UInt8.self)
        p[0]  = UInt8(truncatingIfNeeded: width)
        p[1]  = UInt8(truncatingIfNeeded: width >> 8)
        p[2]  = UInt8(truncatingIfNeeded: height)
        p[3]  = UInt8(truncatingIfNeeded: height >> 8)
        p[4]  = UInt8(truncatingIfNeeded: plane0Stride)
        p[5]  = UInt8(truncatingIfNeeded: plane0Stride >> 8)
        p[6]  = UInt8(truncatingIfNeeded: plane0Stride >> 16)
        p[7]  = UInt8(truncatingIfNeeded: plane0Stride >> 24)
        p[8]  = UInt8(truncatingIfNeeded: plane1Stride)
        p[9]  = UInt8(truncatingIfNeeded: plane1Stride >> 8)
        p[10] = UInt8(truncatingIfNeeded: plane1Stride >> 16)
        p[11] = UInt8(truncatingIfNeeded: plane1Stride >> 24)
        p[12] = colorSpace.rawValue
        p[13] = pixelFormat.rawValue
        p[14] = 0
        p[15] = 0
    }
}

// MARK: - Packet Framer (Single-Buffer Allocation for Low-Latency TCP)

public enum PacketFramer {

    /// Wraps an arbitrary payload (JSON control/telemetry, PCM audio, or heartbeat) with the 32-byte wire header.
    public static func makePacket(
        streamType: WireStreamType,
        flags: WirePacketFlags = [],
        sequenceNumber: UInt32,
        pts: CMTime = .invalid,
        payload: Data
    ) -> Data {
        let totalSize = WireProtocol.headerByteSize + payload.count
        var data = Data(count: totalSize)
        let header = WirePacketHeader(
            streamType: streamType,
            flags: flags,
            sequenceNumber: sequenceNumber,
            payloadLength: UInt32(payload.count),
            pts: pts
        )
        data.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            header.write(to: base)
            if !payload.isEmpty {
                payload.copyBytes(to: base.advanced(by: WireProtocol.headerByteSize).assumingMemoryBound(to: UInt8.self), count: payload.count)
            }
        }
        return data
    }

    /// Packages an encoded H.264 or HEVC `CMSampleBuffer` from `VTCompressionSession` into a single
    /// wire packet with Annex-B (`00 00 00 01`) start codes. On keyframes, VPS/SPS/PPS are prepended.
    public static func makeEncodedVideoPacket(
        sampleBuffer: CMSampleBuffer,
        isHEVC: Bool,
        isKeyframe: Bool,
        discontinuity: Bool,
        sequenceNumber: UInt32
    ) -> Data? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }

        var totalLength: Int = 0
        var rawPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &rawPointer
        )
        guard status == kCMBlockBufferNoErr, let avccPtr = rawPointer, totalLength > 0 else {
            return nil
        }

        // Determine NAL length field size (typically 4 bytes for VideoToolbox H.264/HEVC).
        var nalLengthFieldBytes: Int32 = 4
        var parameterSets: [(UnsafePointer<UInt8>, Int)] = []

        if isHEVC {
            var count: Int = 0
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: &nalLengthFieldBytes
            )
            if isKeyframe && count > 0 {
                for idx in 0..<count {
                    var ptr: UnsafePointer<UInt8>?
                    var size: Int = 0
                    let psStatus = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                        formatDesc,
                        parameterSetIndex: idx,
                        parameterSetPointerOut: &ptr,
                        parameterSetSizeOut: &size,
                        parameterSetCountOut: nil,
                        nalUnitHeaderLengthOut: nil
                    )
                    if psStatus == noErr, let ptr = ptr, size > 0 {
                        parameterSets.append((ptr, size))
                    }
                }
            }
        } else {
            var count: Int = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: &nalLengthFieldBytes
            )
            if isKeyframe && count > 0 {
                for idx in 0..<count {
                    var ptr: UnsafePointer<UInt8>?
                    var size: Int = 0
                    let psStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        formatDesc,
                        parameterSetIndex: idx,
                        parameterSetPointerOut: &ptr,
                        parameterSetSizeOut: &size,
                        parameterSetCountOut: nil,
                        nalUnitHeaderLengthOut: nil
                    )
                    if psStatus == noErr, let ptr = ptr, size > 0 {
                        parameterSets.append((ptr, size))
                    }
                }
            }
        }

        let lengthSize = Int(nalLengthFieldBytes)
        guard lengthSize == 1 || lengthSize == 2 || lengthSize == 4 else { return nil }

        // First pass: calculate exact Annex-B payload size for single allocation.
        var payloadSize = 0
        for (_, size) in parameterSets {
            payloadSize += 4 + size
        }

        let srcBytes = UnsafeRawPointer(avccPtr).assumingMemoryBound(to: UInt8.self)
        var scanOffset = 0
        while scanOffset + lengthSize <= totalLength {
            let nalLen = readBigEndianLength(srcBytes, offset: scanOffset, byteCount: lengthSize)
            scanOffset += lengthSize
            guard nalLen > 0, scanOffset + nalLen <= totalLength else { break }
            payloadSize += 4 + nalLen
            scanOffset += nalLen
        }

        guard payloadSize > 0 else { return nil }

        var flags: WirePacketFlags = []
        if isKeyframe { flags.insert(.keyframe) }
        if !parameterSets.isEmpty { flags.insert(.codecConfig) }
        if discontinuity { flags.insert(.discontinuity) }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let header = WirePacketHeader(
            streamType: isHEVC ? .videoHEVC : .videoH264,
            flags: flags,
            sequenceNumber: sequenceNumber,
            payloadLength: UInt32(payloadSize),
            pts: pts
        )

        var packet = Data(count: WireProtocol.headerByteSize + payloadSize)
        packet.withUnsafeMutableBytes { outRaw in
            guard let base = outRaw.baseAddress else { return }
            header.write(to: base)

            let out = base.assumingMemoryBound(to: UInt8.self)
            var writeCursor = WireProtocol.headerByteSize

            // 1. Prepend parameter sets with Annex-B start codes on IDR keyframes.
            for (psPtr, psSize) in parameterSets {
                writeStartCode(to: out, at: writeCursor)
                writeCursor += 4
                memcpy(out.advanced(by: writeCursor), psPtr, psSize)
                writeCursor += psSize
            }

            // 2. Copy AVCC/HVCC NALUs, replacing length prefixes with 00 00 00 01.
            var readCursor = 0
            while readCursor + lengthSize <= totalLength {
                let nalLen = readBigEndianLength(srcBytes, offset: readCursor, byteCount: lengthSize)
                readCursor += lengthSize
                guard nalLen > 0, readCursor + nalLen <= totalLength else { break }
                writeStartCode(to: out, at: writeCursor)
                writeCursor += 4
                memcpy(out.advanced(by: writeCursor), srcBytes.advanced(by: readCursor), nalLen)
                writeCursor += nalLen
                readCursor += nalLen
            }
        }

        return packet
    }

    /// Packages an uncompressed `CVPixelBuffer` (NV12 or BGRA) for USB 3.0 USB-C iPhones.
    /// Zero color conversion or GPU shaders: copies tightly packed rows directly out of the pixel buffer.
    public static func makeRawVideoPacket(
        pixelBuffer: CVPixelBuffer,
        pts: CMTime,
        discontinuity: Bool,
        sequenceNumber: UInt32
    ) -> Data? {
        let lockResult = CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        guard lockResult == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let osType = CVPixelBufferGetPixelFormatType(pixelBuffer)

        var flags: WirePacketFlags = [.keyframe, .rawSubheader]
        if discontinuity { flags.insert(.discontinuity) }

        switch osType {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
                  let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
                return nil
            }
            let srcYStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let srcUVStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

            // Pack rows tightly (stride == width) to avoid sending IOSurface alignment padding over USB.
            let packedYStride = width
            let packedUVStride = width // interleaved CbCr: width/2 pairs * 2 bytes = width
            let yBytes = packedYStride * height
            let uvBytes = packedUVStride * uvHeight
            let payloadLength = WireProtocol.rawSubheaderByteSize + yBytes + uvBytes

            let isFullRange = (osType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            let subheader = RawVideoSubheader(
                width: UInt16(width),
                height: UInt16(height),
                plane0Stride: UInt32(packedYStride),
                plane1Stride: UInt32(packedUVStride),
                colorSpace: isFullRange ? .rec709FullRange : .rec709VideoRange,
                pixelFormat: isFullRange ? .nv12FullRange : .nv12VideoRange
            )
            let header = WirePacketHeader(
                streamType: .videoRawNV12,
                flags: flags,
                sequenceNumber: sequenceNumber,
                payloadLength: UInt32(payloadLength),
                pts: pts
            )

            var packet = Data(count: WireProtocol.headerByteSize + payloadLength)
            packet.withUnsafeMutableBytes { outRaw in
                guard let base = outRaw.baseAddress else { return }
                header.write(to: base)
                subheader.write(to: base.advanced(by: WireProtocol.headerByteSize))

                let dstY = base.advanced(by: WireProtocol.headerByteSize + WireProtocol.rawSubheaderByteSize)
                copyPlane(src: yBase, srcStride: srcYStride, dst: dstY, dstStride: packedYStride, rows: height)

                let dstUV = dstY.advanced(by: yBytes)
                copyPlane(src: uvBase, srcStride: srcUVStride, dst: dstUV, dstStride: packedUVStride, rows: uvHeight)
            }
            return packet

        case kCVPixelFormatType_32BGRA:
            guard let bgraBase = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
            let srcStride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let packedStride = width * 4
            let imageBytes = packedStride * height
            let payloadLength = WireProtocol.rawSubheaderByteSize + imageBytes

            let subheader = RawVideoSubheader(
                width: UInt16(width),
                height: UInt16(height),
                plane0Stride: UInt32(packedStride),
                plane1Stride: 0,
                colorSpace: .rec709FullRange,
                pixelFormat: .bgra32
            )
            let header = WirePacketHeader(
                streamType: .videoRawBGRA,
                flags: flags,
                sequenceNumber: sequenceNumber,
                payloadLength: UInt32(payloadLength),
                pts: pts
            )

            var packet = Data(count: WireProtocol.headerByteSize + payloadLength)
            packet.withUnsafeMutableBytes { outRaw in
                guard let base = outRaw.baseAddress else { return }
                header.write(to: base)
                subheader.write(to: base.advanced(by: WireProtocol.headerByteSize))

                let dst = base.advanced(by: WireProtocol.headerByteSize + WireProtocol.rawSubheaderByteSize)
                copyPlane(src: bgraBase, srcStride: srcStride, dst: dst, dstStride: packedStride, rows: height)
            }
            return packet

        default:
            return nil
        }
    }

    @inline(__always)
    private static func copyPlane(
        src: UnsafeRawPointer,
        srcStride: Int,
        dst: UnsafeMutableRawPointer,
        dstStride: Int,
        rows: Int
    ) {
        if srcStride == dstStride {
            memcpy(dst, src, dstStride * rows)
        } else {
            for row in 0..<rows {
                memcpy(dst.advanced(by: row * dstStride), src.advanced(by: row * srcStride), dstStride)
            }
        }
    }

    @inline(__always)
    private static func writeStartCode(to ptr: UnsafeMutablePointer<UInt8>, at offset: Int) {
        ptr[offset]     = 0x00
        ptr[offset + 1] = 0x00
        ptr[offset + 2] = 0x00
        ptr[offset + 3] = 0x01
    }

    @inline(__always)
    private static func readBigEndianLength(_ ptr: UnsafePointer<UInt8>, offset: Int, byteCount: Int) -> Int {
        switch byteCount {
        case 4:
            return (Int(ptr[offset]) << 24)
                | (Int(ptr[offset + 1]) << 16)
                | (Int(ptr[offset + 2]) << 8)
                | Int(ptr[offset + 3])
        case 2:
            return (Int(ptr[offset]) << 8) | Int(ptr[offset + 1])
        case 1:
            return Int(ptr[offset])
        default:
            return 0
        }
    }
}

// MARK: - Incremental Inbound Stream Parser (PC -> iPhone Control / Heartbeat)

public enum StreamParserError: Error {
    case invalidMagicOrHeader
    case payloadTooLarge(UInt32)
}

public final class InboundPacketStreamParser {
    private var buffer = Data()

    public init() {
        buffer.reserveCapacity(8192)
    }

    public func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    /// Appends raw TCP bytes and extracts zero or more complete `(WirePacketHeader, Data)` packets.
    public func append(_ chunk: Data) throws -> [(WirePacketHeader, Data)] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        var packets: [(WirePacketHeader, Data)] = []

        while buffer.count >= WireProtocol.headerByteSize {
            let headerOpt: WirePacketHeader? = buffer.withUnsafeBytes { rawBuf in
                WirePacketHeader(parsing: rawBuf)
            }

            guard let header = headerOpt else {
                reset()
                throw StreamParserError.invalidMagicOrHeader
            }

            let payloadLen = Int(header.payloadLength)
            guard payloadLen <= WireProtocol.maxInboundPayloadBytes else {
                reset()
                throw StreamParserError.payloadTooLarge(header.payloadLength)
            }

            let frameTotal = WireProtocol.headerByteSize + payloadLen
            guard buffer.count >= frameTotal else {
                break // Wait for more bytes from TCP stream.
            }

            let payload = payloadLen > 0
                ? buffer.subdata(in: WireProtocol.headerByteSize..<frameTotal)
                : Data()

            buffer.removeSubrange(0..<frameTotal)
            packets.append((header, payload))
        }

        return packets
    }
}
