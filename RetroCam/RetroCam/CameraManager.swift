import AVFoundation
import CoreImage
import ImageIO
import Photos
import UIKit

final class PreviewLayerView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.contentsGravity = .resizeAspect
        layer.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func display(_ image: CGImage) { layer.contents = image }
}

final class CameraManager: NSObject, ObservableObject,
                           AVCaptureVideoDataOutputSampleBufferDelegate,
                           AVCapturePhotoCaptureDelegate {

    // UI state
    @Published var preset: LookPreset = LookPreset.all[1] { didSet { syncLook() } }
    @Published var adj = Adjustments() { didSet { syncLook() } }
    @Published var position: AVCaptureDevice.Position = .back
    @Published var flashOn = false
    @Published var denied = false
    @Published var message: String?
    @Published var thumb: UIImage?
    @Published var zoom: CGFloat = 1
    @Published var exposureBias: Float = 0

    weak var previewView: PreviewLayerView?

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "retrocam.session")
    private var device: AVCaptureDevice?
    private var configured = false

    private let ciContext = CIContext(options: [.workingColorSpace: NSNull()])
    private let lock = NSLock()
    private var livePreset = LookPreset.all[1]
    private var liveAdj = Adjustments()
    private var leakSeed = UInt64.random(in: 1...UInt64.max)

    override init() {
        super.init()
        syncLook()
    }

    private func syncLook() {
        lock.lock()
        livePreset = preset
        liveAdj = adj
        lock.unlock()
    }

    private func look() -> (LookPreset, Adjustments, UInt64) {
        lock.lock(); defer { lock.unlock() }
        return (livePreset, liveAdj, leakSeed)
    }

    /// New light leak position for the next shot (called after each capture).
    private func rerollLeak() {
        lock.lock()
        leakSeed = UInt64.random(in: 1...UInt64.max)
        lock.unlock()
    }

    private func post(_ text: String) {
        DispatchQueue.main.async {
            self.message = text
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if self.message == text { self.message = nil }
            }
        }
    }

    // MARK: Session

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.configureAndRun() } else { DispatchQueue.main.async { self.denied = true } }
            }
        default:
            DispatchQueue.main.async { self.denied = true }
        }
    }

    private func configureAndRun() {
        queue.async {
            if !self.configured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo
                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                self.videoOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "retrocam.frames"))
                if self.session.canAddOutput(self.videoOutput) { self.session.addOutput(self.videoOutput) }
                if self.session.canAddOutput(self.photoOutput) { self.session.addOutput(self.photoOutput) }
                self.session.commitConfiguration()
                self.setInput(position: .back)
                self.configured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    private func setInput(position: AVCaptureDevice.Position) {
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: dev) else { return }
        session.beginConfiguration()
        for i in session.inputs { session.removeInput(i) }
        if session.canAddInput(input) { session.addInput(input) }
        for output in [videoOutput as AVCaptureOutput, photoOutput as AVCaptureOutput] {
            if let c = output.connection(with: .video) {
                if #available(iOS 17.0, *) {
                    if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
                } else if c.isVideoOrientationSupported {
                    c.videoOrientation = .portrait
                }
                if c.isVideoMirroringSupported {
                    c.automaticallyAdjustsVideoMirroring = false
                    c.isVideoMirrored = (position == .front)
                }
            }
        }
        session.commitConfiguration()
        device = dev
        if (try? dev.lockForConfiguration()) != nil {
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            dev.unlockForConfiguration()
        }
        DispatchQueue.main.async {
            self.position = position
            self.zoom = 1
            self.exposureBias = 0
        }
    }

    func flip() {
        let next: AVCaptureDevice.Position = (position == .back) ? .front : .back
        queue.async { self.setInput(position: next) }
    }

    func setZoom(_ factor: CGFloat) {
        guard let d = device else { return }
        let z = max(1, min(factor, min(d.activeFormat.videoMaxZoomFactor, 8)))
        if (try? d.lockForConfiguration()) != nil {
            d.videoZoomFactor = z
            d.unlockForConfiguration()
            DispatchQueue.main.async { self.zoom = z }
        }
    }

    func setExposure(_ bias: Float) {
        guard let d = device else { return }
        let b = max(d.minExposureTargetBias, min(bias, d.maxExposureTargetBias))
        if (try? d.lockForConfiguration()) != nil {
            d.setExposureTargetBias(b, completionHandler: nil)
            d.unlockForConfiguration()
            DispatchQueue.main.async { self.exposureBias = b }
        }
    }

    // MARK: Live preview

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var ci = CIImage(cvPixelBuffer: pb)
        // Keep the preview cheap: work at roughly 1000px on the long side.
        let longSide = max(ci.extent.width, ci.extent.height)
        let s = min(1, 1000 / longSide)
        if s < 1 { ci = ci.transformed(by: CGAffineTransform(scaleX: s, y: s)) }

        let (p, a, seed) = look()
        let out = FilterEngine.apply(ci, preset: p, adj: a, date: Date(), seed: seed)
        if let cg = ciContext.createCGImage(out, from: out.extent) {
            DispatchQueue.main.async { self.previewView?.display(cg) }
        }
    }

    // MARK: Capture

    func capture() {
        let settings = AVCapturePhotoSettings()
        if let d = device, d.hasFlash, photoOutput.supportedFlashModes.contains(.on) {
            settings.flashMode = flashOn ? .on : .off
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else {
            post("Capture failed")
            return
        }
        process(data: data)
    }

    /// Applies the current look to image data (camera or imported) and saves it to Photos.
    func process(data: Data) {
        let (p, a, seed) = look()
        rerollLeak()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let ci = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
                self.post("Could not read image")
                return
            }
            let out = FilterEngine.apply(ci, preset: p, adj: a, date: Date(), seed: seed)
            let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            // Keep the source color space (iPhone photos are Display P3). Tagging P3 pixels
            // as sRGB would make every saved photo look washed out.
            guard let space = ci.colorSpace.flatMap({ $0.model == .rgb ? $0 : nil })
                    ?? CGColorSpace(name: CGColorSpace.sRGB),
                  let jpeg = self.ciContext.jpegRepresentation(of: out, colorSpace: space, options: [quality: 0.92])
            else {
                self.post("Render failed")
                return
            }
            let small = UIImage(data: jpeg)?.preparingThumbnail(of: CGSize(width: 200, height: 200))
            DispatchQueue.main.async { self.thumb = small }
            self.save(jpeg)
        }
    }

    private func save(_ jpeg: Data) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.post("Allow Photos access in Settings")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: jpeg, options: nil)
            }, completionHandler: { ok, _ in
                self.post(ok ? "Saved" : "Save failed")
            })
        }
    }
}
