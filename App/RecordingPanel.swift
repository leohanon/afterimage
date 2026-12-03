import AppKit
import AVFoundation
import CoreImage

/// A small window pinned to the top middle of the screen, right under where
/// webcams sit, that floats above everything while you record a loop. It shows
/// what the webcam is capturing with the time left and a Stop button, then
/// plays the finished loop with a Redo button.
final class RecordingPanel: NSObject {
    var onStop: () -> Void = {}
    var onCancel: () -> Void = {}
    var onRedo: () -> Void = {}

    /// Supplies the latest webcam frame while recording.
    var liveFrame: () -> CVPixelBuffer? = { nil }
    /// Supplies how many seconds have been captured so far (nil before the first frame).
    var recordedSeconds: () -> Double? = { nil }

    private static let videoSize = NSSize(width: 320, height: 180)
    private static let inset: CGFloat = 8
    private static let barHeight: CGFloat = 32

    private var panel: FloatingPanel?
    private let video = VideoView(frame: .zero)
    private let badge = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let timeLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let leftButton = NSButton()
    private let rightButton = NSButton()

    private var timer: Timer?
    private var total = 10.0
    private var lastFrame: CVPixelBuffer?
    private var reviewPlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var leftAction: () -> Void = {}
    private var rightAction: () -> Void = {}

    var isVisible: Bool { panel?.isVisible ?? false }

    // MARK: States

