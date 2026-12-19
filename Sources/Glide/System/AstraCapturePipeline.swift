import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO

// MARK: - Display selection & sizing

struct AstraScreenDescriptor: Equatable, Sendable {
    var displayID: CGDirectDisplayID
    /// Frame in AppKit global coordinates (origin at bottom-left of primary screen).
    var frame: CGRect
    var backingScaleFactor: CGFloat
}

enum AstraDisplaySelector {
    /// Picks the display containing `mouseLocation` (AppKit coordinates), tolerating a 1 pt border
    /// for edge-clamped cursor positions and falling back to `mainDisplayID` or the first display.
    static func displayID(
        forMouseLocation mouseLocation: CGPoint,
        screens: [AstraScreenDescriptor],
        mainDisplayID: CGDirectDisplayID?
    ) -> CGDirectDisplayID? {
        if let exact = screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return exact.displayID
        }
        if let edge = screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(mouseLocation) }) {
            return edge.displayID
        }
        if let mainDisplayID, screens.contains(where: { $0.displayID == mainDisplayID }) {
            return mainDisplayID
        }
        return screens.first?.displayID
    }

    /// Computes pixel dimensions scaled down to fit within `maxDimension` on the longest edge.
    /// Never upscales smaller inputs.
    static func fittedSize(width: Int, height: Int, maxDimension: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0, maxDimension > 0 else {
            return (max(1, width), max(1, height))
        }
        let longest = max(width, height)
        guard longest > maxDimension else {
            return (width, height)
        }
        let scale = Double(maxDimension) / Double(longest)
        let scaledWidth = max(1, min(maxDimension, Int((Double(width) * scale).rounded())))
        let scaledHeight = max(1, min(maxDimension, Int((Double(height) * scale).rounded())))
        return (scaledWidth, scaledHeight)
    }

    /// Reads current Cocoa screens from AppKit on the main actor.
    @MainActor
    static func currentScreens() -> (screens: [AstraScreenDescriptor], mainDisplayID: CGDirectDisplayID?, mouseLocation: CGPoint) {
        let screens = NSScreen.screens.compactMap { screen -> AstraScreenDescriptor? in
            guard let id = displayID(of: screen) else { return nil }
            return AstraScreenDescriptor(
                displayID: id,
                frame: screen.frame,
                backingScaleFactor: max(1, screen.backingScaleFactor)
            )
        }
        let mainID = NSScreen.main.flatMap(displayID(of:))
        return (screens, mainID, NSEvent.mouseLocation)
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }
}

// MARK: - Video frame encoding

/// Encodes `CVPixelBuffer` frames into bounded-size sRGB JPEGs in memory using one shared `CIContext`.
final class AstraFrameEncoder: @unchecked Sendable {
    static let defaultMaxDimension = 1280
    static let defaultQuality: CGFloat = 0.7

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    private let maxDimension: Int
    private let quality: CGFloat

    init(maxDimension: Int = AstraFrameEncoder.defaultMaxDimension, quality: CGFloat = AstraFrameEncoder.defaultQuality) {
        self.maxDimension = maxDimension
        self.quality = quality
    }

    func encodeJPEG(from pixelBuffer: CVPixelBuffer) -> Data? {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        guard extent.width >= 1, extent.height >= 1 else { return nil }

        let target = AstraDisplaySelector.fittedSize(
            width: Int(extent.width.rounded()),
            height: Int(extent.height.rounded()),
            maxDimension: maxDimension
        )
        let targetRect = CGRect(x: 0, y: 0, width: target.width, height: target.height)

        if extent.origin != .zero {
            image = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        }
        if abs(extent.width - targetRect.width) > 0.5 || abs(extent.height - targetRect.height) > 0.5 {
            let scaleX = targetRect.width / extent.width
            let scaleY = targetRect.height / extent.height
            image = image
                .clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                .cropped(to: targetRect)
        }

        guard let cgImage = context.createCGImage(
            image,
            from: targetRect,
            format: .RGBA8,
            colorSpace: colorSpace,
            deferred: false
        ) else {
            return nil
        }
        return encodeJPEG(from: cgImage)
    }

