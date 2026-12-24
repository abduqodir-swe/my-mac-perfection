import AVFoundation
import Core

/// Камера. Работает, только пока открыта запись или проверка лица; кадры никуда не пишутся.
nonisolated final class FaceCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "mmp.face.camera", qos: .userInitiated)
    // Ниже — только с `queue`.
    private var ready = false
    private var onFrame: (@Sendable (CVPixelBuffer) -> Void)?

    enum Failure: Error { case noCamera, refused }

    static var device: AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) ?? AVCaptureDevice.default(for: .video)
    }

    func start(_ frame: @escaping @Sendable (CVPixelBuffer) -> Void) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                do {
                    try configure()
                    onFrame = frame
                    if !session.isRunning { session.startRunning() }
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            onFrame = nil
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure() throws {
        guard !ready else { return }
        guard let dev = Self.device else { throw Failure.noCamera }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let input = try AVCaptureDeviceInput(device: dev)
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(out) else { throw Failure.refused }
        session.addInput(input)
        session.addOutput(out)
        // Кадры — как видит камера, не зеркально: от этого зависит, где право.
        if let c = out.connection(with: .video), c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = false
        }
        for p in [AVCaptureSession.Preset.hd1280x720, .vga640x480] where session.canSetSessionPreset(p) {
            session.sessionPreset = p
            break
        }
        ready = true
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let px = CMSampleBufferGetImageBuffer(b) else { return }
        onFrame?(px)
    }
}
