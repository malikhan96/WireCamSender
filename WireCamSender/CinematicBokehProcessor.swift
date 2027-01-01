import Foundation
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Metal
import Vision
import UIKit

/// Real-time iPhone Cinematic Mode background bokeh processor powered by Apple's Neural Engine
/// (`VNGeneratePersonSegmentationRequest`) and Metal-backed CoreImage (`CIContext`).
/// Only runs when the user enables Cinematic Blur (`f/1.4 ... f/16`); zero overhead when disabled.
public final class CinematicBokehProcessor {

    private let ciContext: CIContext
    private let sequenceHandler = VNSequenceRequestHandler()
    private let segmentationRequest: VNGeneratePersonSegmentationRequest

    private var pixelBufferPool: CVPixelBufferPool?
    private var poolWidth: Int = 0
    private var poolHeight: Int = 0

    public init() {
        if let metalDevice = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: metalDevice, options: [
                .workingColorSpace: NSNull(),
                .cacheIntermediates: false
            ])
        } else {
            self.ciContext = CIContext(options: [.cacheIntermediates: false])
        }

        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        self.segmentationRequest = req
    }

    /// Processes an incoming video `CMSampleBuffer` and returns a new `CMSampleBuffer` with
    /// real-time optical-style background bokeh blur (and optional Studio Light background dim).
    public func processVideoSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        fStop: Double,
        studioLight: Bool,
        highFrameRate: Bool,
        visionOrientation: CGImagePropertyOrientation
    ) -> CMSampleBuffer? {
        guard let srcPixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }

        let width = CVPixelBufferGetWidth(srcPixelBuffer)
        let height = CVPixelBufferGetHeight(srcPixelBuffer)
        guard width > 0, height > 0 else { return nil }

        // Choose .fast for 50-60 fps smoothness and .balanced for 24-30 fps Cinema detail.
        segmentationRequest.qualityLevel = highFrameRate ? .fast : .balanced

        do {
            try sequenceHandler.perform([segmentationRequest], on: srcPixelBuffer, orientation: visionOrientation)
        } catch {
            return nil
        }

        guard let maskBuffer = segmentationRequest.results?.first?.pixelBuffer else {
            return nil
        }

        guard let dstPixelBuffer = dequeuePixelBuffer(width: width, height: height) else {
            return nil
        }

        let original = CIImage(cvPixelBuffer: srcPixelBuffer)
        let extent = original.extent
        let rawMask = CIImage(cvPixelBuffer: maskBuffer)
        let maskCI: CIImage
        switch visionOrientation {
        case .right:
            // Vision returns an upright portrait matte when given .right; rotate 90° CCW (.left) back to raw landscape buffer space.
            maskCI = (rawMask.extent.height > rawMask.extent.width) ? rawMask.oriented(.left) : rawMask
        case .left:
            // Undo 90° CCW (.left) by rotating 90° CW (.right).
            maskCI = (rawMask.extent.height > rawMask.extent.width) ? rawMask.oriented(.right) : rawMask
        case .down:
            maskCI = rawMask.oriented(.down)
        default:
            maskCI = rawMask
        }

        // Scale segmentation matte to full frame and softly feather edges for natural hair/shoulder separation.
        let scaleX = extent.width / max(1.0, maskCI.extent.width)
        let scaleY = extent.height / max(1.0, maskCI.extent.height)
        let featheredMask = maskCI
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 2.0])
            .cropped(to: extent)

        // Blur background at 0.5x scale (4x faster on GPU, deep creamy bokeh even at 4K).
        let halfResRadius = blurRadiusHalfRes(forFStop: fStop, frameHeight: extent.height)
        let downsampled = original.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
        var blurredSmall = downsampled
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: halfResRadius])
            .cropped(to: downsampled.extent)

        if studioLight {
            // Subtle iPhone Studio Light look: slightly dim background so subject pops forward.
            blurredSmall = blurredSmall.applyingFilter("CIExposureAdjust", parameters: [
                kCIInputEVKey: -0.40
            ])
        }

        let blurredBackground = blurredSmall
            .transformed(by: CGAffineTransform(scaleX: 2.0, y: 2.0))
            .cropped(to: extent)

        let composited = original.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: blurredBackground,
            kCIInputMaskImageKey: featheredMask
        ]).cropped(to: extent)

        ciContext.render(composited, to: dstPixelBuffer)
        return makeSampleBuffer(from: dstPixelBuffer, timingFrom: sampleBuffer)
    }

    /// Applies accurate high-resolution iPhone Portrait bokeh blur to a still photo (`UIImage`).
    public func applyPortraitBokeh(to image: UIImage, fStop: Double, studioLight: Bool) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let cgOrientation = cgImagePropertyOrientation(from: image.imageOrientation)
        let original = CIImage(cgImage: cgImage).oriented(cgOrientation)
        let extent = original.extent

        let photoReq = VNGeneratePersonSegmentationRequest()
        photoReq.qualityLevel = .accurate
        photoReq.outputPixelFormat = kCVPixelFormatType_OneComponent8

        let handler = VNImageRequestHandler(ciImage: original, options: [:])
        do {
            try handler.perform([photoReq])
        } catch {
            return nil
        }

        guard let maskBuffer = photoReq.results?.first?.pixelBuffer else { return nil }
        let maskCI = CIImage(cvPixelBuffer: maskBuffer)
        let scaleX = extent.width / max(1.0, maskCI.extent.width)
        let scaleY = extent.height / max(1.0, maskCI.extent.height)
        let featheredMask = maskCI
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 3.0])
            .cropped(to: extent)

        let halfResRadius = blurRadiusHalfRes(forFStop: fStop, frameHeight: extent.height)
        let downsampled = original.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
        var blurredSmall = downsampled
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: halfResRadius])
            .cropped(to: downsampled.extent)

        if studioLight {
            blurredSmall = blurredSmall.applyingFilter("CIExposureAdjust", parameters: [
                kCIInputEVKey: -0.40
            ])
        }

        let blurredBackground = blurredSmall
            .transformed(by: CGAffineTransform(scaleX: 2.0, y: 2.0))
            .cropped(to: extent)

        let composited = original.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: blurredBackground,
            kCIInputMaskImageKey: featheredMask
        ]).cropped(to: extent)

        guard let outCG = ciContext.createCGImage(composited, from: extent) else { return nil }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: .up)
    }

    // MARK: - Helpers

    /// Maps f-stop (1.4 ... 16.0) to resolution-normalized half-res Gaussian bokeh radius.
    private func blurRadiusHalfRes(forFStop fStop: Double, frameHeight: CGFloat) -> Double {
        let clampedF = max(1.4, min(16.0, fStop))
        // Inverse-aperture optical curve scaled to frame height (1080p baseline -> 4K scales naturally).
        let resolutionScale = Double(max(720.0, frameHeight)) / 1080.0
        let normalizedStrength = (1.4 / clampedF) // 1.0 at f/1.4, 0.5 at f/2.8, 0.0875 at f/16
        return max(1.0, normalizedStrength * 22.0 * resolutionScale)
    }

    private func dequeuePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pixelBufferPool == nil || poolWidth != width || poolHeight != height {
            pixelBufferPool = nil
            poolWidth = width
            poolHeight = height

            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
                kCVPixelBufferMetalCompatibilityKey: true
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
            pixelBufferPool = pool
        }

        guard let pool = pixelBufferPool else { return nil }
        var pb: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        return status == kCVReturnSuccess ? pb : nil
    }

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer, timingFrom original: CMSampleBuffer) -> CMSampleBuffer? {
        var formatDesc: CMVideoFormatDescription?
        let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDesc
        )
        guard fmtStatus == noErr, let formatDesc else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(original),
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(original),
            decodeTimeStamp: .invalid
        )

        var newSampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDesc,
            sampleTiming: &timing,
            sampleBufferOut: &newSampleBuffer
        )
        guard sbStatus == noErr else { return nil }
        return newSampleBuffer
    }

    private func cgImagePropertyOrientation(from uiOrientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch uiOrientation {
        case .up:            return .up
        case .down:          return .down
        case .left:          return .left
        case .right:         return .right
        case .upMirrored:    return .upMirrored
        case .downMirrored:  return .downMirrored
        case .leftMirrored:  return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default:    return .up
        }
    }
}
