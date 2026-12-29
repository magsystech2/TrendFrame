@preconcurrency import AVFoundation
import AVKit
import SwiftUI
import UIKit

// LineCut's camera, with photos added. Fix anything the two share in both apps.

/// What the chosen camera can do, for the buttons on screen.
struct Lens: Equatable, Sendable {
    /// Zoom steps as people know them from the Camera app: 0.5x, 1x, 2x.
    var steps: [Double] = [1]
    var zoom: ClosedRange<Double> = 1...1
    var hasLight = false
}

/// What to get the camera ready for: photos, or clips as sharp as the videos TrendFrame makes.
struct CameraSetup: Equatable, Sendable { var films = false, uhd = false, steady = true }

struct Mic: Identifiable, Equatable, Sendable { let id: String, name: String }

/// What working with one camera and with two have in common.
class CameraBase: NSObject, @unchecked Sendable {
    enum Trouble: Error { case denied, missing }
    let queue = DispatchQueue(label: "trendframe.camera")
    /// The camera whose picture fills the screen.
    var device: AVCaptureDevice?

    func start(front: Bool, setup: CameraSetup, mic: String) async throws -> Lens { throw Trouble.missing }
    func photo(_ done: @escaping @Sendable (Data?) -> Void) { done(nil) }
    func record(upTo seconds: Double, _ done: @escaping @Sendable (URL?) -> Void) { done(nil) }
    func stopRecording() {}
    /// Lets go of the camera. `leaving` also gives the sound back to the user's own music.
    func close(leaving: Bool) async {}
    /// How loud the microphone is right now, 0 to 1. Nothing when it isn't in use.
    var loudness: Double? { nil }
    /// Shows the live picture in a view.
    func show(in view: UIView) {}
    func devicePoint(_ place: CGPoint, in view: UIView) -> CGPoint { place }

    /// The Simulator has none.
    static let isAvailable: Bool = {
        #if DEBUG
        if demo != nil || demoIsOff { return true }
        #endif
        return AVCaptureDevice.default(for: .video) != nil
    }()

    /// Where a clip goes while it is filmed. What is left there is cleared at the next launch.
    static func newFilm() -> URL { ClipStorage.temporaryURL(for: "camera-\(UUID().uuidString).mov") }

    static func loudness(_ link: AVCaptureConnection?) -> Double {
        guard let power = link?.audioChannels.first?.averagePowerLevel else { return 0 }
        return min(1, max(0, (Double(power) + 50) / 45))
    }

