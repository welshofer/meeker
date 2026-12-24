@preconcurrency import AVFoundation
import CoreImage
import Foundation
import MeekerCore
import Observation
import SwiftUI
import UIKit

/// Nonisolated AVCaptureVideoDataOutput delegate that downscales camera frames to <= 640px
/// JPEG (~30-55KB) at ~1 FPS on a dedicated serial capture queue without touching @MainActor.
private final class LiveCameraFrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let lock = NSLock()
    private var orientation: (angle: CGFloat, mirrored: Bool)?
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

    func setOrientation(angle: CGFloat, mirrored: Bool) {
        lock.withLock { orientation = (angle, mirrored) }
    }

    func clearOrientation() {
        lock.withLock { orientation = nil }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFrameUptime >= minIntervalSeconds,
              let orientation = lock.withLock({ self.orientation }),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrameUptime = now

        autoreleasepool {
            // Rotate only the sampled frame on the serial output queue.
            let ciImage = LiveCameraFrame.oriented(
                CIImage(cvPixelBuffer: pixelBuffer),
                rotationAngle: orientation.angle,
                mirrored: orientation.mirrored
            )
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
    @ObservationIgnored private var captureSession: AVCaptureSession?
    @ObservationIgnored private var videoDataOutput: AVCaptureVideoDataOutput?
    @ObservationIgnored private(set) lazy var preview = LiveCameraPreview()
    var onJPEGFrame: (@MainActor (Data) -> Void)?

    /// Shared serial hardware queue guarantees rapid sheet close -> reopen never races two AVCaptureSessions.
    private static let sharedSessionQueue = DispatchQueue(label: "com.meeker.live.camera.session.shared")
    private let outputQueue = DispatchQueue(label: "com.meeker.live.camera.output", qos: .utility)
    private var frameDelegate: LiveCameraFrameDelegate?
    @ObservationIgnored nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []
    private var startAttemptId = 0
    private var isFlipping = false
    private var recoveryPolicy = LiveCameraRecoveryPolicy(
        maxConsecutiveRetries: 3,
        resetWindowSeconds: 15,
        baseBackoffMilliseconds: 250
    )

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func sessionForCapture() -> AVCaptureSession {
        if let captureSession { return captureSession }
        let session = AVCaptureSession()
        #if !targetEnvironment(macCatalyst)
        // Voice chat owns the audio session and its echo cancellation.
        session.automaticallyConfiguresApplicationAudioSession = false
        #endif
        captureSession = session
        installSessionObservers(for: session)
        preview.connect(to: session)
        return session
    }

    func start() async -> Bool {
        if isRunning { return true }
        guard !isStarting else { return false }
        _ = recoveryPolicy.consumeForegroundRecovery()
        isStarting = true
        isInterrupted = false
        statusError = nil
        startAttemptId += 1
        let attempt = startAttemptId

        defer { if attempt == startAttemptId { isStarting = false } }

        let authorized = await requestCameraPermission()
        guard attempt == startAttemptId else { return false }
        guard authorized else {
            statusError = "Camera access denied — enable Camera in iOS Settings → Meeker."
            return false
        }

        let targetPosition = position
        let delegate = LiveCameraFrameDelegate(fps: 1.0, maxDimension: 640, jpegQuality: 0.62) { [weak self] jpeg in
            Task { @MainActor [weak self] in
                guard let self, self.startAttemptId == attempt, self.isRunning, !self.isInterrupted else { return }
                self.framesSent += 1
                self.onJPEGFrame?(jpeg)
            }
        }
        self.frameDelegate = delegate

        let session = sessionForCapture()
        let outQ = outputQueue

        let result: (device: AVCaptureDevice?, output: AVCaptureVideoDataOutput?, error: String?) = await withCheckedContinuation { continuation in
            Self.sharedSessionQueue.async {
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
                    output.setSampleBufferDelegate(delegate, queue: outQ)
                    guard session.canAddOutput(output) else {
                        session.commitConfiguration()
                        continuation.resume(returning: (nil, nil, "Could not attach video frame output."))
                        return
                    }
                    session.addOutput(output)

                    // Query availableVideoPixelFormatTypes AFTER connecting input + output to the session
                    // (AVCaptureVideoDataOutput.h / TN3121) so the format matches the active device format.
                    Self.applyPreferredPixelFormat(on: output)

                    // Changing a data output's rotation while running rebuilds the capture
                    // pipeline. Keep its buffers in native sensor orientation for the call.
                    guard Self.pinNativeOrientation(on: output) else {
                        session.commitConfiguration()
                        continuation.resume(returning: (nil, nil, "Could not configure camera orientation."))
                        return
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

        // stop() already queued teardown behind this attempt. Leave any newer start alone.
        guard attempt == startAttemptId else { return false }
        guard let device = result.device else {
            statusError = result.error
            stop()
            return false
        }

        if device.position == .front || device.position == .back {
            position = device.position
        }
        videoDataOutput = result.output
        preview.observeRotation(of: device, delegate: delegate)
        isRunning = true
        isInterrupted = false
        return true
    }

    private nonisolated static func applyPreferredPixelFormat(on output: AVCaptureVideoDataOutput) {
        let available = output.availableVideoPixelFormatTypes
        guard !available.isEmpty else {
            if !(output.videoSettings?.isEmpty ?? true) {
                output.videoSettings = [:]
            }
            return
        }
        let preferred = LiveCameraCapturePolicy.preferredPixelFormat(from: available)
        let current = output.videoSettings?[kCVPixelBufferPixelFormatTypeKey as String] as? OSType
        if current != preferred {
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: preferred,
            ]
        }
    }

    @discardableResult
    private nonisolated static func pinNativeOrientation(on output: AVCaptureVideoDataOutput) -> Bool {
        guard let conn = output.connection(with: .video), conn.isVideoRotationAngleSupported(0) else {
            return false
        }
        conn.videoRotationAngle = 0
        if conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = false
        }
        return true
    }

    func stop() {
        stop(preserveForegroundRecovery: false)
    }

    private func stop(preserveForegroundRecovery: Bool) {
        startAttemptId += 1
        if !preserveForegroundRecovery {
            recoveryPolicy.reset()
            isInterrupted = false
        }
        guard isRunning || isStarting else { return }
        isRunning = false
        isStarting = false
        isInterrupted = preserveForegroundRecovery
        preview.stopObservingRotation()
        frameDelegate = nil
        videoDataOutput = nil

        guard let session = captureSession else { return }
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

    /// Atomically swaps camera inputs inside a single configuration transaction, retaining the
    /// live `AVCaptureVideoDataOutput`, `LiveCameraFrameDelegate`, and Metal `CIContext` without
    /// blacking out the viewfinder or mutating `position` when no alternate camera is available.
    func flipCamera() async {
        guard isRunning, !isStarting, !isFlipping,
              let session = captureSession,
              let delegate = frameDelegate else { return }
        isFlipping = true
        defer { isFlipping = false }

        let attempt = startAttemptId
        let targetPosition: AVCaptureDevice.Position = (position == .back) ? .front : .back
        let retainedOutput = videoDataOutput

        let result: (device: AVCaptureDevice?, error: String?, rolledBack: Bool) = await withCheckedContinuation { continuation in
            Self.sharedSessionQueue.async {
                guard session.isRunning else {
                    continuation.resume(returning: (nil, nil, false))
                    return
                }
                guard let nextDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: targetPosition) else {
                    // Single-camera hardware (e.g. Mac webcam): keep active feed and position unchanged.
                    continuation.resume(returning: (nil, nil, false))
                    return
                }
                if session.inputs.contains(where: { ($0 as? AVCaptureDeviceInput)?.device.uniqueID == nextDevice.uniqueID }) {
                    // Already running on this exact physical camera — skip redundant swap.
                    continuation.resume(returning: (nil, nil, false))
                    return
                }

                let newInput: AVCaptureDeviceInput
                do {
                    newInput = try AVCaptureDeviceInput(device: nextDevice)
                } catch {
                    continuation.resume(returning: (nil, "Could not switch camera: \(error.localizedDescription)", false))
                    return
                }

                session.beginConfiguration()
                let previousInputs = session.inputs
                for existing in previousInputs {
                    session.removeInput(existing)
                }

                let activeOutput = retainedOutput ?? session.outputs.compactMap({ $0 as? AVCaptureVideoDataOutput }).first

                guard session.canAddInput(newInput) else {
                    for existing in previousInputs where session.canAddInput(existing) {
                        session.addInput(existing)
                    }
                    // Re-adding previous inputs creates brand-new AVCaptureConnections with default
                    // portrait rotation & auto-mirroring; re-pin native orientation before commit.
                    if let activeOutput {
                        Self.applyPreferredPixelFormat(on: activeOutput)
                        Self.pinNativeOrientation(on: activeOutput)
                    }
                    session.commitConfiguration()
                    continuation.resume(returning: (nil, "Could not attach switched camera input.", true))
                    return
                }

                session.addInput(newInput)
                if let activeOutput {
                    Self.applyPreferredPixelFormat(on: activeOutput)
                    Self.pinNativeOrientation(on: activeOutput)
                }
                // Pause frame encoding across the brief window until @MainActor observeRotation
                // installs the new camera's horizon angle & mirroring flag.
                delegate.clearOrientation()
                session.commitConfiguration()
                continuation.resume(returning: (nextDevice, nil, false))
            }
        }

        guard attempt == startAttemptId, isRunning else { return }
        guard let switchedDevice = result.device else {
            if result.rolledBack {
                preview.refreshPreviewAngle()
            }
            if let error = result.error {
                statusError = error
            }
            return
        }

        statusError = nil
        position = targetPosition
        preview.observeRotation(of: switchedDevice, delegate: delegate)
    }

    func tearDownObservers() {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
    }

    private func installSessionObservers(for session: AVCaptureSession) {
        let nc = NotificationCenter.default

        notificationTokens.append(
            nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning else { return }
                    self.isInterrupted = true
                }
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning, let cap = self.captureSession else { return }
                    let attempt = self.startAttemptId
                    await withCheckedContinuation { continuation in
                        Self.sharedSessionQueue.async {
                            if !cap.isRunning { cap.startRunning() }
                            continuation.resume()
                        }
                    }
                    guard self.startAttemptId == attempt else { return }
                    self.isInterrupted = false
                    self.preview.refreshPreviewAngle()
                }
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let isForeground = UIApplication.shared.applicationState == .active
                    let decision = self.recoveryPolicy.recordRuntimeError(
                        at: now,
                        isForegroundActive: isForeground
                    )
                    switch decision {
                    case .deferUntilForeground:
                        // Do not burn hardware retries while backgrounded/inactive; resume when foregrounded.
                        self.stop(preserveForegroundRecovery: true)
                    case .exhausted:
                        self.stop(preserveForegroundRecovery: false)
                        self.statusError = "Camera paused after repeated hardware errors — tap Camera to retry."
                    case .retryAfterMilliseconds(let delayMs):
                        // Recover cleanly from Duo fold/unfold camera hardware handoff glitches with exponential backoff.
                        self.stop(preserveForegroundRecovery: true)
                        let attempt = self.startAttemptId
                        try? await Task.sleep(for: .milliseconds(delayMs))
                        guard self.startAttemptId == attempt else { return }
                        guard UIApplication.shared.applicationState == .active else {
                            self.recoveryPolicy.deferRecoveryUntilForeground()
                            return
                        }
                        _ = await self.start()
                    }
                }
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isRunning, !self.isStarting else { return }
                    guard self.recoveryPolicy.consumeForegroundRecovery() else { return }
                    _ = await self.start()
                }
            }
        )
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

