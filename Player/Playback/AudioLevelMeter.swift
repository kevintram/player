import Accelerate
import AVFoundation
import MediaToolbox
import os

/// Reads the current item's audio through an `MTAudioProcessingTap` and reports one level per band,
/// low to high, in 0…1. Analysis only runs while at least one consumer (an on-screen, playing
/// `PlayingBarsView`) is registered.
@MainActor
final class AudioLevelMeter {
    nonisolated static let bandCount = 4

    // One analyzer per item: the outgoing item's tap can still be tearing down after the next one starts.
    private var analyzer = TapAnalyzer()
    private var consumerCount = 0
    private var attachTask: Task<Void, Never>?

    func attach(to item: AVPlayerItem) {
        detach()
        let analyzer = self.analyzer
        attachTask = Task { [weak item] in
            guard let asset = item?.asset,
                  let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  !Task.isCancelled,
                  let item,
                  let mix = analyzer.makeAudioMix(for: track) else { return }
            item.audioMix = mix
        }
    }

    func detach() {
        attachTask?.cancel()
        attachTask = nil
        analyzer.setEnabled(false)
        analyzer = TapAnalyzer()
        analyzer.setEnabled(consumerCount > 0)
    }

    /// The latest band levels, or `nil` when the tap hasn't produced any recently
    /// (not attached yet, paused, or audio rendered elsewhere such as AirPlay video).
    func currentLevels() -> SIMD4<Float>? {
        analyzer.recentLevels(maxAge: 0.25)
    }

    func addConsumer() {
        consumerCount += 1
        analyzer.setEnabled(true)
    }

    func removeConsumer() {
        consumerCount = max(0, consumerCount - 1)
        if consumerCount == 0 {
            analyzer.setEnabled(false)
        }
    }
}

/// Shared between the main actor and the tap's realtime thread. Mutable DSP state is only touched
/// from the tap callbacks, which Core Audio serialises; everything else goes through `shared`.
private final class TapAnalyzer: @unchecked Sendable {
    /// Plain values only: a copy-on-write array here could allocate on the audio thread.
    private struct Shared {
        var isEnabled = false
        var levels = SIMD4<Float>()
        var updatedAt: UInt64 = 0
    }

    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private var bands: BandAnalyzer?

    func setEnabled(_ enabled: Bool) {
        shared.withLock { $0.isEnabled = enabled }
    }

    func recentLevels(maxAge: Double) -> SIMD4<Float>? {
        let (levels, updatedAt) = shared.withLock { ($0.levels, $0.updatedAt) }
        guard updatedAt != 0 else { return nil }
        let age = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- updatedAt) / 1_000_000_000
        return age <= maxAge ? levels : nil
    }

    func makeAudioMix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                // The tap owns this retain; `finalize` balances it.
                tapStorageOut.pointee = clientInfo.map { Unmanaged<TapAnalyzer>.fromOpaque($0).retain().toOpaque() }
            },
            finalize: { tap in
                Unmanaged<TapAnalyzer>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, maxFrames, format in
                TapAnalyzer.from(tap).prepare(format: format.pointee, maxFrames: Int(maxFrames))
            },
            unprepare: { tap in
                TapAnalyzer.from(tap).bands = nil
            },
            process: { tap, frameCount, _, bufferList, frameCountOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap, frameCount, bufferList, flagsOut, nil, frameCountOut
                )
                guard status == noErr else { return }
                TapAnalyzer.from(tap).analyze(bufferList, frameCount: Int(frameCountOut.pointee))
            }
        )

        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap
        )
        guard status == noErr, let tap else { return nil }

        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    private static func from(_ tap: MTAudioProcessingTap) -> TapAnalyzer {
        Unmanaged<TapAnalyzer>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    private func prepare(format: AudioStreamBasicDescription, maxFrames: Int) {
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isNonInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        guard format.mFormatID == kAudioFormatLinearPCM,
              isFloat, isNonInterleaved, format.mBitsPerChannel == 32,
              format.mSampleRate > 0 else {
            bands = nil
            return
        }
        bands = BandAnalyzer(sampleRate: format.mSampleRate)
    }

    private func analyze(_ bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        guard let bands, frameCount > 0, shared.withLock({ $0.isEnabled }) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard let left = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil

        // No allocations past this point: this runs on the realtime audio thread.
        bands.analyze(left: left, right: right, frameCount: frameCount)
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let levels = bands.levels
        shared.withLock { state in
            state.levels = levels
            state.updatedAt = now
        }
    }
}

