@preconcurrency import AVFoundation
import CoreImage
import Foundation
import Observation
import SwiftUI
import UIKit

/// Nonisolated AVCaptureVideoDataOutput delegate that downscales camera frames to <= 640px
/// JPEG (~30-55KB) at ~1 FPS on a dedicated serial capture queue without touching @MainActor.
private final class LiveCameraFrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let lock = NSLock()
    private var lastFrameUptime: TimeInterval = 0
    private let minIntervalSeconds: TimeInterval
    private let maxDimension: CGFloat
    private let jpegQuality: CGFloat
    private let onJPEGFrame: @Sendable (Data) -> Void

    init(
        fps: Double = 1.0,
        maxDimension: CGFloat = 640,
        jpegQuality: CGFloat = 0.62,
        onJPEGFrame: @escaping @Sendable (Data) -> Void
    ) {
        self.minIntervalSeconds = 1.0 / max(0.25, fps)
        self.maxDimension = maxDimension
        self.jpegQuality = jpegQuality
        self.onJPEGFrame = onJPEGFrame
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let due = (now - lastFrameUptime) >= minIntervalSeconds
        if due { lastFrameUptime = now }
        lock.unlock()
        guard due, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return }

        let longest = max(extent.width, extent.height)
        let scaled: CIImage
        if longest > maxDimension {
            let scale = maxDimension / longest
            scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            scaled = ciImage
        }

        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return }
        let uiImage = UIImage(cgImage: cgImage)
        guard let jpeg = uiImage.jpegData(compressionQuality: jpegQuality), !jpeg.isEmpty else { return }
        onJPEGFrame(jpeg)
    }
}

/// Manages live camera capture for Gemini 4 Live "Point & Organize" visual grounding.
/// Uses a shared serial hardware queue across sheet enter/exit cycles, disables automatic
/// AVAudioSession hijacking so LiveCompanionEngine's VP-IO AEC stays intact, tracks dynamic
/// horizon-level rotation via AVCaptureDevice.RotationCoordinator (including iPhone Duo
/// fold/unfold transitions), and recovers automatically from session interruptions.
@MainActor
@Observable
final class LiveCameraCaptureBridge {
    var isRunning = false
    var isStarting = false
    var isInterrupted = false
    var position: AVCaptureDevice.Position = .back
    var statusError: String?
    var framesSent = 0
    /// Incremented whenever the active camera device or session restarts so the preview layer re-syncs cleanly.
    var sessionGeneration = 0

    let captureSession = AVCaptureSession()
    private(set) var activeDevice: AVCaptureDevice?
    var onJPEGFrame: (@MainActor (Data) -> Void)?

    /// Shared serial hardware queue guarantees rapid sheet close -> reopen never races two AVCaptureSessions.
    private static let sharedSessionQueue = DispatchQueue(label: "com.meeker.live.camera.session.shared")
    private let outputQueue = DispatchQueue(label: "com.meeker.live.camera.output", qos: .utility)
    private var frameDelegate: LiveCameraFrameDelegate?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var notificationTokens: [NSObjectProtocol] = []
    private var startAttemptId = 0

    init() {
        // CRITICAL: Never let AVCaptureSession hijack AVAudioSession away from LiveCompanionEngine's
        // hardware VoiceProcessingIO (.voiceChat) echo-cancelling audio graph!
        captureSession.automaticallyConfiguresApplicationAudioSession = false
        installSessionObservers()
    }

    func start() async -> Bool {
        if isRunning { return true }
        guard !isStarting else { return false }
        isStarting = true
        isInterrupted = false
        statusError = nil
        startAttemptId += 1
        let attempt = startAttemptId

        defer { isStarting = false }

        let authorized = await requestCameraPermission()
        guard attempt == startAttemptId else { return false }
        guard authorized else {
            statusError = "Camera access denied — enable Camera in iOS Settings → Meeker."
            return false
        }

        let targetPosition = position
        let delegate = LiveCameraFrameDelegate(fps: 1.0, maxDimension: 640, jpegQuality: 0.62) { [weak self] jpeg in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, !self.isInterrupted else { return }
                self.framesSent += 1
                self.onJPEGFrame?(jpeg)
            }
        }
        self.frameDelegate = delegate

        let session = captureSession
        let outQ = outputQueue
        let initialAngle = Self.currentInterfaceCaptureAngle(for: targetPosition)