    /// Nothing works without the camera. Without the microphone, clips are silent.
    static func ask(sound: Bool) async throws {
        #if DEBUG
        if demoIsOff { throw Trouble.denied }
        #endif
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw Trouble.denied }
        if sound { _ = await AVCaptureDevice.requestAccess(for: .audio) }
    }
    static var mayHear: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    func prepareSound(mic: String) throws {
        let audio = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP]
        if #available(iOS 26.0, *) { options.insert(.bluetoothHighQualityRecording) }
        try audio.setCategory(.playAndRecord, mode: .videoRecording, options: options)
        try audio.setActive(true)
        use(mic: mic)
    }

    /// Back to how the app starts: the user's own music may go on.
    func leaveSound() {
        let audio = AVAudioSession.sharedInstance()
        try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        try? audio.setCategory(.ambient, mode: .default, options: [])
    }

    /// Sets the size, at the speed TrendFrame's videos have. Call with the device locked.
    func set(_ device: AVCaptureDevice, _ format: AVCaptureDevice.Format) {
        device.activeFormat = format
        let one = CMTime(value: 1, timescale: 30)
        device.activeVideoMinFrameDuration = one
        device.activeVideoMaxFrameDuration = one
    }

    /// The zoom steps this camera has.
    func steps(_ device: AVCaptureDevice, front: Bool) -> Lens {
        var lens = Lens()
        lens.hasLight = device.hasTorch
        let unit = device.zoomUnit
        let low = device.minAvailableVideoZoomFactor * unit, high = min(device.maxAvailableVideoZoomFactor * unit, front ? 4 : 10)
        lens.zoom = low...max(low, high)
        let far = device.virtualDeviceSwitchOverVideoZoomFactors.map { ($0.doubleValue * unit * 10).rounded() / 10 }.filter { $0 > 2 }
        lens.steps = ((low < 0.95 ? [low] : []) + [1, 2] + far).filter { $0 <= high + 0.01 }
        return lens
    }

    func zoomToOne(_ device: AVCaptureDevice) { device.videoZoomFactor = device.factor(1) }

    /// The widest ordinary-color format of this size.
    func format(_ device: AVCaptureDevice, uhd: Bool, both: Bool = false) -> AVCaptureDevice.Format? {
        func top(_ format: AVCaptureDevice.Format) -> Double { format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        return device.formats.filter { format in
            let size = format.formatDescription.dimensions, kind = format.formatDescription.mediaSubType.rawValue
            return size.width == (uhd ? 3840 : 1920) && size.height == (uhd ? 2160 : 1080) && top(format) >= 30 && (!both || format.isMultiCamSupported)
                && (kind == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || kind == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        }
        .min { a, b in
            if a.isVideoBinned != b.isVideoBinned { return !a.isVideoBinned }
            if abs(a.videoFieldOfView - b.videoFieldOfView) > 0.5 { return a.videoFieldOfView > b.videoFieldOfView }
            return top(a) < top(b)
        }
    }

    // MARK: While the picture is live

    func adjust(_ change: @escaping @Sendable (AVCaptureDevice) -> Void) {
        queue.async { [self] in
            guard let device = device, (try? device.lockForConfiguration()) != nil else { return }
            change(device)
            device.unlockForConfiguration()
        }
    }

    func zoom(_ shown: Double, smooth: Bool) {
        adjust { device in
            if smooth { device.ramp(toVideoZoomFactor: device.factor(shown), withRate: 8) } else { device.cancelVideoZoomRamp(); device.videoZoomFactor = device.factor(shown) }
        }
    }

    func light(_ on: Bool) { adjust { if $0.hasTorch, $0.isTorchAvailable { $0.torchMode = on ? .on : .off } } }

    /// Focuses and measures light at a point. Locked, both stay put when things move.
    func focus(_ point: CGPoint, locked: Bool) {
        adjust { device in
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
            let focus: AVCaptureDevice.FocusMode = locked ? .autoFocus : .continuousAutoFocus
            let light: AVCaptureDevice.ExposureMode = locked ? .autoExpose : .continuousAutoExposure
            if device.isFocusModeSupported(focus) { device.focusMode = focus }
            if device.isExposureModeSupported(light) { device.exposureMode = light }
            device.setExposureTargetBias(0)
        }
    }

    func brightness(_ stops: Double) {
        adjust { $0.setExposureTargetBias(min(max(Float(stops), $0.minExposureTargetBias), $0.maxExposureTargetBias)) }
    }

    // MARK: Microphone

    static var mics: [Mic] { (AVAudioSession.sharedInstance().availableInputs ?? []).map { Mic(id: $0.uid, name: $0.portName) } }

    func choose(mic: String) { queue.async { [self] in use(mic: mic) } }

    func use(mic: String) {
        let audio = AVAudioSession.sharedInstance(), all = audio.availableInputs ?? []
        // Left alone, a plugged-in microphone wins over the iPhone's. Earphones are used only when chosen: they sound worse.
        let wireless: [AVAudioSession.Port] = [.bluetoothHFP, .bluetoothLE, .bluetoothA2DP, .carAudio]
        let pick = all.first { $0.uid == mic } ?? all.first { $0.portType != .builtInMic && !wireless.contains($0.portType) } ?? all.first { $0.portType == .builtInMic }
        try? audio.setPreferredInput(pick)
    }

    func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<T, Error>) in
            queue.async { next.resume(with: Result { try work() }) }
        }
    }

    #if DEBUG
    /// The Simulator has no camera. Launched with -camera.demo YES, back.jpg, front.jpg and clip1.mov to clip3.mov from
    /// Documents stand in for it.
    static let demo: URL? = UserDefaults.standard.bool(forKey: "camera.demo") ? .documentsDirectory : nil
    /// -camera.demo off is a camera TrendFrame may not use.
    static let demoIsOff = UserDefaults.standard.string(forKey: "camera.demo") == "off"
    #endif
}