    /// Live view of the webcam with a countdown, Stop, and Cancel.
    func showRecording(seconds: Double) {
        stopReview()
        total = seconds
        lastFrame = nil
        video.showImage(nil)
        setBadge("● REC", color: .systemRed)
        progress.isHidden = false
        progress.maxValue = seconds
        progress.doubleValue = 0
        timeLabel.isHidden = false
        timeLabel.stringValue = "Starting…"
        spinner.isHidden = true
        spinner.stopAnimation(nil)
        setButton(leftButton, title: "Cancel", symbol: "xmark", tint: nil, action: { [weak self] in self?.onCancel() })
        setButton(rightButton, title: "Stop", symbol: "stop.fill", tint: .systemRed, action: { [weak self] in self?.onStop() })
        leftButton.isHidden = false
        rightButton.isHidden = false
        // Enabled once recording has really begun (first frame), so a press
        // during camera start-up can't slip in before there's anything to stop.
        leftButton.isEnabled = false
        rightButton.isEnabled = false
        present()

        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)  // keep updating while a menu is open
        timer = t
        tick()
    }

    /// Freezes on the last frame while the loop is being built.
    func showProcessing() {
        timer?.invalidate()
        timer = nil
        setBadge("Making loop…", color: .white)
        progress.isHidden = true
        timeLabel.isHidden = true
        spinner.isHidden = false
        spinner.startAnimation(nil)
        leftButton.isHidden = true
        rightButton.isHidden = true
    }

    /// Plays the finished loop on repeat, with Redo and Done.
    func showReview(url: URL) {
        timer?.invalidate()
        timer = nil
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        progress.isHidden = true
        timeLabel.isHidden = false
        timeLabel.stringValue = "Your new loop"
        setBadge("LOOP", color: MenuIcon.loopColor)
        setButton(leftButton, title: "Redo", symbol: "arrow.counterclockwise", tint: nil, action: { [weak self] in self?.onRedo() })
        setButton(rightButton, title: "Done", symbol: "checkmark", tint: .controlAccentColor, action: { [weak self] in self?.close() })
        leftButton.isHidden = false
        rightButton.isHidden = false
        leftButton.isEnabled = true
        rightButton.isEnabled = true

        stopReview()
        let item = AVPlayerItem(url: url)
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: item)
        reviewPlayer = player
        video.showPlayer(player)
        player.play()
        present()
    }

    func close() {
        timer?.invalidate()
        timer = nil
        stopReview()
        spinner.stopAnimation(nil)
        lastFrame = nil
        video.showImage(nil)
        panel?.orderOut(nil)
    }

    // MARK: Internals

    private func tick() {
        if let frame = liveFrame(), frame !== lastFrame {
            lastFrame = frame
            video.showImage(frame)
        }
        guard let done = recordedSeconds() else { return }  // camera still warming up
        leftButton.isEnabled = true
        rightButton.isEnabled = true
        progress.doubleValue = min(done, total)
        let left = max(0, Int((total - done).rounded(.up)))
        timeLabel.stringValue = "\(left)s left"
    }

    private func stopReview() {
        reviewPlayer?.pause()
        looper?.disableLooping()
        looper = nil
        reviewPlayer = nil
        video.showPlayer(nil)
    }

    private func setBadge(_ text: String, color: NSColor) {
        badge.stringValue = text
        badge.textColor = color
        badge.sizeToFit()
        let w = badge.frame.width + 14
        badge.frame = NSRect(x: 8, y: Self.videoSize.height - 26, width: w, height: 18)
    }

    private func setButton(_ button: NSButton, title: String, symbol: String, tint: NSColor?, action: @escaping () -> Void) {
        button.title = title
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageLeading
        button.bezelColor = tint
        if button === leftButton { leftAction = action } else { rightAction = action }
    }

    @objc private func leftPressed() { leftAction() }
    @objc private func rightPressed() { rightAction() }

    private func present() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // Top middle of the main display (the one with the menu bar), just
        // under the menu bar: as close to the webcam as a window can get, so
        // you're looking at the camera while you watch yourself.
        if let screen = NSScreen.screens.first {
            let f = screen.visibleFrame
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: (screen.frame.midX - size.width / 2).rounded(),
                                         y: f.maxY - size.height - 6))
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> FloatingPanel {
        let i = Self.inset, vs = Self.videoSize
        let size = NSSize(width: vs.width + 2 * i, height: vs.height + Self.barHeight + 3 * i)
        let p = FloatingPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.appearance = NSAppearance(named: .darkAqua)

        let content = NSView(frame: NSRect(origin: .zero, size: size))
        content.wantsLayer = true
        content.layer?.cornerRadius = 14
        content.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor

        // Video on top, controls along the bottom.
        video.frame = NSRect(x: i, y: Self.barHeight + 2 * i, width: vs.width, height: vs.height)
        content.addSubview(video)

        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 5
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        video.addSubview(badge)

        let barY = i
        let buttonW: CGFloat = 84
        for (b, x, sel) in [(leftButton, i, #selector(leftPressed)),
                            (rightButton, size.width - i - buttonW, #selector(rightPressed))] {
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.target = self
            b.action = sel
            b.frame = NSRect(x: x, y: barY, width: buttonW, height: Self.barHeight)
            content.addSubview(b)
        }
        rightButton.keyEquivalent = "\r"

        let midX = i + buttonW + 10
        let midW = size.width - 2 * midX
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.controlSize = .small
        progress.frame = NSRect(x: midX, y: barY + 19, width: midW, height: 10)
        content.addSubview(progress)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        timeLabel.textColor = NSColor.white.withAlphaComponent(0.85)
        timeLabel.alignment = .center
        timeLabel.frame = NSRect(x: midX, y: barY + 1, width: midW, height: 16)
        content.addSubview(timeLabel)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.frame = NSRect(x: (size.width - 16) / 2, y: barY + 8, width: 16, height: 16)
        spinner.isHidden = true
        content.addSubview(spinner)

        p.contentView = content
        return p
    }
}

/// Borderless panels can't take clicks on their buttons unless they can become
/// key; being non-activating, this never pulls focus away from your call.
private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Shows either still frames (live preview) or a player (review), mirrored
/// like a video call's self-view so moving left looks like moving left.
private final class VideoView: NSView {
    private let imageLayer = CALayer()
    private let playerLayer = AVPlayerLayer()
    private let context = CIContext()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        for l in [imageLayer, playerLayer] as [CALayer] {
            l.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
            layer?.addSublayer(l)
        }
        imageLayer.contentsGravity = .resizeAspectFill
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [imageLayer, playerLayer] as [CALayer] {
            l.bounds = bounds
            l.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        CATransaction.commit()
    }

    func showImage(_ frame: CVPixelBuffer?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let frame {
            // Render at the view's pixel size; copying out also means the
            // camera can reuse its buffer without the preview tearing.
            let scale = (window?.backingScaleFactor ?? 2) * bounds.width / CGFloat(CVPixelBufferGetWidth(frame))
            let image = CIImage(cvPixelBuffer: frame).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            imageLayer.contents = context.createCGImage(image, from: image.extent)
        } else if playerLayer.isHidden {
            imageLayer.contents = nil
        }
        CATransaction.commit()
    }

    func showPlayer(_ player: AVPlayer?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.player = player
        playerLayer.isHidden = player == nil
        imageLayer.isHidden = player != nil
        CATransaction.commit()
    }
}
