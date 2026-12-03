import AppKit
import AVFoundation
import ServiceManagement

enum Mode: String { case live, loop }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()

    private let camera = Camera()
    private let player = LoopPlayer()
    private let sink = FrameSink()
    private let installer = ExtensionInstaller()
    private let settings = SettingsModel()
    private let settingsWindow = SettingsWindowController()
    private let hotKey = HotKey()
    private let hud = ModeHUD()
    private let updater = Updater()
    private let overlay = RecordingOverlay()
    private let review = ReviewWindowController()
    private var recordTimer: Timer?
    private var shortcutMonitor: Any?

    private let pumpQueue = DispatchQueue(label: "afterimage.pump")
    private var pumpTimer: DispatchSourceTimer?
    private var lastSent: CVPixelBuffer?  // only touched on pumpQueue
    private var pollTimer: Timer?

    private var inUse = false
    private let launchDate = Date()
    private var cameraPresent = false
    private var recordPhase: RecordPhase = .idle
    private var installStatus = ""

    private var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .live {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "mode")
            applyState()
        }
    }

    static let recordSeconds = 10.0
    static let countdownSeconds = 3

    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Inside the app's sandbox container.
        let dir = base.appendingPathComponent("Afterimage", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var loopURL: URL { supportDir.appendingPathComponent("loop.mp4") }
    static var rawURL: URL { supportDir.appendingPathComponent("raw.mov") }
    /// A new loop waiting for review; it only replaces `loopURL` once you choose it.
    static var candidateURL: URL { supportDir.appendingPathComponent("loop-new.mp4") }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        statusItem.menu = menu

        installer.onStatus = { [weak self] msg in
            guard let self else { return }
            self.installStatus = msg
            // Take the user straight to the switch they need to flip.
            if self.installer.needsApproval { self.openExtensionSettings() }
            self.updateIcon()
        }
        installer.activate()
        wireSettings()
        wireReview()
        camera.onDevicesChanged = { [weak self] in self?.devicesChanged() }
        hotKey.onPress = { [weak self] in self?.toggleMode() }

        // Open at login by default, once; after that the menu toggle decides.
        if !UserDefaults.standard.bool(forKey: "didSetUpLoginItem") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "didSetUpLoginItem")
        }

        AVCaptureDevice.requestAccess(for: .video) { _ in }

        if FileManager.default.fileExists(atPath: Self.loopURL.path) { player.load(Self.loopURL) }

        startPump()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        poll()
        updateIcon()

        // First launch: explain how it works.
        if !UserDefaults.standard.bool(forKey: "didShowWelcome") {
            UserDefaults.standard.set(true, forKey: "didShowWelcome")
            showSettings()
        }
    }

    /// Opening the app again (Finder, Launchpad, Spotlight) shows the settings window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        sink.stop()
    }

    // MARK: State

    /// Checks whether Zoom (or anything) is watching Afterimage and starts or
    /// stops the real webcam accordingly, so its light is only on during calls.
    private func poll() {
        // Don't touch the camera while macOS may still be swapping in an
        // updated one: connecting to the outgoing camera leaves this process
        // unable to see the new one until the app is relaunched.
        guard installer.isSettled || Date().timeIntervalSince(launchDate) > 20 else { return }
        let present = FrameSink.isDevicePresent()
        if present != cameraPresent {
            cameraPresent = present
            // The camera came back with new IDs: reconnect instead of
            // sending frames to the old one.
            pumpQueue.sync { sink.stop(); sink.reset() }
            inUse = false  // re-checked just below, which restarts the feed if needed
            updateIcon()
        }
        let nowInUse = sink.isCameraInUse()
        if nowInUse != inUse {
            inUse = nowInUse
            applyState()
        }
    }

    private func applyState() {
        if inUse {
            pumpQueue.async { self.sink.start() }
            switch mode {
            case .live:
                camera.start()
                player.pause()
            case .loop:
                player.play()
                if !recordPhase.needsCamera { camera.stop() }
            }
        } else {
            pumpQueue.async { self.sink.stop() }
            player.pause()
            if !recordPhase.needsCamera { camera.stop() }
        }
        updateIcon()
    }

    /// Feeds the virtual camera at a steady 30 fps.
    private func startPump() {
        let t = DispatchSource.makeTimerSource(queue: pumpQueue)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(CamConfig.fps), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.sink.isStarted else { self.lastSent = nil; return }
            // While the new source warms up after a switch (webcam start-up,
            // first decoded loop frame), keep showing the last frame we sent
            // so the camera never falls back to its placeholder.
            let fresh = self.currentModeIsLoop ? self.player.currentFrame() : self.camera.latestFrame
            if let frame = fresh ?? self.lastSent {
                self.lastSent = frame
                self.sink.enqueue(frame)
            }
        }
        t.resume()
        pumpTimer = t
    }

    private var currentModeIsLoop: Bool {
        // Read from the pump queue; UserDefaults is thread-safe.
        UserDefaults.standard.string(forKey: "mode") == Mode.loop.rawValue
    }

    @objc private func setLive() { mode = .live }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func openExtensionSettings() {
        NSWorkspace.shared.open(ExtensionInstaller.settingsURL)
    }

    @objc private func openCameraPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
    }
    @objc private func setLoop() { mode = .loop }
    private func toggleMode() {
        mode = mode == .live ? .loop : .live
        hud.show(loop: mode == .loop, inUse: inUse)
    }

    // MARK: Recording

    /// Shows the overlay under the camera, counts down, then records.
    @objc private func recordLoop() {
        guard recordPhase == .idle else { return }
        camera.start()  // for the preview during the countdown
        let m = overlay.model
        m.phase = .countdown(Self.countdownSeconds)
        m.progress = 0
        m.secondsLeft = Int(Self.recordSeconds)
        m.canStop = false
        m.onCancel = { [weak self] in self?.cancelRecording() }
        m.onStop = { [weak self] in self?.camera.finishRecording() }
        overlay.show(frames: { [camera] in camera.latestFrame }, nearBuiltInCamera: camera.currentIsBuiltIn)
        setPhase(.countdown(Self.countdownSeconds))

        startRecordTimer(interval: 1) { [weak self] in
            guard let self, case .countdown(let n) = self.recordPhase else { return }
            if n > 1 {
                self.overlay.model.phase = .countdown(n - 1)
                self.setPhase(.countdown(n - 1))
            } else {
                self.startRecording()
            }
        }
    }

    private func startRecording() {
        overlay.model.phase = .recording
        setPhase(.recording(Int(Self.recordSeconds)))
        startRecordTimer(interval: 0.1) { [weak self] in
            guard let self, case .recording(let shown) = self.recordPhase else { return }
            // Footage actually captured, not wall-clock time: a camera that's slow
            // to deliver its first frame doesn't eat into the countdown.
            let elapsed = self.camera.recordedSeconds ?? 0
            let left = max(0, Int((Self.recordSeconds - elapsed).rounded(.up)))
            let m = self.overlay.model
            m.progress = min(1, elapsed / Self.recordSeconds)
            m.secondsLeft = left
            m.canStop = elapsed >= 2
            if left != shown { self.setPhase(.recording(left)) }
        }
        camera.record(seconds: Self.recordSeconds, to: Self.rawURL) { [weak self] result in
            self?.recordingEnded(result)
        }
    }

    /// Keeps ticking while a menu is open (default-mode timers pause then).
    private func startRecordTimer(interval: TimeInterval, _ tick: @escaping () -> Void) {
        recordTimer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { _ in tick() }
        RunLoop.main.add(t, forMode: .common)
        recordTimer = t
    }

    private func cancelRecording() {
        switch recordPhase {
        case .countdown:
            recordTimer?.invalidate()
            overlay.hide()
            setPhase(.idle)
            applyState()
        case .recording:
            camera.cancelRecording()  // reported back through recordingEnded
        default:
            break
        }
    }

    private func recordingEnded(_ result: Result<URL, Error>) {
        recordTimer?.invalidate()
        switch result {
        case .success(let raw):
            // Keep the overlay up, frozen on the last frame, until the review opens.
            overlay.freezePreview()
            overlay.model.phase = .processing
            setPhase(.processing)
            applyState()
            Task {
                do {
                    try await LoopMaker.makePingPong(from: raw, to: Self.candidateURL)
                    try? FileManager.default.removeItem(at: raw)
                    await MainActor.run {
                        self.overlay.hide()
                        self.setPhase(.review)
                        self.review.show(candidate: Self.candidateURL, hasCurrentLoop: self.loopDate != nil,
                                         nearBuiltInCamera: self.camera.currentIsBuiltIn)
                    }
                } catch {
                    await MainActor.run {
                        self.overlay.hide()
                        self.setPhase(.idle)
                        self.showError(error)
                    }
                }
            }
        case .failure(let error):
            overlay.hide()
            setPhase(.idle)
            applyState()
            if case LoopError.cancelled = error { return }
            showError(error)
        }
    }

    private func wireReview() {
        review.onUse = { [weak self] in
            guard let self else { return }
            self.setPhase(.idle)
            do {
                try? FileManager.default.removeItem(at: Self.loopURL)
                try FileManager.default.moveItem(at: Self.candidateURL, to: Self.loopURL)
            } catch {
                self.showError(error)
                return
            }
            self.player.load(Self.loopURL)
            if self.inUse, self.mode == .loop { self.player.play() }
            self.updateIcon()
        }
        review.onRetake = { [weak self] in
            try? FileManager.default.removeItem(at: Self.candidateURL)
            self?.setPhase(.idle)
            self?.recordLoop()
        }
        review.onDiscard = { [weak self] in
            try? FileManager.default.removeItem(at: Self.candidateURL)
            self?.setPhase(.idle)
        }
    }

    private func setPhase(_ phase: RecordPhase) {
        recordPhase = phase
        updateIcon()
    }

    /// A webcam was plugged in or unplugged: the camera itself has already
    /// switched (see Camera); refresh the lists.
    private func devicesChanged() {
        // Looking up webcams connects to the camera system; wait until any camera update is done (see poll()).
        guard installer.isSettled else { return }
        settings.webcams = Camera.availableDevices().map { .init(id: $0.uniqueID, name: $0.localizedName) }
        syncSettings()
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Afterimage"
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func revealLoop() {
        NSWorkspace.shared.activateFileViewerSelecting([Self.loopURL])
    }

    @objc private func toggleLoginItem() {
        setOpenAtLogin(SMAppService.mainApp.status != .enabled)
    }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            showError(error)
        }
        syncSettings()
    }

    // MARK: Settings window

    @objc private func showSettings() {
        settings.webcams = Camera.availableDevices().map { .init(id: $0.uniqueID, name: $0.localizedName) }
        syncSettings()
        settingsWindow.show(model: settings)
    }

    private func wireSettings() {
        settings.onRecord = { [weak self] in self?.recordLoop() }
        settings.onApprove = { [weak self] in self?.openExtensionSettings() }
        settings.onAllowWebcam = { [weak self] in self?.openCameraPrivacy() }
        settings.onRevealLoop = { [weak self] in self?.revealLoop() }
        settings.onSelectWebcam = { [weak self] id in self?.camera.select(deviceID: id) }
        settings.onSetOpenAtLogin = { [weak self] on in self?.setOpenAtLogin(on) }
        settings.onSetLoop = { [weak self] loop in self?.mode = loop ? .loop : .live }
        settings.onRecordShortcut = { [weak self] in self?.startRecordingShortcut() }
        settings.onClearShortcut = { [weak self] in self?.hotKey.set(nil); self?.syncSettings() }
        settings.onCheckForUpdates = { [weak self] in self?.updater.checkForUpdates() }
        settings.onSetAutoCheckUpdates = { [weak self] on in self?.updater.checksAutomatically = on; self?.syncSettings() }
    }

    /// Captures the next key press in the settings window as the Live/Loop shortcut.
    private func startRecordingShortcut() {
        if shortcutMonitor != nil { stopRecordingShortcut(); return }  // clicking again cancels
        hotKey.suspend()
        settings.recordingShortcut = true
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {  // Esc
                self.stopRecordingShortcut()
            } else if let combo = HotKey.combo(from: event) {
                self.hotKey.set(combo)
                self.stopRecordingShortcut()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stopRecordingShortcut() {
        if let m = shortcutMonitor { NSEvent.removeMonitor(m) }
        shortcutMonitor = nil
        settings.recordingShortcut = false
        hotKey.resume()
        syncSettings()
    }

    private func syncSettings() {
        if installer.needsApproval {
            settings.cameraStatus = .needsApproval
        } else if cameraPresent {
            settings.cameraStatus = .ready
        } else if installer.isReady {
            // Installed, but switched off in System Settings.
            settings.cameraStatus = .turnedOff
        } else if !installStatus.isEmpty {
            settings.cameraStatus = .problem(installStatus)
        } else {
            settings.cameraStatus = .checking
        }
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        settings.webcamDenied = auth == .denied || auth == .restricted
        settings.hasLoop = loopDate != nil
        settings.loopText = loopDescription()
        settings.recordTitle = recordPhase.title
        settings.canRecord = recordPhase == .idle
        settings.openAtLogin = SMAppService.mainApp.status == .enabled
        // Looking up webcams connects to the camera system; wait until any camera update is done (see poll()).
        if installer.isSettled { settings.selectedWebcam = camera.currentDeviceID ?? "" }
        settings.shortcut = hotKey.combo?.display
        settings.showingLoop = mode == .loop
        settings.inUse = inUse
        settings.canUpdate = Updater.isAvailable
        settings.autoCheckUpdates = updater.checksAutomatically
    }

    @objc private func checkForUpdates() {
        updater.checkForUpdates()
    }

    @objc private func chooseWebcam(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        camera.select(deviceID: id)
    }

    // MARK: UI

    private var loopDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: Self.loopURL.path))?[.modificationDate] as? Date
    }

    private func updateIcon() {
        syncSettings()
        guard let button = statusItem?.button else { return }
        button.imagePosition = .imageLeading
        switch recordPhase {
        case .countdown(let n), .recording(let n):
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
            button.title = " \(n)"
            return
        default: break
        }
        // Three states you can tell apart at a glance:
        //   nothing watching → normal glyph
        //   showing live     → white glyph on green
        //   showing the loop → white glyph on orange
        button.title = recordPhase == .processing ? " …" : ""
        switch (inUse, mode) {
        case (false, _):
            button.image = MenuIcon.image(mode == .live ? .liveIdle : .loopIdle)
            button.toolTip = "Afterimage: no app is using the camera (\(mode == .live ? "Live" : "Loop") is selected)"
        case (true, .live):
            button.image = MenuIcon.highlighted(.liveActive, color: MenuIcon.liveColor)
            button.toolTip = "Afterimage: showing your live webcam"
        case (true, .loop):
            button.image = MenuIcon.highlighted(.loopActive, color: MenuIcon.loopColor)
            button.toolTip = "Afterimage: showing your loop"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = inUse ? "In use — showing \(mode == .live ? "live webcam" : "loop")" : "Not in use"
        menu.addItem(withTitle: header, action: nil, keyEquivalent: "").isEnabled = false
        if installer.needsApproval {
            menu.addItem(withTitle: "Approve Camera in System Settings…", action: #selector(openExtensionSettings), keyEquivalent: "")
        } else if installer.isReady && !cameraPresent {
            menu.addItem(withTitle: "Turn On Camera in System Settings…", action: #selector(openExtensionSettings), keyEquivalent: "")
        } else if !installStatus.isEmpty {
            menu.addItem(withTitle: installStatus, action: nil, keyEquivalent: "").isEnabled = false
        }
        let camAuth = AVCaptureDevice.authorizationStatus(for: .video)
        if camAuth == .denied || camAuth == .restricted {
            menu.addItem(withTitle: "Allow Webcam Access in System Settings…", action: #selector(openCameraPrivacy), keyEquivalent: "")
        }
        menu.addItem(.separator())

        let live = menu.addItem(withTitle: "Live", action: #selector(setLive), keyEquivalent: "")
        live.state = mode == .live ? .on : .off
        let loop = menu.addItem(withTitle: "Loop", action: #selector(setLoop), keyEquivalent: "")
        loop.state = mode == .loop ? .on : .off
        menu.addItem(.separator())

        let rec = menu.addItem(withTitle: recordPhase.title, action: #selector(recordLoop), keyEquivalent: "")
        rec.isEnabled = recordPhase == .idle
        menu.addItem(withTitle: loopDescription(), action: nil, keyEquivalent: "").isEnabled = false
        if loopDate != nil {
            menu.addItem(withTitle: "Show Loop in Finder", action: #selector(revealLoop), keyEquivalent: "")
        }
        menu.addItem(.separator())
        let webcamItem = menu.addItem(withTitle: "Webcam", action: nil, keyEquivalent: "")
        let webcams = NSMenu()
        let current = camera.currentDeviceID
        for d in Camera.availableDevices() {
            let item = webcams.addItem(withTitle: d.localizedName, action: #selector(chooseWebcam(_:)), keyEquivalent: "")
            item.representedObject = d.uniqueID
            item.state = d.uniqueID == current ? .on : .off
            item.target = self
        }
        webcamItem.submenu = webcams
        let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        // Own selector rather than NSApplication.terminate(_:), which macOS 26
        // recognizes as a standard action and decorates with an icon.
        if Updater.isAvailable {
            menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(withTitle: "Quit Afterimage", action: #selector(quit), keyEquivalent: "q")

        for item in menu.items where item.action != nil {
            item.target = self
        }
    }

    private func loopDescription() -> String {
        guard let date = loopDate else { return "No loop recorded yet" }
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return "Loop recorded today at \(time)" }
        if Calendar.current.isDateInYesterday(date) { return "⚠︎ Loop is from yesterday at \(time)" }
        return "⚠︎ Loop is from \(date.formatted(date: .abbreviated, time: .omitted))"
    }
}

/// Where a loop recording is: overlay countdown, recording, building the loop, waiting for review.
private enum RecordPhase: Equatable {
    case idle, countdown(Int), recording(Int), processing, review  // Ints are seconds left

    /// The webcam must stay on through the countdown (for the preview) and the recording.
    var needsCamera: Bool {
        switch self {
        case .countdown, .recording: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .idle: "Record Loop"
        case .countdown: "Get ready…"
        case .recording(let n): "Recording… \(n)"
        case .processing: "Making loop…"
        case .review: "Reviewing new loop…"
        }
    }
}
