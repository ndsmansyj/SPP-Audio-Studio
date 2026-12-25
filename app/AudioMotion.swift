import AVFoundation
import CoreAudio
import SwiftUI
import os

struct Bands {
    var low = 0.0, mid = 0.0, high = 0.0
    var peak: Double { max(low, mid, high) }
}

// The tap uses native Float32 PCM. Publish only three band levels, never audio buffers.
struct BandMeter {
    private let bassCoefficient: Double
    private let trebleCoefficient: Double
    private var bass = 0.0, body = 0.0
    init(rate: Double) {
        bassCoefficient = 1 - exp(-2 * .pi * 180 / rate)
        trebleCoefficient = 1 - exp(-2 * .pi * 2400 / rate)
    }
    mutating func measure(_ samples: UnsafeBufferPointer<Float>) -> Bands {
        guard !samples.isEmpty else { return Bands() }
        var sums = Bands()
        for sample in samples {
            let x = Double(sample)
            bass += bassCoefficient * (x - bass)
            body += trebleCoefficient * (x - body)
            sums.low += bass * bass
            sums.mid += (body - bass) * (body - bass)
            sums.high += (x - body) * (x - body)
        }
        let n = Double(samples.count)
        return Bands(low: sqrt(sums.low / n), mid: sqrt(sums.mid / n), high: sqrt(sums.high / n))
    }
}

private final class AudioLevels {
    private let lock = OSAllocatedUnfairLock(initialState: Bands())
    private var meter: BandMeter
    init(rate: Double) { meter = BandMeter(rate: rate) }
    func process(_ buffer: AudioBuffer) {
        guard let data = buffer.mData, buffer.mNumberChannels == 1 else { return }
        let levels = meter.measure(
            UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4))
        _ = lock.withLockIfAvailable { held in
            held.low = max(held.low, levels.low)
            held.mid = max(held.mid, levels.mid)
            held.high = max(held.high, levels.high)
        }
    }
    func take() -> Bands {
        lock.withLock { value in
            defer { value = Bands() }
            return value
        }
    }
}

@available(macOS 14.2, *)
private final class OutputTap {
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var io: AudioDeviceIOProcID?
    private var levels: AudioLevels?
    func sample() -> Bands { levels?.take() ?? Bands() }
    private func check(_ status: OSStatus) throws {
        if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    func start() throws {
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.name = "101interval · Audio Studio"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap))
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format))
        guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            format.mBitsPerChannel == 32, format.mChannelsPerFrame == 1, format.mSampleRate > 0
        else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioDeviceUnsupportedFormatError))
        }
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            ],
        ]
        try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device))
        let meter = AudioLevels(rate: format.mSampleRate)
        levels = meter
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&io, device, nil) { _, input, _, _, _ in
                guard input.pointee.mNumberBuffers > 0 else { return }
                meter.process(input.pointee.mBuffers)
            })
        try check(AudioDeviceStart(device, io))
    }
    deinit {
        if let io {
            AudioDeviceStop(device, io)
            AudioDeviceDestroyIOProcID(device, io)
        }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    }
}

final class AudioMotion: ObservableObject {
    private var readSystem: (() -> Bands)?
    func setActive(_ active: Bool) {
        guard active else {
            readSystem = nil
            return
        }
        #if !STUDIO_TESTS
            guard readSystem == nil, #available(macOS 14.2, *) else { return }
            do {
                let tap = OutputTap()
                try tap.start()
                readSystem = { tap.sample() }
            } catch {
                // Missing permission or output hardware must not block the workspace.
                Logger(subsystem: "com.spp.audio-studio", category: "wave").notice(
                    "System audio unavailable: \((error as NSError).code)")
            }
        #endif
    }
    func sample(_ state: AppState) -> Bands {
        let system = readSystem?() ?? Bands()
        if system.peak > 0.0005 { return system }
        let level = state.previewLevel()
        return Bands(low: level * 0.82, mid: level, high: level * 0.45)
    }
}
