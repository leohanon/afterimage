import AVFoundation
import CoreVideo

/// Captures the real webcam. Keeps the latest frame for the live feed and,
/// while recording, also writes frames to a movie file.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "afterimage.camera")
    private let normalizer = Normalizer()
    private let lock = NSLock()
    private var _latest: CVPixelBuffer?
    private var _recordedSeconds: Double?
    private var configured = false

    private var recorder: Recorder?

    var latestFrame: CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        return _latest
    }

    var isRunning: Bool { session.isRunning }

    /// Seconds of footage the current recording has captured, or nil before its first frame.
    var recordedSeconds: Double? {
        lock.lock(); defer { lock.unlock() }
        return _recordedSeconds
    }

    /// Every real camera (never Afterimage itself).
    static func availableDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices.filter { $0.localizedName != CamConfig.deviceName && $0.uniqueID != CamConfig.deviceUID }
    }

    /// Cameras you have picked, most preferred first. Unplugged ones keep their
    /// place, so the desk camera wins again as soon as it is plugged back in.
    static var ranking: [String] {
        get {
            if let r = UserDefaults.standard.stringArray(forKey: "webcamRanking") { return r }
            return UserDefaults.standard.string(forKey: "webcamID").map { [$0] } ?? []  // before 1.2
        }
        set { UserDefaults.standard.set(newValue, forKey: "webcamRanking") }
    }

    /// Picking a camera puts it above every camera that is plugged in right now,
    /// but not above unplugged ones: choosing the built-in camera while away from
    /// the desk doesn't demote the desk camera.
    static func rank(_ id: String, connected: Set<String>) -> [String] {
        var r = ranking.filter { $0 != id }
        let i = r.firstIndex { connected.contains($0) } ?? r.endIndex
        r.insert(id, at: i)
        return r
    }

    /// The highest-ranked camera that is plugged in, else a USB webcam, else the
    /// built-in one. An iPhone (Continuity Camera) is only used if you picked it:
    /// it also counts as external, and shows up whenever the phone is nearby.
    static func pickDevice() -> AVCaptureDevice? {
        let devices = availableDevices()
        for id in ranking {
            if let d = devices.first(where: { $0.uniqueID == id }) { return d }
        }
        return devices.first { $0.deviceType == .external && !$0.isContinuityCamera }
            ?? devices.first { $0.deviceType == .builtInWideAngleCamera }
            ?? devices.first
    }

    private var currentDevice: AVCaptureDevice? {
        (session.inputs.first as? AVCaptureDeviceInput)?.device
    }

    /// The camera in use, or the one that would be used. Never one that is unplugged.
    var currentDeviceID: String? {
        if let d = currentDevice, d.isConnected { return d.uniqueID }
        return Self.pickDevice()?.uniqueID
    }

    /// Whether the camera that would be used is the Mac's own (for placing the recording overlay).
    var currentIsBuiltIn: Bool {
        let d = (currentDevice?.isConnected == true ? currentDevice : nil) ?? Self.pickDevice()
        return d?.deviceType == .builtInWideAngleCamera
    }

    /// Called on the main queue after a camera is plugged in or unplugged.
    var onDevicesChanged: () -> Void = {}

    override init() {
        super.init()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.switchToPreferred() }
                DispatchQueue.main.async { self.onDevicesChanged() }
            }
        }
    }

    /// Switches to another webcam (takes effect immediately if running).
    func select(deviceID: String) {
        let connected = Set(Self.availableDevices().map(\.uniqueID))
        Self.ranking = Self.rank(deviceID, connected: connected)
        queue.async { self.switchToPreferred() }
    }

    /// Moves the session to the preferred camera if it isn't on it already. Runs on `queue`.
    private func switchToPreferred() {
        guard configured, let device = Self.pickDevice() else { return }
        if let current = currentDevice, current.uniqueID == device.uniqueID, current.isConnected { return }
        guard let input = try? AVCaptureDeviceInput(device: device) else { return }
        // A recording can't continue on a different camera.
        recorder?.cancel(LoopError.cameraChanged)
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        if session.canAddInput(input) { session.addInput(input) }
        session.commitConfiguration()
    }

    private func configure() -> Bool {
        if configured { return true }
        guard let device = Self.pickDevice(), let input = try? AVCaptureDeviceInput(device: device) else {
            NSLog("Afterimage: no webcam found")
            return false
        }
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        configured = true
        return true
    }

    func start() {
        queue.async {
            guard self.configure(), !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    func stop() {
        queue.async {
            guard self.session.isRunning, self.recorder == nil else { return }
            self.session.stopRunning()
            self.lock.lock(); self._latest = nil; self.lock.unlock()
        }
    }

    /// Records `seconds` of webcam footage to `url`, then calls `completion` on the main queue.
    func record(seconds: Double, to url: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        queue.async {
            guard self.configure() else {
                DispatchQueue.main.async { completion(.failure(LoopError.noCamera)) }
                return
            }
            if !self.session.isRunning { self.session.startRunning() }
            do {
                self.lock.lock(); self._recordedSeconds = nil; self.lock.unlock()
                self.recorder = try Recorder(url: url, seconds: seconds) { [weak self] result in
                    self?.queue.async {
                        self?.recorder = nil
                        self?.lock.lock(); self?._recordedSeconds = nil; self?.lock.unlock()
                    }
                    DispatchQueue.main.async { completion(result) }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// Ends the recording now, keeping what was recorded so far.
    func finishRecording() {
        queue.async { self.recorder?.finishEarly() }
    }

    /// Ends the recording and throws it away.
    func cancelRecording() {
        queue.async { self.recorder?.cancel(LoopError.cancelled) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer), let frame = normalizer.normalize(pb) else { return }
        recorder?.append(frame, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let recorded = recorder?.recordedSeconds
        lock.lock(); _latest = frame; _recordedSeconds = recorded; lock.unlock()
    }
}

enum LoopError: LocalizedError {
    case noCamera, writerFailed(String), emptyRecording, cancelled, cameraChanged

    var errorDescription: String? {
        switch self {
        case .noCamera: "No webcam found."
        case .writerFailed(let s): "Couldn't write the video: \(s)"
        case .emptyRecording: "The recording had no frames."
        case .cancelled: "The recording was cancelled."
        case .cameraChanged: "The webcam changed during the recording. Please record again."
        }
    }
}

/// Writes 1280x720 frames to an H.264 file for a fixed duration.
final class Recorder {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let seconds: Double
    private var startTime: CMTime?
    private var lastTime: CMTime?
    private var finished = false
    private var stopRequested = false
    private let completion: (Result<URL, Error>) -> Void

    init(url: URL, seconds: Double, completion: @escaping (Result<URL, Error>) -> Void) throws {
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings())
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        self.seconds = seconds
        self.completion = completion
    }

    func append(_ frame: CVPixelBuffer, at time: CMTime) {
        guard !finished else { return }
        if startTime == nil {
            guard writer.startWriting() else { return fail() }
            writer.startSession(atSourceTime: time)
            startTime = time
        }
        if stopRequested || CMTimeGetSeconds(CMTimeSubtract(time, startTime!)) >= seconds {
            finished = true
            input.markAsFinished()
            writer.finishWriting { [writer, completion] in
                if writer.status == .completed { completion(.success(writer.outputURL)) }
                else { completion(.failure(LoopError.writerFailed(writer.error?.localizedDescription ?? "unknown"))) }
            }
            return
        }
        if input.isReadyForMoreMediaData {
            adaptor.append(frame, withPresentationTime: time)
            lastTime = time
        }
    }

    /// Seconds of footage written so far, or nil before the first frame.
    var recordedSeconds: Double? {
        guard let startTime else { return nil }
        return CMTimeGetSeconds(CMTimeSubtract(lastTime ?? startTime, startTime))
    }

    /// Finishes at the next frame instead of waiting for the full duration.
    func finishEarly() { stopRequested = true }

    func cancel(_ error: Error) {
        guard !finished else { return }
        finished = true
        if startTime != nil { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: writer.outputURL)  // don't leave a partial recording behind
        completion(.failure(error))
    }

    private func fail() {
        finished = true
        completion(.failure(LoopError.writerFailed(writer.error?.localizedDescription ?? "unknown")))
    }
}

func videoSettings() -> [String: Any] {
    [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: CamConfig.width,
        AVVideoHeightKey: CamConfig.height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
    ]
}
