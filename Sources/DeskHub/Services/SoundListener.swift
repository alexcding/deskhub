import CoreAudio
import Foundation

/// Listens to the sound of the Mac's apps for a moment, without changing it, to tell whether anything
/// really plays: an app can keep a silent stream running.
enum SoundListener {
    /// Core Audio may take its time, so not on the main thread.
    private static let queue = DispatchQueue(label: "DeskHub.listen", qos: .userInitiated)

    /// Ends after `time`; what it hears shows in `levels`. Needs the permission to capture audio.
    static func listen(for time: TimeInterval, excluding: [AudioObjectID], levels: Levels) {
        let end = DispatchTime.now() + time
        queue.async {
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluding)
            description.name = "DeskHub"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            var tap = AudioObjectID(kAudioObjectUnknown)
            guard AudioHardwareCreateProcessTap(description, &tap) == noErr, tap != kAudioObjectUnknown else { return }
            defer { AudioHardwareDestroyProcessTap(tap) }
            guard let uid = try? AudioHardwareTap(id: tap).uid,
                  let device = AudioSystem.createTapAggregate(output: nil, tapUIDs: [uid]) else { return }
            defer { AudioSystem.destroyAggregate(device) }
            var ioProc: AudioDeviceIOProcID?
            let status = AudioDeviceCreateIOProcIDWithBlock(&ioProc, device, nil) { _, input, _, _, _ in
                var peak: Float = 0
                for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
                    guard let data = buffer.mData else { continue }
                    let samples = data.assumingMemoryBound(to: Float.self)
                    for index in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size { peak = max(peak, abs(samples[index])) }
                }
                levels.publish(Levels.Snapshot(inputPeak: Double(peak)))
            }
            guard status == noErr, let ioProc else { return }
            defer { AudioDeviceDestroyIOProcID(device, ioProc) }
            guard AudioDeviceStart(device, ioProc) == noErr else { return }
            _ = DispatchSemaphore(value: 0).wait(timeout: end)
            AudioDeviceStop(device, ioProc)
        }
    }
}