        let result: (device: AVCaptureDevice?, output: AVCaptureVideoDataOutput?, error: String?) = await withCheckedContinuation { continuation in
            Self.sharedSessionQueue.async {
                session.automaticallyConfiguresApplicationAudioSession = false
                session.beginConfiguration()
                session.sessionPreset = .vga640x480
                for existing in session.inputs { session.removeInput(existing) }
                for existing in session.outputs { session.removeOutput(existing) }

                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: targetPosition)
                        ?? AVCaptureDevice.default(for: .video) else {
                    session.commitConfiguration()
                    continuation.resume(returning: (nil, nil, "No camera available on this device."))
                    return
                }

                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    guard session.canAddInput(input) else {
                        session.commitConfiguration()
                        continuation.resume(returning: (nil, nil, "Could not attach camera input."))
                        return
                    }
                    session.addInput(input)

                    let output = AVCaptureVideoDataOutput()
                    output.alwaysDiscardsLateVideoFrames = true
                    output.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelBufferPixelFormatType_32BGRA_Safe,
                    ]
                    output.setSampleBufferDelegate(delegate, queue: outQ)
                    guard session.canAddOutput(output) else {
                        session.commitConfiguration()
                        continuation.resume(returning: (nil, nil, "Could not attach video frame output."))
                        return
                    }
                    session.addOutput(output)
                    if let conn = output.connection(with: .video) {
                        if conn.isVideoRotationAngleSupported(initialAngle) {
                            conn.videoRotationAngle = initialAngle
                        }
                        if targetPosition == .front && conn.isVideoMirroringSupported {
                            conn.isVideoMirrored = true
                        }
                    }
                    session.commitConfiguration()
                    if !session.isRunning {
                        session.startRunning()
                    }
                    continuation.resume(returning: (device, output, nil))
                } catch {
                    session.commitConfiguration()
                    continuation.resume(returning: (nil, nil, "Camera failed: \(error.localizedDescription)"))
                }
            }
        }

        guard attempt == startAttemptId else {
            // Cancelled/stopped while starting — ensure hardware is shut down cleanly.
            stop()
            return false
        }

        if let errorMsg = result.error {
            statusError = errorMsg
            activeDevice = nil
            videoOutput = nil
            isRunning = false
            return false
        }

        activeDevice = result.device
        videoOutput = result.output
        isRunning = true
        isInterrupted = false
        sessionGeneration += 1
        return true
    }

    /// Updates the outgoing JPEG capture connection angle whenever device/interface orientation changes
    /// (called by LiveCameraPreviewView's RotationCoordinator so Gemini always sees upright video!).
    func updateCaptureRotationAngle(_ angle: CGFloat) {
        guard let output = videoOutput else { return }
        let pos = position
        Self.sharedSessionQueue.async {
            guard let conn = output.connection(with: .video) else { return }
            if conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
            if conn.isVideoMirroringSupported {
                conn.isVideoMirrored = (pos == .front)
            }
        }
    }

    func stop() {
        startAttemptId += 1
        let wasActive = isRunning || isStarting || captureSession.isRunning
        isRunning = false
        isStarting = false
        isInterrupted = false
        activeDevice = nil
        videoOutput = nil
        frameDelegate = nil
        guard wasActive else { return }

        let session = captureSession
        Self.sharedSessionQueue.async {
            if session.isRunning {
                session.stopRunning()
            }
            session.beginConfiguration()
            for existing in session.inputs { session.removeInput(existing) }
            for existing in session.outputs { session.removeOutput(existing) }
            session.commitConfiguration()
        }
    }

    func flipCamera() async {
        position = (position == .back) ? .front : .back
        if isRunning {
            stop()
            _ = await start()
        }
    }

    func tearDownObservers() {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
    }

    private func installSessionObservers() {
        let nc = NotificationCenter.default
        let session = captureSession

        notificationTokens.append(
            nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning else { return }
                    self.isInterrupted = true
                }
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning else { return }
                    self.isInterrupted = false
                    self.sessionGeneration += 1
                    let cap = self.captureSession
                    Self.sharedSessionQueue.async {
                        if !cap.isRunning {
                            cap.startRunning()
                        }
                    }
                }
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning else { return }
                    // Recover cleanly from Duo fold/unfold camera hardware handoff glitches.
                    self.stop()
                    try? await Task.sleep(for: .milliseconds(250))
                    _ = await self.start()
                }
            }
        )
    }

    private static func currentInterfaceCaptureAngle(for position: AVCaptureDevice.Position) -> CGFloat {
        let orientation = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .effectiveGeometry.interfaceOrientation
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?
                .interfaceOrientation
            ?? .portrait
        switch orientation {
        case .portrait:
            return 90
        case .portraitUpsideDown:
            return 270
        case .landscapeLeft:
            // Home/charging port on left: back camera needs 180°, front needs 0°
            return position == .front ? 0 : 180
        case .landscapeRight:
            // Home/charging port on right: back camera needs 0°, front needs 180°
            return position == .front ? 180 : 0
        default:
            return 90
        }
    }

    private func requestCameraPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}

