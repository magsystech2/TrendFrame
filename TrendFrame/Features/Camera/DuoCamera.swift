@preconcurrency import AVFoundation
import CoreImage
import UIKit
import Vision

/// The front and back camera together, from LineCut. The two pictures are laid over each other as they arrive, so what shows is what
/// gets filmed or photographed.
final class DuoCamera: CameraBase, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    static var isSupported: Bool {
        #if DEBUG
        if demo != nil { return true }
        #endif
        return AVCaptureMultiCamSession.isMultiCamSupported
    }
    static let size = CGSize(width: 1080, height: 1920)

    private let session = AVCaptureMultiCamSession()
    private var cameras: [Bool: AVCaptureDevice] = [:] // front or not
    private var outputs: [Bool: AVCaptureVideoDataOutput] = [:]
    /// How far the pictures of each camera are turned to stand upright.
    private var turns: [Bool: CGFloat] = [:]
    private let sound = AVCaptureAudioDataOutput()
    private let screen = AVSampleBufferDisplayLayer()

    // Everything below belongs to the flow queue, where pictures and sound arrive.
    private let flow = DispatchQueue(label: "trendframe.duo", qos: .userInteractive)
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var largeIsFront = false
    private var inset = Inset.usual
    private var follows = true
    private var follower = FaceFollower()
    private var framing = Framing.wide
    private var hidden = false
    private var latest: (picture: CVPixelBuffer, time: CMTime)?
    private var recent: [(picture: CVPixelBuffer, time: CMTime)] = []
    private var heard: [CMSampleBuffer] = []
    private var film: FilmWriter?
    private var limit = Double.infinity
    private var finished: (@Sendable (URL?) -> Void)?
    /// Gets the next picture as a photo.
    private var wanting: (@Sendable (Data?) -> Void)?
    private var hears = false
    private var frames = 0
    private var looking = false

    func place(_ inset: Inset) { flow.async { [self] in self.inset = inset } }
    func follow(_ on: Bool) { flow.async { [self] in follows = on; if !on { fresh() } } }
    func frame(_ framing: Framing) { flow.async { [self] in self.framing = framing; follower.framing = framing } }
    private func fresh() { follower = FaceFollower(); follower.framing = framing }

    /// Takes the small picture away at once. Letting go of a camera takes the iPhone about a second, and nobody should watch that.
    func hideSmall() {
        flow.async { [self] in
            (hidden, recent) = (true, [])
            if let latest, let whole = drawn(latest.picture, nil) { display(whole, at: latest.time) }
            latest = nil
        }
    }

    // MARK: Setting up

    override func start(front: Bool, setup: CameraSetup, mic: String) async throws -> Lens {
        #if DEBUG
        if Self.demo != nil { flow.async { [self] in largeIsFront = front }; startDemo(); return demoLens(front) }
        #endif
        try await Self.ask(sound: setup.films)
        let lens = try await run { [self] in
            session.automaticallyConfiguresApplicationAudioSession = false
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            hears = setup.films && Self.mayHear
            if hears { try prepareSound(mic: mic) }
            try connect(steady: setup.steady)
            guard let large = cameras[front] else { throw Trouble.missing }
            device = large
            return steps(large, front: front)
        }
        flow.async { [self] in largeIsFront = front }
        try await run { [self] in
            session.startRunning()
            guard session.isRunning else { throw Trouble.missing }
        }
        return lens
    }

    /// Two cameras share one budget. Each try asks for less until it fits.
    private func connect(steady: Bool) throws {
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInDualWideCamera, .builtInWideAngleCamera]
        let faces: [AVCaptureDevice.DeviceType] = [.builtInTrueDepthCamera, .builtInWideAngleCamera]
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: kinds + [.builtInTrueDepthCamera], mediaType: .video, position: .unspecified)
        for kind in kinds {
            for face in faces {
                guard let back = found.devices.first(where: { $0.deviceType == kind && $0.position == .back }),
                      let front = found.devices.first(where: { $0.deviceType == face && $0.position == .front }),
                      found.supportedMultiCamDeviceSets.contains(where: { $0.isSuperset(of: [back, front]) }) else { continue }
                do {
                    try build(back: back, front: front, steady: steady)
                    if session.hardwareCost <= 1 { return }
                } catch {}
                session.beginConfiguration()
                session.connections.forEach(session.removeConnection)
                session.inputs.forEach(session.removeInput)
                session.outputs.forEach(session.removeOutput)
                session.commitConfiguration()
                (cameras, outputs) = ([:], [:])
            }
        }
        throw Trouble.missing
    }

    private func build(back: AVCaptureDevice, front: AVCaptureDevice, steady: Bool) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for device in [back, front] {
            let isFront = device.position == .front
            let input = try AVCaptureDeviceInput(device: device), output = AVCaptureVideoDataOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else { throw Trouble.missing }
            session.addInputWithNoConnections(input)
            session.addOutputWithNoConnections(output)
            guard let format = format(device, uhd: false, both: true) else { throw Trouble.missing }
            try device.lockForConfiguration()
            set(device, format)
            if format.supportedColorSpaces.contains(.sRGB) { device.activeColorSpace = .sRGB }
            zoomToOne(device)
            device.unlockForConfiguration()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            output.setSampleBufferDelegate(self, queue: flow)
            guard let port = input.ports(for: .video, sourceDeviceType: device.deviceType, sourceDevicePosition: device.position).first else { throw Trouble.missing }
            let link = AVCaptureConnection(inputPorts: [port], output: output)
            guard session.canAddConnection(link) else { throw Trouble.missing }
            session.addConnection(link)
            let turn = link.uprightAngle(for: device)
            if link.isVideoRotationAngleSupported(turn) { link.videoRotationAngle = turn }
            turns[isFront] = turn
            if link.isVideoMirroringSupported { link.automaticallyAdjustsVideoMirroring = false; link.isVideoMirrored = false }
            // The same steadying on both, or one picture would lag behind the other.
            if link.isVideoStabilizationSupported { link.preferredVideoStabilizationMode = steady ? .standard : .off }
            cameras[isFront] = device
            outputs[isFront] = output
        }
        // Photos need no sound, and without permission a clip is silent.
        guard hears else { return }
        guard let mic = AVCaptureDevice.default(for: .audio) else { throw Trouble.missing }
        let voice = try AVCaptureDeviceInput(device: mic)
        guard session.canAddInput(voice), session.canAddOutput(sound) else { throw Trouble.missing }
        session.addInputWithNoConnections(voice)
        session.addOutputWithNoConnections(sound)
        sound.setSampleBufferDelegate(self, queue: flow)
        guard let port = voice.ports(for: .audio, sourceDeviceType: mic.deviceType, sourceDevicePosition: .unspecified).first ?? voice.ports.first(where: { $0.mediaType == .audio }) else { throw Trouble.missing }
        let link = AVCaptureConnection(inputPorts: [port], output: sound)
        guard session.canAddConnection(link) else { throw Trouble.missing }
        session.addConnection(link)
    }

    /// Trades places between the large and the small picture, also in the middle of a film.
    func swap(front: Bool) -> Lens {
        flow.async { [self] in
            largeIsFront = front
            recent = []
            fresh()
        }
        #if DEBUG
        if Self.demo != nil { return demoLens(front) }
        #endif
        guard let large = cameras[front] else { return Lens() }
        queue.async { [self] in device = large }
        zoom(1, smooth: false)
        return steps(large, front: front)
    }

    override func close(leaving: Bool) async {
        await withCheckedContinuation { next in
            queue.async { [self] in
                #if DEBUG
                feed?.cancel()
                if Self.demo != nil, !leaving { Thread.sleep(forTimeInterval: 1) } // as long as real cameras take
                #endif
                session.stopRunning()
                flow.sync { finishFilm(); wanting?(nil); wanting = nil }
                if leaving, hears { leaveSound() }
                next.resume()
            }
        }
    }

    // MARK: Showing

    override func show(in view: UIView) {
        screen.videoGravity = .resizeAspectFill
        if screen.superlayer !== view.layer { view.layer.addSublayer(screen) }
        screen.frame = view.bounds
    }

    /// Most sensors lie on their side, so an upright place has to be turned back.
    override func devicePoint(_ place: CGPoint, in view: UIView) -> CGPoint {
        let across = min(1, max(0, place.x / max(1, view.bounds.width))), down = min(1, max(0, place.y / max(1, view.bounds.height)))
        switch turns[device?.position == .front] ?? 90 {
        case 0: return CGPoint(x: across, y: down)
        case 180: return CGPoint(x: 1 - across, y: 1 - down)
        case 270: return CGPoint(x: 1 - down, y: across)
        default: return CGPoint(x: down, y: 1 - across)
        }
    }

    override var loudness: Double? {
        #if DEBUG
        if Self.demo != nil { return 0.6 }
        #endif
        return hears ? Self.loudness(sound.connection(with: .audio)) : nil
    }

    // MARK: A photo

    override func photo(_ done: @escaping @Sendable (Data?) -> Void) {
        // No pictures come while a call or another app has the camera.
        flow.async { [self] in if isLive { wanting = done } else { done(nil) } }
    }
    private var isLive: Bool {
        #if DEBUG
        if Self.demo != nil { return true }
        #endif
        return session.isRunning && !session.isInterrupted
    }

    /// Both cameras together give a picture the size of the film.
    private func photo(of picture: CVPixelBuffer) -> Data? {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CIContext().jpegRepresentation(of: CIImage(cvPixelBuffer: picture), colorSpace: $0, options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.95])
        }
    }

    // MARK: Recording

    override func record(upTo seconds: Double, _ done: @escaping @Sendable (URL?) -> Void) {
        flow.async { [self] in
            let free = (try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? .max
            guard free > 500 * 1024 * 1024, let film = try? FilmWriter(url: Self.newFilm(), size: Self.size, hears: hears, early: heard) else { done(nil); return }
            (self.film, limit, finished) = (film, seconds, done)
        }
    }

    override func stopRecording() { flow.async { [self] in finishFilm() } }

    private func finishFilm() {
        guard let film, let finished else { return }
        (self.film, self.finished) = (nil, nil)
        let work = UIApplication.shared.beginBackgroundTask(withName: "film")
        film.finish { url in
            finished(url)
            Task { @MainActor in UIApplication.shared.endBackgroundTask(work) }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === sound {
            heard.append(sample)
            if heard.count > 40 { heard.removeFirst() }
            film?.add(sample)
        } else if let picture = sample.imageBuffer {
            arrived(picture, at: sample.presentationTimeStamp, front: output === outputs[true])
        }
    }

    private func arrived(_ picture: CVPixelBuffer, at time: CMTime, front: Bool) {
        guard front == largeIsFront else {
            recent.append((picture, time))
            if recent.count > 3 { recent.removeFirst() }
            frames += 1
            if follows, !looking, frames % 5 == 0 { look(at: picture) }
            return
        }
        latest = (picture, time)
        // The small picture taken closest to this moment keeps lips and voice together.
        let small = hidden ? nil : recent.min { abs(($0.time - time).seconds) < abs(($1.time - time).seconds) }?.picture
        guard let made = drawn(picture, small) else { return }
        if let film {
            film.add(made, at: time)
            if film.length >= limit { finishFilm() }
        }
        if let wanting {
            self.wanting = nil
            wanting(photo(of: made))
        }
        display(made, at: time)
    }

    private func drawn(_ large: CVPixelBuffer, _ small: CVPixelBuffer?) -> CVPixelBuffer? {
        let over = small.map { CIImage(cvPixelBuffer: $0, options: [.colorSpace: NSNull()]) }
        let crop = over.map { follower.crop($0.extent.size) } ?? .zero
        let whole = Duo.compose(CIImage(cvPixelBuffer: large, options: [.colorSpace: NSNull()]), over, crop: crop, at: inset, size: Self.size)
        guard let made = canvas() else { return nil }
        context.render(whole, to: made, bounds: whole.extent, colorSpace: nil)
        return made
    }

    private func canvas() -> CVPixelBuffer? {
        if pool == nil {
            let look: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(Self.size.width),
                                       kCVPixelBufferHeightKey as String: Int(Self.size.height), kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true]
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: 6] as CFDictionary, look as CFDictionary, &pool)
        }
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let made else { return nil }
        CVBufferSetAttachments(made, [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                                      kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] as CFDictionary, .shouldPropagate)
        return made
    }

    private func display(_ picture: CVPixelBuffer, at time: CMTime) {
        guard let format = try? CMVideoFormatDescription(imageBuffer: picture),
              let sample = try? CMSampleBuffer(imageBuffer: picture, formatDescription: format, sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)) else { return }
        if let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] { notes.first?[kCMSampleAttachmentKey_DisplayImmediately] = true }
        let out = screen.sampleBufferRenderer
        if out.status == .failed || out.requiresFlushToResumeDecoding { out.flush() }
        out.enqueue(sample)
    }

    /// Looks for the largest face, away from the flow of pictures.
    private func look(at picture: CVPixelBuffer) {
        looking = true
        nonisolated(unsafe) let picture = picture // only read from here on
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let ask = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cvPixelBuffer: picture).perform([ask])
            let face = ask.results?.map(\.boundingBox).max { $0.width * $0.height < $1.width * $1.height }
            flow.async { [self] in looking = false; if follows { follower.saw(face) } }
        }
    }

    // MARK: Without a camera

    #if DEBUG
    private var feed: DispatchSourceTimer?
    private func demoLens(_ front: Bool) -> Lens { front ? Lens(steps: [1, 2], zoom: 1...4, hasLight: false) : Lens(steps: [0.5, 1, 2], zoom: 0.5...10, hasLight: true) }

    /// Stands in for two cameras: back.jpg and front.jpg from Documents, or plain colors, with a line that moves.
    private func startDemo() {
        let made: [Bool: CIImage] = [false, true].reduce(into: [:]) { all, front in
            let file = URL.documentsDirectory.appending(path: front ? "front.jpg" : "back.jpg")
            all[front] = CIImage(contentsOf: file) ?? CIImage(color: front ? CIColor(red: 0.2, green: 0.5, blue: 0.9) : CIColor(red: 0.35, green: 0.3, blue: 0.25)).cropped(to: CGRect(origin: .zero, size: Self.size))
        }
        let timer = DispatchSource.makeTimerSource(queue: flow)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            for front in [!largeIsFront, largeIsFront] {
                guard let image = made[front], let buffer = canvas() else { continue }
                let across = Self.size.width * now.seconds.truncatingRemainder(dividingBy: 3) / 3
                let line = CIImage(color: .white).cropped(to: CGRect(x: across, y: 0, width: 12, height: 60))
                context.render(line.composited(over: image), to: buffer, bounds: CGRect(origin: .zero, size: Self.size), colorSpace: nil)
                arrived(buffer, at: now, front: front)
            }
        }
        feed = timer
        timer.resume()
    }
    #endif
}

extension AVCaptureConnection {
    /// How far this camera's pictures have to be turned to stand upright in an iPhone held upright. Not 90 degrees for
    /// every camera: the selfie camera of the iPhone 17 and later sits differently. Ask before the connection has been turned.
    func uprightAngle(for camera: AVCaptureDevice) -> CGFloat {
        if #available(iOS 27.0, *) {
            return AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil).videoRotationAngleRelative(toDeviceOrientation: .portrait)
        }
        // Untouched, a camera delivers its picture a quarter turn short of upright.
        return (videoRotationAngle + 90).truncatingRemainder(dividingBy: 360)
    }
}
