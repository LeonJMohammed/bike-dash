import AVFoundation
import os

private let log = Logger(subsystem: "com.jlmoh.bikedash", category: "workout-sounds")

/// The workout's beeps: short tones made here (no sound files), played through an
/// audio session that ducks other audio, so Spotify dips for a moment instead of
/// pausing, then comes back when the session lets go. They play with the ringer
/// switch off too, like a bike computer.
@MainActor
final class WorkoutSounds {
    enum Sound {
        /// 3, 2, 1 before a step ends: a short pip.
        case countdown
        /// A new step: a longer, higher tone.
        case step
        /// The last step done: two rising tones.
        case finished
    }

    private var player: AVAudioPlayer?
    private var release: Task<Void, Never>?
    private lazy var tones: [Sound: Data] = [
        .countdown: Self.wav([(880, 0.12)]),
        .step: Self.wav([(1320, 0.35)]),
        .finished: Self.wav([(990, 0.18), (0, 0.06), (1480, 0.35)]),
    ]

    func play(_ sound: Sound) {
        guard !DemoMode.isOn, let data = tones[sound] else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.duckOthers])
            try session.setActive(true)
            player = try AVAudioPlayer(data: data)
            player?.play()
        } catch {
            log.error("Couldn't play a workout sound: \(error.localizedDescription, privacy: .public)")
            return
        }
        // Let the music back up shortly after the last sound.
        release?.cancel()
        let length = (player?.duration ?? 0.4) + 0.6
        release = Task { @MainActor in
            try? await Task.sleep(for: .seconds(length))
            guard !Task.isCancelled else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// A 16-bit mono WAV of tones (frequency in Hz, seconds; 0 Hz is silence),
    /// with a short fade at each end so there are no clicks.
    static func wav(_ parts: [(Double, Double)], rate: Double = 44_100) -> Data {
        var samples: [Int16] = []
        for (frequency, seconds) in parts {
            let count = Int(seconds * rate)
            let fade = min(count / 4, Int(0.01 * rate))
            for i in 0..<count {
                var level = 0.6
                if i < fade { level *= Double(i) / Double(max(1, fade)) }
                if i > count - fade { level *= Double(count - i) / Double(max(1, fade)) }
                let value = frequency > 0 ? sin(2 * .pi * frequency * Double(i) / rate) * level : 0
                samples.append(Int16(value * Double(Int16.max)))
            }
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for s in samples { append(s) }
        return data
    }
}