    func encodeJPEG(from cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, cgImage, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

// MARK: - Video frame budgeting & chronological collection

/// Enforces fps throttling, chronological ordering, frame count cap, and total byte budget.
final class AstraFrameCollector {
    let minFrameInterval: TimeInterval
    let jitterTolerance: TimeInterval
    let maxFrames: Int
    let maxTotalBytes: Int

    private(set) var frames: [Data] = []
    private(set) var totalBytes: Int = 0
    private var lastAcceptedTimestamp: TimeInterval?

    init(
        minFrameInterval: TimeInterval = 0.5,
        jitterTolerance: TimeInterval = 0.02,
        maxFrames: Int = 20,
        maxTotalBytes: Int = 8 * 1024 * 1024
    ) {
        self.minFrameInterval = minFrameInterval
        self.jitterTolerance = jitterTolerance
        self.maxFrames = maxFrames
        self.maxTotalBytes = maxTotalBytes
    }

    func shouldAcceptFrame(at timestamp: TimeInterval) -> Bool {
        guard frames.count < maxFrames, totalBytes < maxTotalBytes else { return false }
        guard let last = lastAcceptedTimestamp else { return true }
        // Ignore out-of-order frames and frames arriving faster than the target interval.
        guard timestamp >= last else { return false }
        let threshold = max(0, minFrameInterval - jitterTolerance)
        return (timestamp - last) >= threshold
    }

    @discardableResult
    func append(_ jpegData: Data, timestamp: TimeInterval) -> Bool {
        guard !jpegData.isEmpty, shouldAcceptFrame(at: timestamp) else { return false }
        guard totalBytes + jpegData.count <= maxTotalBytes else { return false }
        frames.append(jpegData)
        totalBytes += jpegData.count
        lastAcceptedTimestamp = timestamp
        return true
    }

    func takeFrames() -> [Data] {
        let result = frames
        reset()
        return result
    }

    func reset() {
        frames.removeAll(keepingCapacity: false)
        totalBytes = 0
        lastAcceptedTimestamp = nil
    }
}

// MARK: - Audio sample extraction, downmixing, and resampling

/// Converts incoming CoreMedia audio sample buffers into mono Int16 PCM samples at `targetSampleRate`.
/// Not thread-safe; confine to a single serial queue.
final class AstraAudioConverter {
    let targetSampleRate: Int
    private let outputFormat: AVAudioFormat
    private var inputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?

    init(targetSampleRate: Int = 16_000) {
        self.targetSampleRate = targetSampleRate
        self.outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(targetSampleRate),
            channels: 1,
            interleaved: true
        )!
    }

    func convert(_ sampleBuffer: CMSampleBuffer) -> [Int16] {
        guard CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer),
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return []
        }

        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return [] }

        // Extract AudioBufferList using the required byte size (handles multi-buffer non-interleaved audio).
        var neededSize = 0
        let probeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard probeStatus == noErr, neededSize >= MemoryLayout<AudioBufferList>.size else { return [] }

        let rawList = UnsafeMutableRawPointer.allocate(
            byteCount: neededSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawList.deallocate() }
        let listPtr = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: listPtr,
            bufferListSize: neededSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return [] }

        guard let bufferInputFormat = AVAudioFormat(streamDescription: asbdPtr) else { return [] }

        // Downmix multi-channel inputs to mono Float32 first so all channels contribute equally
        // even when the source ASBD carries no AVAudioChannelLayout.
        let srcBuffers = UnsafeMutableAudioBufferListPointer(listPtr)
        guard let monoOrDirectBuffer = makeMonoOrNativeBuffer(
            srcBuffers: srcBuffers,
            asbd: asbdPtr.pointee,
            inputFormat: bufferInputFormat,
            frameCount: Int(frameCount)
        ) else {
            return []
        }

        return convertPCMBuffer(monoOrDirectBuffer)
    }

    func flush() -> [Int16] {
        guard let converter else { return [] }
        let capacity: AVAudioFrameCount = 512
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            reset()
            return []
        }
        var collected: [Int16] = []
        for _ in 0..<16 {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                inputStatus.pointee = .endOfStream
                return nil
            }
            if output.frameLength > 0, let int16Ptr = output.int16ChannelData?[0] {
                let count = Int(output.frameLength)
                collected.append(contentsOf: UnsafeBufferPointer(start: int16Ptr, count: count))
            }
            if status == .endOfStream || status == .error || output.frameLength == 0 {
                break
            }
        }
        reset()
        return collected
    }

    func reset() {
        converter = nil
        inputFormat = nil
    }

    private func convertPCMBuffer(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard buffer.frameLength > 0 else { return [] }

        // Fast path when already 16 kHz mono Int16.
        if buffer.format.sampleRate == outputFormat.sampleRate,
           buffer.format.channelCount == 1,
           buffer.format.commonFormat == .pcmFormatInt16,
           let ptr = buffer.int16ChannelData?[0] {
            return Array(UnsafeBufferPointer(start: ptr, count: Int(buffer.frameLength)))
        }

        if inputFormat != buffer.format {
            inputFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            converter?.downmix = true
        }
        guard let converter else { return [] }

        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = max(1, AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return [] }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0, let int16Ptr = output.int16ChannelData?[0] else {
            return []
        }
        return Array(UnsafeBufferPointer(start: int16Ptr, count: Int(output.frameLength)))
    }

    private func makeMonoOrNativeBuffer(
        srcBuffers: UnsafeMutableAudioBufferListPointer,
        asbd: AudioStreamBasicDescription,
        inputFormat: AVAudioFormat,
        frameCount: Int
    ) -> AVAudioPCMBuffer? {
        let channels = Int(asbd.mChannelsPerFrame)
        guard channels >= 1 else { return nil }
        for buf in srcBuffers where buf.mData == nil || buf.mDataByteSize == 0 {
            return nil
        }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        // Explicit channel averaging for >1 channels so L+R both survive regardless of channel layout.
        if channels > 1, isFloat, asbd.mBitsPerChannel == 32,
           let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: asbd.mSampleRate, channels: 1, interleaved: false),
           let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frameCount)),
           let dst = monoBuffer.floatChannelData?[0] {
            monoBuffer.frameLength = AVAudioFrameCount(frameCount)
            let invChannels = 1.0 / Float(channels)
            if isNonInterleaved, srcBuffers.count >= channels {
                for i in 0..<frameCount { dst[i] = 0 }
                for ch in 0..<channels {
                    let buf = srcBuffers[ch]
                    let availableFrames = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                    let count = min(frameCount, availableFrames)
                    let src = buf.mData!.assumingMemoryBound(to: Float.self)
                    for i in 0..<count {
                        dst[i] += src[i] * invChannels
                    }
                }
                return monoBuffer
            } else if !isNonInterleaved, let buf = srcBuffers.first {
                let availableFrames = Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                let count = min(frameCount, availableFrames)
                let src = buf.mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<count {
                    var sum: Float = 0
                    let base = i * channels
                    for ch in 0..<channels {
                        sum += src[base + ch]
                    }
                    dst[i] = sum * invChannels
                }
                monoBuffer.frameLength = AVAudioFrameCount(count)
                return monoBuffer
            }
        }

        if channels > 1, isSignedInt, asbd.mBitsPerChannel == 16,
           let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: asbd.mSampleRate, channels: 1, interleaved: false),
           let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frameCount)),
           let dst = monoBuffer.floatChannelData?[0] {
            monoBuffer.frameLength = AVAudioFrameCount(frameCount)
            let scale = 1.0 / (Float(channels) * 32768.0)
            if isNonInterleaved, srcBuffers.count >= channels {
                for i in 0..<frameCount { dst[i] = 0 }
                for ch in 0..<channels {
                    let buf = srcBuffers[ch]
                    let availableFrames = Int(buf.mDataByteSize) / MemoryLayout<Int16>.size
                    let count = min(frameCount, availableFrames)
                    let src = buf.mData!.assumingMemoryBound(to: Int16.self)
                    for i in 0..<count {
                        dst[i] += Float(src[i]) * scale
                    }
                }
                return monoBuffer
            } else if !isNonInterleaved, let buf = srcBuffers.first {
                let availableFrames = Int(buf.mDataByteSize) / (MemoryLayout<Int16>.size * channels)
                let count = min(frameCount, availableFrames)
                let src = buf.mData!.assumingMemoryBound(to: Int16.self)
                for i in 0..<count {
                    var sum: Float = 0
                    let base = i * channels
                    for ch in 0..<channels {
                        sum += Float(src[base + ch])
                    }
                    dst[i] = sum * scale
                }
                monoBuffer.frameLength = AVAudioFrameCount(count)
                return monoBuffer
            }
        }

        // Fallback: copy directly into an AVAudioPCMBuffer matching the stream's format.
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
        let dstBuffers = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        guard srcBuffers.count == dstBuffers.count else { return nil }
        for i in 0..<srcBuffers.count {
            let src = srcBuffers[i]
            guard let srcData = src.mData, let dstData = dstBuffers[i].mData else { return nil }
            let bytes = min(Int(src.mDataByteSize), Int(dstBuffers[i].mDataByteSize))
            memcpy(dstData, srcData, bytes)
            dstBuffers[i].mDataByteSize = UInt32(bytes)
        }
        return pcmBuffer
    }
}