/// FFT of the latest 1024 samples, averaged into log-spaced bands. Bands are tilted +3 dB/octave so
/// typical (pink) program material reads evenly, then normalised against one shared, slowly decaying
/// peak: quiet and loud files both fill the bars, and empty bands stay low.
private final class BandAnalyzer {
    private static let log2n: vDSP_Length = 10
    private static let size = 1 << 10
    private static let bandEdgesHz: [Double] = [40, 250, 1_000, 4_000, 12_000]
    private static let dynamicRangeDB: Float = 30
    private static let peakDecayDBPerSecond: Float = 6
    private static let silenceDB: Float = -100
    /// The shared peak never decays below this, so silence and faint hiss stay flat instead of filling the bars.
    private static let minimumPeakDB: Float = -40

    private let sampleRate: Double
    private let setup: FFTSetup
    private let window: UnsafeMutablePointer<Float>
    private let samples: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>
    private let imaginary: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let bandBins: [Range<Int>]
    private let tiltDB: [Float]
    private var peakDB: Float
    private var bandDB: SIMD4<Float>
    private(set) var levels = SIMD4<Float>()

    init?(sampleRate: Double) {
        guard let setup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2)) else { return nil }
        let n = Self.size
        self.sampleRate = sampleRate
        self.setup = setup
        window = .allocate(capacity: n)
        samples = .allocate(capacity: n)
        real = .allocate(capacity: n / 2)
        imaginary = .allocate(capacity: n / 2)
        magnitudes = .allocate(capacity: n / 2)
        vDSP_hann_window(window, vDSP_Length(n), Int32(vDSP_HANN_NORM))

        let binWidth = sampleRate / Double(n)
        let maxBin = n / 2
        bandBins = zip(Self.bandEdgesHz, Self.bandEdgesHz.dropFirst()).map { low, high in
            let lower = min(max(1, Int(low / binWidth)), maxBin - 1)
            let upper = min(max(lower + 1, Int(high / binWidth)), maxBin)
            return lower..<upper
        }
        let firstCenter = (Self.bandEdgesHz[0] * Self.bandEdgesHz[1]).squareRoot()
        tiltDB = zip(Self.bandEdgesHz, Self.bandEdgesHz.dropFirst()).map { low, high in
            Float(3 * log2((low * high).squareRoot() / firstCenter))
        }
        peakDB = Self.minimumPeakDB
        bandDB = SIMD4(repeating: Self.silenceDB)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        window.deallocate()
        samples.deallocate()
        real.deallocate()
        imaginary.deallocate()
        magnitudes.deallocate()
    }

    /// Updates `levels` in place from the latest buffer.
    func analyze(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frameCount: Int) {
        let n = Self.size
        let count = min(frameCount, n)
        let start = frameCount - count

        // Mono mix of the most recent `count` frames, zero-padded at the front.
        samples.update(repeating: 0, count: n - count)
        let destination = samples + (n - count)
        destination.update(from: left + start, count: count)
        if let right {
            vDSP_vadd(destination, 1, right + start, 1, destination, 1, vDSP_Length(count))
            var half: Float = 0.5
            vDSP_vsmul(destination, 1, &half, destination, 1, vDSP_Length(count))
        }
        vDSP_vmul(samples, 1, window, 1, samples, 1, vDSP_Length(n))

        var split = DSPSplitComplex(realp: real, imagp: imaginary)
        samples.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
        }
        vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvmags(&split, 1, magnitudes, 1, vDSP_Length(n / 2))

        for (index, bins) in bandBins.enumerated() {
            var mean: Float = 0
            vDSP_meanv(magnitudes + bins.lowerBound, 1, &mean, vDSP_Length(bins.count))
            bandDB[index] = max(10 * log10f(mean + 1e-12) + tiltDB[index], Self.silenceDB)
        }
        let elapsed = Float(Double(frameCount) / sampleRate)
        peakDB = max(bandDB.max(), peakDB - Self.peakDecayDBPerSecond * elapsed, Self.minimumPeakDB)
        let floor = peakDB - Self.dynamicRangeDB
        levels = ((bandDB - floor) / Self.dynamicRangeDB).clamped(lowerBound: SIMD4(repeating: 0), upperBound: SIMD4(repeating: 1))
    }
}