private let kCVPixelBufferPixelFormatType_32BGRA_Safe: OSType = kCVPixelFormatType_32BGRA

/// Hardware-accelerated live camera viewfinder rendered inside LiveCompanionSheet when camera mode is active.
/// Properly detaches `previewLayer.session = nil` in `dismantleUIView` (preventing blank viewfinders when
/// SwiftUI rebuilds views across iPhone Duo fold/unfold transitions!) and dynamically tracks horizon-level
/// rotation via `AVCaptureDevice.RotationCoordinator`.
struct LiveCameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let device: AVCaptureDevice?
    let sessionGeneration: Int
    var onCaptureAngleChange: ((CGFloat) -> Void)? = nil

    final class PreviewHostView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onLayoutOrWindowChange: (() -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.frame = bounds
            CATransaction.commit()
            onLayoutOrWindowChange?()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onLayoutOrWindowChange?()
        }
    }

    @MainActor
    final class Coordinator {
        private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
        private var previewAngleObservation: NSKeyValueObservation?
        private var captureAngleObservation: NSKeyValueObservation?
        private var orientationObserver: NSObjectProtocol?
        private weak var attachedDevice: AVCaptureDevice?
        private weak var hostView: PreviewHostView?
        var onCaptureAngleChange: ((CGFloat) -> Void)?

        func attach(to view: PreviewHostView, session: AVCaptureSession, device: AVCaptureDevice?) {
            self.hostView = view
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if view.previewLayer.session !== session {
                view.previewLayer.session = session
            }
            view.previewLayer.videoGravity = .resizeAspectFill
            view.previewLayer.frame = view.bounds
            CATransaction.commit()

            view.onLayoutOrWindowChange = { [weak self] in
                MainActor.assumeIsolated {
                    self?.applyCurrentRotation()
                }
            }

            if orientationObserver == nil {
                orientationObserver = NotificationCenter.default.addObserver(
                    forName: UIDevice.orientationDidChangeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.applyCurrentRotation()
                    }
                }
            }

            if attachedDevice !== device {
                rebuildRotationCoordinator(for: device, previewLayer: view.previewLayer)
            } else {
                applyCurrentRotation()
            }
        }

        private func rebuildRotationCoordinator(for device: AVCaptureDevice?, previewLayer: AVCaptureVideoPreviewLayer) {
            previewAngleObservation?.invalidate()
            previewAngleObservation = nil
            captureAngleObservation?.invalidate()
            captureAngleObservation = nil
            rotationCoordinator = nil
            attachedDevice = device

            guard let device else { return }
            let rc = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            self.rotationCoordinator = rc

            previewAngleObservation = rc.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] coord, _ in
                let angle = coord.videoRotationAngleForHorizonLevelPreview
                Task { @MainActor [weak self] in
                    self?.applyPreviewAngle(angle)
                }
            }

            captureAngleObservation = rc.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coord, _ in
                let angle = coord.videoRotationAngleForHorizonLevelCapture
                Task { @MainActor [weak self] in
                    self?.onCaptureAngleChange?(angle)
                }
            }
        }

        func applyCurrentRotation() {
            guard let rc = rotationCoordinator else { return }
            applyPreviewAngle(rc.videoRotationAngleForHorizonLevelPreview)
            onCaptureAngleChange?(rc.videoRotationAngleForHorizonLevelCapture)
        }

        private func applyPreviewAngle(_ angle: CGFloat) {
            guard let conn = hostView?.previewLayer.connection else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
            CATransaction.commit()
        }

        func detach(from view: PreviewHostView) {
            previewAngleObservation?.invalidate()
            previewAngleObservation = nil
            captureAngleObservation?.invalidate()
            captureAngleObservation = nil
            if let obs = orientationObserver {
                NotificationCenter.default.removeObserver(obs)
                orientationObserver = nil
            }
            rotationCoordinator = nil
            attachedDevice = nil
            view.onLayoutOrWindowChange = nil
            // CRITICAL: Detach session immediately so no stale invisible previewLayer steals frames!
            view.previewLayer.session = nil
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        context.coordinator.onCaptureAngleChange = onCaptureAngleChange
        context.coordinator.attach(to: view, session: session, device: device)
        return view
    }

    func updateUIView(_ uiView: PreviewHostView, context: Context) {
        _ = sessionGeneration
        context.coordinator.onCaptureAngleChange = onCaptureAngleChange
        context.coordinator.attach(to: uiView, session: session, device: device)
    }

    static func dismantleUIView(_ uiView: PreviewHostView, coordinator: Coordinator) {
        coordinator.detach(from: uiView)
    }
}