private extension AVCaptureDevice {
    /// Turns the camera's own zoom into the one people know, where 1x is the ordinary lens.
    var zoomUnit: Double {
        if #available(iOS 18.0, *) { return displayVideoZoomFactorMultiplier }
        // With an ultra wide lens the camera starts there, and its first step is the ordinary lens.
        guard constituentDevices.contains(where: { $0.deviceType == .builtInUltraWideCamera }), let first = virtualDeviceSwitchOverVideoZoomFactors.first else { return 1 }
        return 1 / first.doubleValue
    }
    /// The camera's own zoom for one people know.
    func factor(_ shown: Double) -> Double { min(max(shown / zoomUnit, minAvailableVideoZoomFactor), maxAvailableVideoZoomFactor) }
}

/// One camera, for photos and clips. All of its work happens on one queue, as AVFoundation asks.
final class Camera: CameraBase, AVCaptureFileOutputRecordingDelegate, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let films = AVCaptureMovieFileOutput()
    private let photos = AVCapturePhotoOutput()
    private var picture: AVCaptureDeviceInput?
    private var voice: AVCaptureDeviceInput?
    /// How the iPhone is held, so that what is taken sideways comes out wide.
    private var level: AVCaptureDevice.RotationCoordinator?
    private var taken: (@Sendable (Data?) -> Void)?
    private var finished: (@Sendable (URL?) -> Void)?
    /// Asked to stop before the film had started rolling.
    private var stopsEarly = false
    private var usedSound = false

    override func start(front: Bool, setup: CameraSetup, mic: String) async throws -> Lens {
        #if DEBUG
        if Self.demo != nil { return demoLens(front) }
        #endif
        try await Self.ask(sound: setup.films)
        let lens = try await run { [self] in
            // Setting up the sound here, rather than leaving it to the session, is what makes the choice of microphone stick.
            session.automaticallyConfiguresApplicationAudioSession = false
            try addOutputs()
            return try use(front: front, setup, mic: mic)
        }
        try await run { [self] in session.startRunning() }
        return lens
    }

    /// Another side, or clips instead of photos, while the picture stays on.
    func change(front: Bool, setup: CameraSetup, mic: String) async throws -> Lens {
        #if DEBUG
        if Self.demo != nil { return demoLens(front) }
        #endif
        try await Self.ask(sound: setup.films)
        return try await run { [self] in try use(front: front, setup, mic: mic) }
    }

    private func addOutputs() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for output in [photos, films] as [AVCaptureOutput] {
            guard session.canAddOutput(output) else { throw Trouble.missing }
            session.addOutput(output)
        }
    }

    private func use(front: Bool, _ setup: CameraSetup, mic: String) throws -> Lens {
        // The camera that joins several lenses comes first, so zooming moves between them by itself.
        let kinds: [AVCaptureDevice.DeviceType] = front ? [.builtInTrueDepthCamera, .builtInWideAngleCamera]
            : [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: kinds, mediaType: .video, position: front ? .front : .back).devices
        guard let device = kinds.lazy.compactMap({ kind in found.first { $0.deviceType == kind } }).first else { throw Trouble.missing }
        try arrange(device, setup, mic: mic)
        self.device = device
        level = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        // The new size brings a zoom range of its own, so this comes last.
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        zoomToOne(device)
        return steps(device, front: front)
    }

    private func arrange(_ device: AVCaptureDevice, _ setup: CameraSetup, mic: String) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if picture?.device != device {
            let input = try AVCaptureDeviceInput(device: device), old = picture
            if let old { session.removeInput(old) }
            guard session.canAddInput(input) else {
                if let old, session.canAddInput(old) { session.addInput(old) }
                throw Trouble.missing
            }
            session.addInput(input)
            picture = input
        }
        listen(setup.films, mic: mic)
        guard setup.films, let format = (setup.uhd ? format(device, uhd: true) : nil) ?? format(device, uhd: false) else {
            // Photos at their very best.
            if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
            return
        }
        session.sessionPreset = .inputPriority
        try device.lockForConfiguration()
        set(device, format)
        device.unlockForConfiguration()
        if let link = films.connection(with: .video), link.isVideoStabilizationSupported { link.preferredVideoStabilizationMode = setup.steady ? .auto : .off }
    }

    /// The microphone is in use only for clips: iOS shows an orange dot as long as it is.
    private func listen(_ on: Bool, mic: String) {
        if !on {
            if let voice { session.removeInput(voice) }
            voice = nil
        } else if voice == nil, Self.mayHear, let device = AVCaptureDevice.default(for: .audio), (try? prepareSound(mic: mic)) != nil {
            usedSound = true
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
            session.addInput(input)
            voice = input
        }
    }

    override var loudness: Double? {
        #if DEBUG
        if Self.demo != nil { return 0.6 }
        #endif
        return voice == nil ? nil : Self.loudness(films.connection(with: .audio))
    }

    /// Upright the way the iPhone is held now.
    private func turn(_ output: AVCaptureOutput) {
        guard let link = output.connection(with: .video), let angle = level?.videoRotationAngleForHorizonLevelCapture, link.isVideoRotationAngleSupported(angle) else { return }
        link.videoRotationAngle = angle
    }

    // MARK: A photo

    override func photo(_ done: @escaping @Sendable (Data?) -> Void) {
        #if DEBUG
        if let demo = Self.demo { done(try? Data(contentsOf: demo.appending(path: demoFront ? "front.jpg" : "back.jpg"))); return }
        #endif
        queue.async { [self] in
            guard session.isRunning, photos.connection(with: .video)?.isActive == true else { done(nil); return }
            turn(photos)
            taken = done
            photos.capturePhoto(with: photos.availablePhotoCodecTypes.contains(.hevc) ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc]) : AVCapturePhotoSettings(), delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        hand(error == nil ? photo.fileDataRepresentation() : nil)
    }
    /// Always comes last, also when there is no photo.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: Error?) { hand(nil) }

    private func hand(_ data: Data?) {
        queue.async { [self] in
            taken?(data)
            taken = nil
        }
    }

    // MARK: A clip

    override func record(upTo seconds: Double, _ done: @escaping @Sendable (URL?) -> Void) {
        #if DEBUG
        if let demo = Self.demo { finished = done; next = demo.appending(path: "clip\(count % 3 + 1).mov"); count += 1; return }
        #endif
        queue.async { [self] in
            guard session.isRunning, films.connection(with: .video)?.isActive == true else { done(nil); return }
            turn(films)
            finished = done
            stopsEarly = false
            films.maxRecordedDuration = CMTime(seconds: seconds, preferredTimescale: 600)
            films.minFreeDiskSpaceLimit = 500 * 1024 * 1024 // stop while the clip can still be saved
            films.startRecording(to: Self.newFilm(), recordingDelegate: self)
        }
    }

    override func stopRecording() {
        #if DEBUG
        if Self.demo != nil, let next {
            let copy = Self.newFilm()
            finished?((try? FileManager.default.copyItem(at: next, to: copy)) == nil ? nil : copy)
            finished = nil
            return
        }
        #endif
        queue.async { [self] in if films.isRecording { films.stopRecording() } else { stopsEarly = true } }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo url: URL, from connections: [AVCaptureConnection]) {
        queue.async { [self] in if stopsEarly { stopsEarly = false; films.stopRecording() } }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        // Reaching the time limit reports an error, but the clip is good.
        let good = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        if !good { try? FileManager.default.removeItem(at: url) }
        finished?(good ? url : nil)
        finished = nil
    }

    // MARK: Showing and closing

    override func close(leaving: Bool) async {
        await withCheckedContinuation { next in
            queue.async { [self] in
                if films.isRecording { films.stopRecording() }
                session.stopRunning()
                if leaving, usedSound { leaveSound() }
                next.resume()
            }
        }
    }

    private lazy var live = AVCaptureVideoPreviewLayer(session: session)
    override func show(in view: UIView) {
        #if DEBUG
        if let demo = Self.demo {
            view.layer.contents = UIImage(contentsOfFile: demo.appending(path: demoFront ? "front.jpg" : "back.jpg").path)?.cgImage
            view.layer.contentsGravity = .resizeAspectFill
            return
        }
        #endif
        live.videoGravity = .resizeAspectFill
        if live.superlayer !== view.layer { view.layer.addSublayer(live) }
        live.frame = view.bounds
    }
    override func devicePoint(_ place: CGPoint, in view: UIView) -> CGPoint { live.captureDevicePointConverted(fromLayerPoint: place) }

    #if DEBUG
    private var next: URL?
    private var count = 0
    private var demoFront = false
    private func demoLens(_ front: Bool) -> Lens {
        demoFront = front
        return front ? Lens(steps: [1, 2], zoom: 1...4) : Lens(steps: [0.5, 1, 2, 5], zoom: 0.5...10, hasLight: true)
    }
    #endif
}

