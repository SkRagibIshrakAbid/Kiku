import AVFoundation

/// Plays an audio file into the pipeline instead of live capture, faster than real time.
/// Only for testing (`--demo-session`): lets the whole app run without audio permissions.
final class FilePlayback: AudioCapture {
    private let url: URL
    private let speed: Double
    private let onFinished: @Sendable () -> Void
    private var thread: Thread?

    init(url: URL, speed: Double, onFinished: @escaping @Sendable () -> Void) {
        self.url = url
        self.speed = speed
        self.onFinished = onFinished
    }

    func start(_ handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let file = try AVAudioFile(forReading: url)
        let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)   // 100 ms
        let pause = 0.1 / speed
        let onFinished = self.onFinished
        let thread = Thread {
            while !Thread.current.isCancelled, file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk),
                      (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0 else { break }
                handler(buffer)
                Thread.sleep(forTimeInterval: pause)
            }
            if !Thread.current.isCancelled { onFinished() }
        }
        self.thread = thread
        thread.start()
    }

    func stop() { thread?.cancel() }
}