/// The session owns one viewfinder across portrait, landscape and fold transitions.
/// UIKit sizes its backing layer. Layout never reconfigures the camera.
final class LiveCameraPreview: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    private var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewObservation: NSKeyValueObservation?
    private var captureObservation: NSKeyValueObservation?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        previewLayer.videoGravity = .resizeAspectFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    fileprivate func connect(to session: AVCaptureSession) {
        previewLayer.session = session
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The coordinator reports zero for a layer outside the view hierarchy.
        refreshPreviewAngle()
    }

    fileprivate func observeRotation(of device: AVCaptureDevice, delegate: LiveCameraFrameDelegate) {
        stopObservingRotation()
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator

        // RotationCoordinator normally delivers on the main queue; guard against off-main KVO
        // delivery during Duo fold/unfold or sheet teardown so Swift 6 never traps.
        previewObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.refreshPreviewAngle() }
            } else {
                Task { @MainActor [weak self] in self?.refreshPreviewAngle() }
            }
        }
        let mirrored = device.position == .front
        captureObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { coordinator, _ in
            delegate.setOrientation(angle: coordinator.videoRotationAngleForHorizonLevelCapture, mirrored: mirrored)
        }
    }

    fileprivate func refreshPreviewAngle() {
        guard window != nil, let rotationCoordinator, let connection = previewLayer.connection else { return }
        let angle = rotationCoordinator.videoRotationAngleForHorizonLevelPreview
        guard connection.videoRotationAngle != angle, connection.isVideoRotationAngleSupported(angle) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        connection.videoRotationAngle = angle
        CATransaction.commit()
    }

    fileprivate func stopObservingRotation() {
        previewObservation?.invalidate()
        previewObservation = nil
        captureObservation?.invalidate()
        captureObservation = nil
        rotationCoordinator = nil
    }
}

/// Only the lightweight container changes when SwiftUI swaps the two layouts.
/// Moving the same subview preserves the preview connection and rotation observers.
struct LiveCameraPreviewView: UIViewRepresentable {
    let preview: LiveCameraPreview

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.clipsToBounds = true
        preview.frame = host.bounds
        host.addSubview(preview)
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