/// The live picture. Tap to focus, hold to lock, slide up or down for brightness, pinch to zoom.
struct CameraPreview: UIViewRepresentable {
    let camera: CameraBase
    /// Where it was touched on screen, the same place for the camera, and whether to lock.
    let focus: (CGPoint, CGPoint, Bool) -> Void
    let brighten: (Double, _ began: Bool) -> Void
    let pinch: (Double, _ began: Bool) -> Void
    let shoot: () -> Void

    final class Host: UIView {
        var owner: CameraPreview?
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            owner?.camera.show(in: self)
            CATransaction.commit()
        }
        @objc func tapped(_ touch: UITapGestureRecognizer) { focus(touch, locked: false) }
        @objc func held(_ touch: UILongPressGestureRecognizer) { if touch.state == .began { focus(touch, locked: true) } }
        @objc func pinched(_ touch: UIPinchGestureRecognizer) { owner?.pinch(touch.scale, touch.state == .began) }
        @objc func slid(_ touch: UIPanGestureRecognizer) { owner?.brighten(-touch.translation(in: self).y / 120, touch.state == .began) }
        private func focus(_ touch: UIGestureRecognizer, locked: Bool) {
            let place = touch.location(in: self)
            owner?.focus(place, owner?.camera.devicePoint(place, in: self) ?? place, locked)
        }
    }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.backgroundColor = UIColor(white: 0.13, alpha: 1)
        view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(Host.tapped)))
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: view, action: #selector(Host.held)))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: view, action: #selector(Host.pinched)))
        let slide = UIPanGestureRecognizer(target: view, action: #selector(Host.slid))
        slide.maximumNumberOfTouches = 1
        view.addGestureRecognizer(slide)
        // The volume buttons take the picture too, as in the Camera app.
        if #available(iOS 17.2, *) { view.addInteraction(AVCaptureEventInteraction { [weak view] event in if event.phase == .ended { view?.owner?.shoot() } }) }
        return view
    }
    func updateUIView(_ view: Host, context: Context) { view.owner = self; view.setNeedsLayout() }
}
