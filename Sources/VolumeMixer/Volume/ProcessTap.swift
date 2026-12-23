import AudioToolbox
import CoreAudio
import Foundation

/// Gain shared between the UI thread (writer) and the real-time IO thread (reader).
final class GainControl {
    let pointer: UnsafeMutablePointer<Float>

    init(_ value: Float = 1) {
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: value)
    }

    var value: Float {
        get { pointer.pointee }
        set { pointer.pointee = newValue }
    }

    deinit { pointer.deallocate() }
}

/// Captures the audio of a set of processes (muting their original output),
/// applies a gain and plays the result on the given output device.
///
///   app processes ──▶ CATap (muted when tapped) ──▶ private aggregate device
///                                                   (tap as input, output device as sub-device)
///                                                   └─ IOProc: out = in × gain
final class ProcessTap {
    static let uidPrefix = "app.volumemixer.aggregate."

    let objectIDs: Set<AudioObjectID>
    let deviceUID: String

    private let gain: GainControl
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    init(objectIDs: Set<AudioObjectID>, outputDevice: AudioObjectID, deviceUID: String,
         gain: GainControl, label: String) throws {
        self.objectIDs = objectIDs
        self.deviceUID = deviceUID
        self.gain = gain
        do {
            try start(outputDevice: outputDevice, label: label)
        } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    private func start(outputDevice: AudioObjectID, label: String) throws {
        // 1. Tap the processes. `.mutedWhenTapped` silences their normal output only while
        //    we are actually reading the tap, so if we stop or crash the app is audible again.
        let description = CATapDescription(stereoMixdownOfProcesses: Array(objectIDs))
        description.uuid = UUID()
        description.name = "Trio · \(label)"
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        try check(AudioHardwareCreateProcessTap(description, &tapID), L("创建进程音频捕获", "Capturing the app's audio"))

        // 2. Private aggregate device: output device + the tap as an input.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Trio · \(label)",
            kAudioAggregateDeviceUIDKey: Self.uidPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: deviceUID],
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ],
            ],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), L("创建聚合设备", "Creating the audio device"))

        // If the output device itself has inputs (e.g. a headset mic), those streams come
        // first in the aggregate's input buffer list; the tap's buffers follow them.
        let tapBufferOffset = CA.streamCount(outputDevice, scope: kAudioObjectPropertyScopeInput)

        // 3. IO: copy tap → output with a smoothed gain.
        let gainPointer = gain.pointer
        var currentGain = gainPointer.pointee

        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            let target = gainPointer.pointee
            currentGain = ProcessTap.render(input: input, inputOffset: tapBufferOffset, output: output,
                                            from: currentGain, to: target)
        }, L("创建 IOProc", "Preparing audio"))

        try check(AudioDeviceStart(aggregateID, ioProcID), L("启动音频", "Starting audio"))
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        ioProcID = nil
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: - Real-time rendering (no allocations, no locks)

    @inline(__always)
    private static func channelCount(_ list: UnsafeMutableAudioBufferListPointer, from start: Int) -> Int {
        var total = 0
        var i = start
        while i < list.count { total += Int(list[i].mNumberChannels); i += 1 }
        return total
    }

    /// Reads one Float32 sample, treating all buffers from `start` on as one flat channel list
    /// (works for both interleaved and non-interleaved layouts).
    @inline(__always)
    private static func sample(_ list: UnsafeMutableAudioBufferListPointer, from start: Int,
                               frame: Int, channel: Int) -> Float {
        var ch = channel
        var i = start
        while i < list.count {
            let buffer = list[i]
            let n = Int(buffer.mNumberChannels)
            if ch < n {
                guard n > 0, let data = buffer.mData else { return 0 }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * n)
                guard frame < frames else { return 0 }
                return data.assumingMemoryBound(to: Float.self)[frame * n + ch]
            }
            ch -= n
            i += 1
        }
        return 0
    }

    private static func render(input: UnsafeMutableAudioBufferListPointer, inputOffset: Int,
                               output: UnsafeMutableAudioBufferListPointer,
                               from startGain: Float, to targetGain: Float) -> Float {
        let inChannels = channelCount(input, from: inputOffset)
        let outChannels = channelCount(output, from: 0)

        var outChannelBase = 0
        for b in 0..<output.count {
            let buffer = output[b]
            let n = Int(buffer.mNumberChannels)
            guard n > 0, let data = buffer.mData else { continue }
            let out = data.assumingMemoryBound(to: Float.self)
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * n)

            guard inChannels > 0 else {
                memset(data, 0, Int(buffer.mDataByteSize))
                outChannelBase += n
                continue
            }

            let step = frames > 0 ? (targetGain - startGain) / Float(frames) : 0
            for f in 0..<frames {
                let g = startGain + step * Float(f + 1)
                for c in 0..<n {
                    let globalChannel = outChannelBase + c
                    var s: Float
                    if outChannels == 1 && inChannels >= 2 {
                        // Mono output: downmix L+R.
                        s = 0.5 * (sample(input, from: inputOffset, frame: f, channel: 0)
                                 + sample(input, from: inputOffset, frame: f, channel: 1))
                    } else if globalChannel < 2 {
                        s = sample(input, from: inputOffset, frame: f, channel: min(globalChannel, inChannels - 1))
                    } else {
                        s = 0 // surround channels: the tap is a stereo mixdown
                    }
                    s *= g
                    out[f * n + c] = max(-1, min(1, s))
                }
            }
            outChannelBase += n
        }
        return targetGain
    }
}
