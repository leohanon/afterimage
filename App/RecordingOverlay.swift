import AppKit
import AVFoundation
import SwiftUI

// MARK: Recording overlay

/// What the recording overlay shows. AppDelegate drives it.
final class RecordingOverlayModel: ObservableObject {
    enum Phase: Equatable { case countdown(Int), recording, processing }

    @Published var phase: Phase = .countdown(3)
    @Published var progress = 0.0        // 0...1 while recording
    @Published var secondsLeft = 0
    @Published var canStop = false       // too short a clip makes a jittery loop

    var onStop: () -> Void = {}
    var onCancel: () -> Void = {}
}

/// A small floating panel just under the camera: a live picture of what's being
/// recorded, a countdown before it starts, then the time left and controls.
/// It sits next to the lens so glancing at it doesn't look like looking away.
final class RecordingOverlay {
    let model = RecordingOverlayModel()
    private var panel: NSPanel?

    private var previewTimer: Timer?

    /// `frames` returns the latest camera frame: the overlay shows exactly what gets recorded.
    func show(frames: @escaping () -> CVPixelBuffer?, nearBuiltInCamera: Bool) {
        let previewLayer = CALayer()
        previewLayer.contentsGravity = .resizeAspectFill
        previewLayer.backgroundColor = NSColor.black.cgColor
        previewTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            guard let frame = frames() else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            previewLayer.contents = frame
            CATransaction.commit()
        }
        RunLoop.main.add(t, forMode: .common)
        previewTimer = t
        let view = RecordingOverlayView(model: model, previewLayer: previewLayer)
        let host = DraggableHostingView(rootView: view)
        host.frame.size = host.fittingSize

        let p = OverlayPanel(contentRect: NSRect(origin: .zero, size: host.frame.size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isMovableByWindowBackground = true  // drag it aside if it covers something
        p.contentView = host
        p.setFrameOrigin(Self.originUnderCamera(size: host.frame.size, builtIn: nearBuiltInCamera))
        p.orderFrontRegardless()
        panel?.orderOut(nil)
        panel = p
    }

    /// Stops the live picture, leaving the last frame up (while the loop is being made).
    func freezePreview() {
        previewTimer?.invalidate()
        previewTimer = nil
    }

    func hide() {
        previewTimer?.invalidate()
        previewTimer = nil
        panel?.orderOut(nil)
        panel = nil
    }

    /// Top center of the screen the camera sits on, just under the menu bar.
    /// The Mac's own camera is above its built-in display; an external camera
    /// usually sits on the display you're using, so take the one with the mouse.
    static func originUnderCamera(size: NSSize, builtIn: Bool) -> NSPoint {
        let builtInScreen = NSScreen.screens.first {
            guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayIsBuiltin(id) != 0
        }
        let mouseScreen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        let screen = (builtIn ? builtInScreen : nil) ?? mouseScreen ?? NSScreen.main ?? NSScreen.screens[0]
        let f = screen.visibleFrame
        return NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - 8)
    }
}

/// Borderless panels can't take clicks on their controls unless they can become key.
/// Being non-activating, it does so without pulling the app (or Zoom's focus) forward.
private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Lets a drag anywhere outside the buttons move the panel.
private final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
}