// MARK: - Bounded audio buffer & RIFF/WAVE PCM16 mono encoder

enum AstraWAVEncoder {
    /// Encodes mono signed 16-bit PCM samples as an in-memory RIFF/WAVE file.
    /// Returns empty `Data` when `samples` is empty.
    static func encode(pcm16Mono samples: [Int16], sampleRate: Int = 16_000) -> Data {
        guard !samples.isEmpty, sampleRate > 0 else { return Data() }

        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataByteCount = UInt32(samples.count * MemoryLayout<Int16>.size)
        let riffChunkSize = UInt32(36) + dataByteCount

        var data = Data()
        data.reserveCapacity(44 + Int(dataByteCount))

        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLittleEndian(riffChunkSize, to: &data)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLittleEndian(UInt32(16), to: &data)          // Subchunk1Size (PCM)
        appendLittleEndian(UInt16(1), to: &data)           // AudioFormat = 1 (PCM)
        appendLittleEndian(channels, to: &data)
        appendLittleEndian(UInt32(sampleRate), to: &data)
        appendLittleEndian(byteRate, to: &data)
        appendLittleEndian(blockAlign, to: &data)
        appendLittleEndian(bitsPerSample, to: &data)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLittleEndian(dataByteCount, to: &data)

        samples.withUnsafeBufferPointer { buffer in
            for sample in buffer {
                appendLittleEndian(sample.littleEndian, to: &data)
            }
        }
        return data
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

/// Collects up to `maxSamples` of mono Int16 audio and produces WAV bytes, treating missing
/// samples or pure digital silence (all zero samples) as empty `Data`.
final class AstraAudioCollector {
    let sampleRate: Int
    let maxSamples: Int

    private(set) var samples: [Int16] = []
    private(set) var peakAmplitude: Int32 = 0

    init(sampleRate: Int = 16_000, maxDurationSeconds: TimeInterval = 10.0) {
        self.sampleRate = sampleRate
        self.maxSamples = max(0, Int((Double(sampleRate) * maxDurationSeconds).rounded()))
    }

    func append(_ newSamples: [Int16]) {
        guard !newSamples.isEmpty, samples.count < maxSamples else { return }
        let remaining = maxSamples - samples.count
        let slice = newSamples.prefix(remaining)
        samples.append(contentsOf: slice)
        for sample in slice {
            let absValue = abs(Int32(sample))
            if absValue > peakAmplitude {
                peakAmplitude = absValue
            }
        }
    }

    func finalizeWAV() -> Data {
        defer { reset() }
        guard !samples.isEmpty, peakAmplitude > 0 else {
            return Data()
        }
        return AstraWAVEncoder.encode(pcm16Mono: samples, sampleRate: sampleRate)
    }

    func reset() {
        samples.removeAll(keepingCapacity: false)
        peakAmplitude = 0
    }
}

// MARK: - Coordinated in-memory capture recorder

/// Coordinates off-main-thread video/audio encoding on one serial queue with atomic cutoff on stop/cancel.
final class AstraCaptureRecorder: @unchecked Sendable {
    let sampleQueue = DispatchQueue(label: "app.hyperglide.astra.capture", qos: .userInitiated)

    private let stateLock = NSLock()
    private var isAccepting = false

    private let frameEncoder: AstraFrameEncoder
    private let frameCollector: AstraFrameCollector
    private let audioConverter: AstraAudioConverter
    private let audioCollector: AstraAudioCollector

    init(
        maxDimension: Int = AstraFrameEncoder.defaultMaxDimension,
        jpegQuality: CGFloat = AstraFrameEncoder.defaultQuality,
        frameInterval: TimeInterval = 0.5,
        maxFrames: Int = 20,
        maxFrameBytes: Int = 8 * 1024 * 1024,
        sampleRate: Int = 16_000,
        maxDurationSeconds: TimeInterval = 10.0
    ) {
        self.frameEncoder = AstraFrameEncoder(maxDimension: maxDimension, quality: jpegQuality)
        self.frameCollector = AstraFrameCollector(
            minFrameInterval: frameInterval,
            maxFrames: maxFrames,
            maxTotalBytes: maxFrameBytes
        )
        self.audioConverter = AstraAudioConverter(targetSampleRate: sampleRate)
        self.audioCollector = AstraAudioCollector(
            sampleRate: sampleRate,
            maxDurationSeconds: maxDurationSeconds
        )
    }

    func begin() {
        stateLock.withLock { isAccepting = true }
        sampleQueue.async { [self] in
            frameCollector.reset()
            audioConverter.reset()
            audioCollector.reset()
        }
    }

    func stopAccepting() {
        stateLock.withLock { isAccepting = false }
    }

    /// Processes a video sample buffer synchronously on `sampleQueue` so the IOSurface is released immediately.
    func handleVideoSample(_ sampleBuffer: CMSampleBuffer, fallbackTimestamp: TimeInterval) {
        guard canAccept else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let timestamp = (pts.isValid && pts.isNumeric) ? pts.seconds : fallbackTimestamp
        handleVideoPixelBuffer(pixelBuffer, timestamp: timestamp)
    }

    /// Processes a pixel buffer synchronously on `sampleQueue` (also used directly by synthetic tests).
    func handleVideoPixelBuffer(_ pixelBuffer: CVPixelBuffer, timestamp: TimeInterval) {
        guard canAccept else { return }
        guard frameCollector.shouldAcceptFrame(at: timestamp) else { return }
        guard let jpeg = frameEncoder.encodeJPEG(from: pixelBuffer) else { return }
        frameCollector.append(jpeg, timestamp: timestamp)
    }

    /// Processes an audio sample buffer synchronously on `sampleQueue`.
    func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        guard canAccept else { return }
        let converted = audioConverter.convert(sampleBuffer)
        audioCollector.append(converted)
    }

    func drainAndFinalize() async -> (frames: [Data], audioWAV: Data) {
        stopAccepting()
        return await withCheckedContinuation { continuation in
            sampleQueue.async { [self] in
                let tail = audioConverter.flush()
                audioCollector.append(tail)
                let frames = frameCollector.takeFrames()
                let wav = audioCollector.finalizeWAV()
                continuation.resume(returning: (frames: frames, audioWAV: wav))
            }
        }
    }

    func discard() {
        stopAccepting()
        sampleQueue.async { [self] in
            frameCollector.reset()
            audioConverter.reset()
            audioCollector.reset()
        }
    }

    private var canAccept: Bool {
        stateLock.withLock { isAccepting }
    }
}