private struct RecordingOverlayView: View {
    @ObservedObject var model: RecordingOverlayModel
    let previewLayer: CALayer

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                LayerView(layer: previewLayer, mirrored: true)
                switch model.phase {
                case .countdown(let n):
                    Color.black.opacity(0.35)
                    Text("\(n)")
                        .font(.system(size: 72, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(radius: 6)
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.easeOut(duration: 0.2), value: n)
                case .recording:
                    VStack {
                        HStack(spacing: 5) {
                            Circle().fill(.red).frame(width: 9, height: 9)
                            Text("REC").font(.caption.bold()).foregroundStyle(.white)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.5)))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Spacer()
                    }
                    .padding(8)
                case .processing:
                    Color.black.opacity(0.45)
                    ProgressView().controlSize(.large)
                }
            }
            .frame(width: 320, height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            ProgressView(value: model.progress)
                .progressViewStyle(.linear)
                .tint(.red)
                .opacity(model.phase == .recording ? 1 : 0.3)

            HStack {
                Text(statusText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Group {
                    Button("Cancel", action: model.onCancel)
                        .keyboardShortcut(.cancelAction)
                    Button("Stop", action: model.onStop)
                        .disabled(!model.canStop)
                        .help("Finish now and keep what's been recorded")
                }
                .opacity(model.phase == .processing ? 0 : 1)  // nothing to stop once it's recorded; keeps the size
                .disabled(model.phase == .processing)
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 344)
        .background(RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.8)))
        .environment(\.colorScheme, .dark)
    }

    private var statusText: String {
        switch model.phase {
        case .countdown: "Get ready…"
        case .recording: "\(model.secondsLeft)s left"
        case .processing: "Making loop…"
        }
    }
}

/// Hosts a Core Animation layer (camera preview or video), optionally mirrored
/// like a self-view so moving left moves left.
private struct LayerView: NSViewRepresentable {
    let layer: CALayer
    let mirrored: Bool

    func makeNSView(context: Context) -> NSView {
        let v = LayerHostView()
        v.wantsLayer = true
        v.hosted = layer
        v.mirrored = mirrored
        v.layer?.addSublayer(layer)
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class LayerHostView: NSView {
        var hosted: CALayer?
        var mirrored = false
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            // Size by bounds and position: `frame` is undefined once a layer has a transform.
            hosted?.bounds = CGRect(origin: .zero, size: bounds.size)
            hosted?.position = CGPoint(x: bounds.midX, y: bounds.midY)
            hosted?.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
            CATransaction.commit()
        }
    }
}

// MARK: Review window

/// Plays a freshly made loop so you can keep it or try again before it
/// replaces the one your calls see.
final class ReviewWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var decided = false

    var onUse: () -> Void = {}
    var onRetake: () -> Void = {}
    var onDiscard: () -> Void = {}

    func show(candidate: URL, hasCurrentLoop: Bool, nearBuiltInCamera: Bool) {
        close()
        decided = false
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: candidate))
        self.player = player
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill

        let view = ReviewView(
            layer: layer, hasCurrentLoop: hasCurrentLoop,
            onUse: { [weak self] in self?.decide(self?.onUse) },
            onRetake: { [weak self] in self?.decide(self?.onRetake) },
            onDiscard: { [weak self] in self?.decide(self?.onDiscard) })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        let w = NSWindow(contentViewController: host)
        w.setContentSize(host.view.fittingSize)
        w.title = "Review Loop"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.level = .floating
        w.setFrameOrigin(RecordingOverlay.originUnderCamera(size: w.frame.size, builtIn: nearBuiltInCamera))
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        player.play()
    }

    private func decide(_ action: (() -> Void)?) {
        guard !decided else { return }
        decided = true
        close()
        action?()
    }

    private func close() {
        player?.pause()
        looper = nil
        player = nil
        let w = window
        window = nil
        w?.delegate = nil
        w?.close()
    }

    /// Closing the window keeps the current loop.
    func windowWillClose(_ notification: Notification) {
        decide(onDiscard)
    }
}

private struct ReviewView: View {
    let layer: AVPlayerLayer
    let hasCurrentLoop: Bool
    let onUse: () -> Void
    let onRetake: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LayerView(layer: layer, mirrored: true)
                .frame(width: 480, height: 270)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(hasCurrentLoop ? "Your calls keep seeing your current loop until you choose Use This Loop."
                                : "This is what your calls will see in Loop mode.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Discard", action: onDiscard)
                Spacer()
                Button("Retake", action: onRetake)
                Button("Use This Loop", action: onUse)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .fixedSize()
    }
}
