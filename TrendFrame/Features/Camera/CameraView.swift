import AVFoundation
import SwiftUI
import UIKit

/// A photo or a clip TrendFrame's camera took.
struct Shot: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case photo(Data), clip(SetClipFile) }
    let id = UUID()
    let kind: Kind
    /// Small, to show it.
    let still: UIImage
    var taken = Date.now
    var isClip: Bool { if case .clip = kind { true } else { false } }

    static func == (one: Shot, other: Shot) -> Bool { one.id == other.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Takes the photos and clips for a template. LineCut's camera, for short moments instead of one long take.
struct CameraView: View {
    /// How many the template has room for. A single one is looked at before it's used.
    var most = 1
    /// How long a clip should run to fill its place. Nothing where only photos fit.
    var seconds: Double?
    let done: ([Shot]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var app
    @AppStorage("camera.films") private var prefersFilm = false
    @AppStorage("camera.front") private var front = false
    @AppStorage("camera.grid") private var grid = false
    @AppStorage("camera.delay") private var delay = 0
    @AppStorage("camera.steady") private var steady = true
    @AppStorage("camera.mic") private var mic = ""
    /// Clips start with the face in a small picture, as in LineCut, and photos without. Each stays as it was left.
    @AppStorage("camera.clipDuo") private var clipDuo = true
    @AppStorage("camera.photoDuo") private var photoDuo = false
    @AppStorage("camera.follows") private var follows = true
    @AppStorage("camera.smallX") private var smallX = Inset.usual.x
    @AppStorage("camera.smallY") private var smallY = Inset.usual.y
    @AppStorage("camera.smallWidth") private var smallWidth = Inset.usual.width
    @AppStorage(PhotoSaver.keepsKey) private var keeps = true
    @State private var duoFront = false
    @State private var framing = Framing.medium
    @State private var insetStart: Inset?
    @State private var screen = CGRect.zero
    @State private var camera: CameraBase = Camera()
    @State private var lens = Lens()
    @State private var phase = Phase.starting
    @State private var shots: [Shot] = []
    @State private var countdown = 0
    @State private var began = Date.now
    /// Stopped right after it began, so nothing could be filmed.
    @State private var tooShort = false
    @State private var zoom = 1.0
    @State private var zoomStart = 1.0
    @State private var bright = 0.0
    @State private var brightStart = 0.0
    @State private var light = false
    @State private var screenBefore: CGFloat?
    @State private var mark: Mark?
    @State private var blink = false
    @State private var isSetting = false
    @State private var leaving = false
    @State private var redoing = false
    @State private var notice: String?
    @State private var counting: Task<Void, Never>?
    /// Once the shots are handed over, or thrown away, a late one has nowhere to go.
    @State private var closed = false

    enum Phase: Equatable { case starting, ready, counting, filming, saving, off, missing }
    private struct Mark: Equatable { let place: CGPoint, locked: Bool, id = UUID() }
    /// Longer than any place in a template.
    private static let longest = 60.0

    private var films: Bool { seconds != nil && prefersFilm }
    private var wantsDuo: Bool {
        get { films ? clipDuo : photoDuo }
        nonmutating set { if films { clipDuo = newValue } else { photoDuo = newValue } }
    }
    private var setup: CameraSetup { CameraSetup(films: films, uhd: app.effectiveQuality == .uhd4K, steady: steady) }
    private var isReady: Bool { phase == .ready }
    private var isBusy: Bool { phase == .filming || phase == .counting }
    private var duo: DuoCamera? { camera as? DuoCamera }
    /// Whether the large picture comes from the front camera.
    private var isFront: Bool { duo != nil ? duoFront : front }
    /// A single photo or clip, to look at before it's used.
    private var single: Shot? { most == 1 ? shots.first : nil }
    private var inset: Inset {
        get { Inset(x: smallX, y: smallY, width: smallWidth) }
        nonmutating set { (smallX, smallY, smallWidth) = (newValue.x, newValue.y, newValue.width); duo?.place(newValue) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if phase == .off || phase == .missing { trouble } else {
                Group { picture; controls }.accessibilityHidden(single != nil)
                if let single { look(at: single) }
            }
        }
        .environment(\.colorScheme, .dark).preferredColorScheme(.dark)
        .statusBarHidden() // the clock was hard to read over a bright picture
        .task { await start() }
        .onAppear { TunePlayer.shared.stop(); StayAwake.set(true, for: .camera) }
        .onDisappear {
            closed = true
            counting?.cancel()
            screenLight(false)
            let camera = camera
            Task { await camera.close(leaving: true) }
            StayAwake.set(false, for: .camera)
        }
        .onChange(of: [films, wantsDuo]) { _, _ in rearrange() }
        .onChange(of: steady) { _, _ in apply() }
        .onChange(of: follows) { _, now in duo?.follow(now) }
        .onChange(of: framing) { _, now in duo?.frame(now) }
        .onChange(of: mic) { _, now in camera.choose(mic: now) }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.wasInterruptedNotification)) { _ in if duo != nil, phase == .filming { stop() } }
        .sensoryFeedback(.impact, trigger: shots.count) { old, now in app.hapticsEnabled && now > old }
        .sheet(isPresented: $isSetting) {
            CameraSettings(films: films, hasDuo: DuoCamera.isSupported, duo: Binding(get: { wantsDuo }, set: { wantsDuo = $0 }), follows: $follows, framing: $framing,
                           inset: Binding(get: { inset }, set: { inset = $0 }), steady: $steady, mic: $mic,
                           bright: Binding(get: { bright }, set: { bright = $0; camera.brightness($0) }), keeps: $keeps)
        }
        .popup { $0.alert("Throw away what you took?", isPresented: $leaving) {
            Button("Throw away", role: .destructive) { dismiss() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It isn't saved yet.") } }
        .popup { $0.alert("Delete the last \(shots.last?.isClip == true ? "clip" : "photo")?", isPresented: $redoing) {
            Button("Delete", role: .destructive) { _ = shots.popLast() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("You can take it again right after.") } }
        .popup { $0.alert("That didn't work", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction) } message: { Text(notice ?? "") } }
    }

    // MARK: Picture

    /// Shown in the shape of the video, so nothing in it was out of sight.
    private var picture: some View {
        GeometryReader { box in
            let size = CGSize(width: box.size.width, height: min(box.size.height, box.size.width * 16 / 9))
            CameraPreview(camera: camera) { place, point, locked in
                guard phase != .starting else { return }
                camera.focus(point, locked: locked)
                bright = 0
                mark = Mark(place: place, locked: locked)
            } brighten: { change, began in
                if began { brightStart = bright }
                bright = min(2, max(-2, brightStart + change))
                camera.brightness(bright)
            } pinch: { scale, began in
                if began { zoomStart = zoom }
                zoom = min(lens.zoom.upperBound, max(lens.zoom.lowerBound, zoomStart * scale))
                camera.zoom(zoom, smooth: false)
            } shoot: { press() }
            .id(ObjectIdentifier(camera))
            .overlay { if grid { gridLines } }
            .overlay(alignment: .topLeading) { focusMark }
            .overlay { if light && isFront { ScreenLight(gap: duo == nil ? nil : inset.rect(in: size)).fill(.white).allowsHitTesting(false) } }
            .overlay { Color.black.opacity(blink ? 1 : 0).allowsHitTesting(false) }
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: 28))
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) { if duo != nil { smallPicture(size) } }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // the marks on the picture keep their place
        .ignoresSafeArea()
    }

    /// The handles of the small picture. The camera draws the picture itself, so what shows is what gets taken.
    private func smallPicture(_ size: CGSize) -> some View {
        let place = inset.rect(in: size)
        func from() -> Inset { insetStart ?? inset.settled(in: size) }
        func settle() { insetStart = nil; inset = inset.settled(in: size) }
        // Wider or narrower, while the upper right corner stays where it is.
        func stretch(_ old: CGRect, to width: Double) {
            let across = min(max(width, Inset.widths.lowerBound * size.width), Inset.widths.upperBound * size.width)
            inset = Inset(x: (old.maxX - across / 2) / size.width, y: (old.minY + across / Inset.shape / 2) / size.height, width: across / size.width)
        }
        return Color.clear.contentShape(.rect)
            .overlay(alignment: .topTrailing) {
                if isReady { Button("Turn off the second camera", systemImage: "xmark") { wantsDuo = false }.buttonStyle(CornerButton()).offset(x: 14, y: -14) }
            }
            .overlay(alignment: .topLeading) {
                if isReady { Button("Swap cameras", systemImage: "arrow.left.arrow.right") { swap() }.buttonStyle(CornerButton()).offset(x: -14, y: -14) }
            }
            .overlay(alignment: .bottomLeading) {
                if isReady {
                    Image(systemName: "arrow.down.left.and.arrow.up.right").modifier(CornerMark()).offset(x: -14, y: 14)
                        .gesture(DragGesture(coordinateSpace: .global).onChanged { move in
                            let start = from()
                            insetStart = start
                            let old = start.rect(in: size)
                            stretch(old, to: old.width - move.translation.width)
                        }.onEnded { _ in settle() })
                        .accessibilityElement()
                        .accessibilityLabel("Size of the small picture").accessibilityValue("\(Int((inset.width * 100).rounded())) percent")
                        .accessibilityAdjustableAction { way in
                            stretch(place, to: place.width + (way == .increment ? 0.05 : -0.05) * size.width)
                            settle()
                        }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if follows && (isReady || phase == .filming) {
                    Button { framing = framing.next } label: {
                        Text(framing.title).font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 9).frame(height: 28).background(.black.opacity(0.65), in: .capsule).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).padding(.trailing, 4).offset(y: 14)
                    .accessibilityLabel("Face zoom, \(framing.title)")
                }
            }
            .overlay { if isReady { RoundedRectangle(cornerRadius: place.width * 0.12).strokeBorder(.white.opacity(0.5), lineWidth: 1).allowsHitTesting(false) } }
            .frame(width: place.width, height: place.height)
            .onTapGesture { swap() }
            .gesture(DragGesture(coordinateSpace: .global).onChanged { move in
                let start = from()
                insetStart = start
                inset = Inset(x: start.x + move.translation.width / size.width, y: start.y + move.translation.height / size.height, width: start.width)
            }.onEnded { _ in settle() })
            .simultaneousGesture(MagnifyGesture().onChanged { pinch in
                let start = from()
                insetStart = start
                inset = Inset(x: start.x, y: start.y, width: start.width * pinch.magnification)
            }.onEnded { _ in settle() })
            .offset(x: place.minX, y: place.minY)
            .disabled(!isReady && !isBusy)
    }

    private var gridLines: some View {
        Canvas { context, size in
            var path = Path()
            for n in [1.0, 2.0] {
                let x = n * size.width / 3, y = n * size.height / 3
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(path, with: .color(.white.opacity(0.5)), lineWidth: 0.8)
        }.allowsHitTesting(false)
    }

    @ViewBuilder private var focusMark: some View {
        if let mark {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.brass, lineWidth: 1.5).frame(width: 76, height: 76)
                    .overlay(alignment: .trailing) { Image(systemName: "sun.max.fill").font(.footnote).foregroundStyle(Color.brass).offset(x: 24, y: -bright * 18) }
                if mark.locked { Text("Focus and light locked").font(.caption.weight(.semibold)).foregroundStyle(.black).padding(.horizontal, 8).padding(.vertical, 3).background(Color.brass, in: .capsule).fixedSize() }
            }
            .frame(width: 76)
            .offset(x: mark.place.x - 38, y: mark.place.y - 38)
            .allowsHitTesting(false)
            .task(id: mark) {
                guard !mark.locked else { return }
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { self.mark = nil }
            }
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 0) {
            top
            HStack(alignment: .top, spacing: 0) {
                if !isBusy && railOnLeft { rail.padding(.top, 8) }
                Spacer(minLength: 0)
                // Beside the Close button, to leave more of the picture free.
                if !isBusy && !railOnLeft { rail.padding(.top, -48) }
            }
            .animation(reduceMotion ? nil : .snappy, value: railOnLeft)
            Spacer(minLength: 0)
            if phase == .counting { Text("\(countdown)").font(.system(size: 96, weight: .bold)).foregroundStyle(.white).shadow(radius: 8) }
            Spacer(minLength: 0)
            if lens.steps.count > 1 { zoomSteps.padding(.bottom, 10).frame(maxWidth: .infinity, alignment: rows) }
            middle.frame(height: 44).frame(maxWidth: .infinity, alignment: rows)
            Text(hint).font(.caption.weight(.semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.7), radius: 3).frame(height: gap).frame(maxWidth: .infinity, alignment: rows)
            bottom
        }
        .animation(reduceMotion ? nil : .snappy, value: rows)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { screen = $0 }
        .padding(.horizontal, 16)
        .padding(.top, headroom)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    /// Room above the shutter, so that Photo and Video sit wholly inside the picture on a tall iPhone too.
    private var gap: Double { max(30, screen.maxY - 92 - (screen.width + 32) * 16 / 9 + 10) }

    /// An iPhone with a Home button keeps no edge free at the top once the clock is gone.
    private var headroom: Double { screen.width > 0 && screen.minY < 20 ? 10 : 0 }

    /// The zoom and what's below it step aside too, when the small picture comes under them.
    private var rows: Alignment {
        guard duo != nil, screen.width > 0 else { return .center }
        let width = screen.width + 32, place = inset.rect(in: CGSize(width: width, height: width * 16 / 9)), end = screen.maxY - 76 - gap
        guard place.minY - 22 < end, place.maxY + 22 > end - 98, abs(place.midX - width / 2) < place.width / 2 + 14 + 93 else { return .center }
        return place.midX > width / 2 ? .leading : .trailing
    }

    /// The tools step aside when the small picture comes under them.
    private var railOnLeft: Bool {
        guard duo != nil, screen.width > 0 else { return false }
        let width = screen.width + 32, place = inset.rect(in: CGSize(width: width, height: width * 16 / 9))
        return place.maxX + 14 > width - 68 && place.minY - 22 < screen.minY + 300
    }

    /// Photo or video, or how loud it is while a clip is filmed.
    @ViewBuilder private var middle: some View {
        if phase == .filming { meter } else if seconds != nil, !isBusy {
            HStack(spacing: 4) {
                ForEach([false, true], id: \.self) { film in
                    Button { prefersFilm = film } label: {
                        Text(film ? "Video" : "Photo").font(.subheadline.bold()).foregroundStyle(films == film ? .black : .white)
                            .frame(minWidth: 72, minHeight: 36).background(films == film ? .white : .clear, in: .capsule)
                            .padding(.vertical, 4).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(films == film ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4).background(.black.opacity(0.68), in: .capsule)
            .disabled(!isReady)
        } else { Color.clear }
    }

    private var hint: String {
        films && !isBusy && seconds != nil && shots.count < most ? "At least \(least)" : ""
    }
    private var least: String {
        let whole = Int((seconds ?? 1).rounded(.up))
        return whole == 1 ? "1 second" : "\(whole) seconds"
    }

    private var top: some View {
        HStack {
            if isBusy { Color.clear.frame(width: 48, height: 48) } else {
                Button { leave() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 48, height: 48).background(.black.opacity(0.68), in: .circle).contentShape(.circle) }
                    .buttonStyle(.plain).disabled(phase == .saving).accessibilityLabel("Close")
            }
            Spacer()
            if phase == .filming {
                TimelineView(.periodic(from: began, by: 0.25)) { now in
                    let ran = max(0, now.date.timeIntervalSince(began)), enough = ran >= (seconds ?? 0)
                    Label("0:\(String(format: "%02d", Int(ran)))", systemImage: enough ? "checkmark" : "record.circle").font(.headline.monospacedDigit())
                        .padding(.horizontal, 12).padding(.vertical, 6).background(.red, in: .capsule)
                        .accessibilityLabel("Filming, \(Int(ran) == 1 ? "1 second" : "\(Int(ran)) seconds")\(enough ? ", long enough" : "")")
                }
            } else if most > 1, !shots.isEmpty {
                Text("\(shots.count) of \(most)").font(.headline.monospacedDigit()).padding(.horizontal, 12).padding(.vertical, 6).background(.black.opacity(0.68), in: .capsule)
            }
            Spacer()
            Color.clear.frame(width: 48, height: 48)
        }
        .foregroundStyle(.white)
        .padding(.top, 4)
    }

    /// The tools down the side, as in other video cameras.
    private var rail: some View {
        VStack(spacing: 2) {
            tool("Switch camera", "arrow.triangle.2.circlepath") { turn() }
            if DuoCamera.isSupported { tool(wantsDuo ? "Second camera on" : "Second camera off", wantsDuo ? "pip.fill" : "pip", on: wantsDuo) { wantsDuo.toggle() } }
            tool(light ? "Light on" : "Light off", light ? "bolt.fill" : "bolt.slash", on: light) { setLight(!light) }.disabled(!isFront && !lens.hasLight).opacity(!isFront && !lens.hasLight ? 0.4 : 1)
            Menu {
                Picker("Timer", selection: $delay) { Text("No timer").tag(0); Text("3 seconds").tag(3); Text("10 seconds").tag(10) }
            } label: {
                Image(systemName: "timer").railIcon(delay > 0)
                    .overlay(alignment: .bottomTrailing) { if delay > 0 { Text("\(delay)").font(.caption2.bold()).foregroundStyle(.white).shadow(radius: 2).padding(6) } }
            }
            .accessibilityLabel("Timer, \(delay == 0 ? "off" : "\(delay) seconds")")
            tool("Grid", "grid", on: grid) { grid.toggle() }.accessibilityAddTraits(grid ? .isSelected : [])
            tool("Camera settings", "gearshape.fill") { isSetting = true }
        }
        .buttonStyle(.plain)
        .disabled(!isReady)
        .background(.black.opacity(0.68), in: .capsule)
    }

    private func tool(_ title: String, _ symbol: String, on: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).railIcon(on) }.accessibilityLabel(title)
    }

    private var zoomSteps: some View {
        HStack(spacing: 0) {
            // The step in use shows the exact zoom, also after a pinch.
            let current = lens.steps.last { $0 <= zoom + 0.05 } ?? lens.steps[0]
            ForEach(lens.steps, id: \.self) { step in
                let on = step == current
                Button { zoom = step; camera.zoom(step, smooth: true) } label: {
                    Text((on ? zoom : step).formatted(.number.precision(.fractionLength(0...1))) + "x")
                        .font(.footnote.bold().monospacedDigit()).foregroundStyle(on ? Color.brass : .white)
                        .frame(width: 44, height: 34).background(.black.opacity(on ? 0.4 : 0), in: .capsule)
                        .padding(.vertical, 5).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel("Zoom \(step.formatted())").accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.horizontal, 5).background(.black.opacity(0.68), in: .capsule)
        .disabled(phase == .starting)
    }

    /// Shows the microphone is hearing something, before the clip is lost.
    private var meter: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { _ in
            let loud = camera.loudness
            HStack(spacing: 3) {
                Image(systemName: loud == nil ? "mic.slash.fill" : "mic.fill").font(.caption).padding(.trailing, 3)
                if let loud {
                    ForEach(0..<12, id: \.self) { n in
                        Capsule().fill(Double(n) / 12 < loud ? (n > 10 ? Color.red : .white) : .white.opacity(0.3)).frame(width: 4, height: 14)
                    }
                } else { Text("No sound").font(.caption.weight(.semibold)) }
            }
            .foregroundStyle(.white).padding(.horizontal, 12).frame(height: 36).background(.black.opacity(0.68), in: .capsule)
        }
        .accessibilityHidden(true)
    }

    private var bottom: some View {
        HStack {
            Group {
                if !isBusy, let last = shots.last {
                    Button { redoing = true } label: {
                        VStack(spacing: 4) {
                            Image(uiImage: last.still).resizable().scaledToFill().frame(width: 40, height: 46).clipShape(.rect(cornerRadius: 8))
                                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white, lineWidth: 1.5) }
                            Text("Redo").font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        }
                        .frame(width: 64, height: 68).contentShape(.rect)
                    }
                    .accessibilityLabel("Delete the last \(last.isClip ? "clip" : "photo")")
                } else { Color.clear }
            }
            .frame(width: 64, height: 68).disabled(!isReady)
            Spacer()
            shutter
            Spacer()
            Group {
                if !isBusy, !shots.isEmpty {
                    Button { finish() } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "checkmark").font(.title3.bold()).foregroundStyle(Color.onBrand).frame(width: 46, height: 46).background(Color.brandFill, in: .circle)
                            Text("Done").font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        }
                        .frame(width: 64, height: 68).contentShape(.rect)
                    }
                } else { Color.clear }
            }
            .frame(width: 64, height: 68).disabled(!isReady)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8).padding(.bottom, 8)
    }

    private var shutter: some View {
        Button(action: press) {
            TimelineView(.animation(paused: phase != .filming)) { now in
                ZStack {
                    Circle().strokeBorder(.white.opacity(films ? 0.35 : 1), lineWidth: 5)
                    if phase == .filming, let seconds {
                        // Full once the clip is long enough for its place.
                        Circle().trim(from: 0, to: min(1, max(0, now.date.timeIntervalSince(began)) / max(0.1, seconds))).stroke(Color.brass, style: .init(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90)).padding(2.5)
                    }
                    RoundedRectangle(cornerRadius: phase == .filming ? 8 : 33).fill(films ? .red : .white)
                        .frame(width: phase == .filming ? 32 : 66, height: phase == .filming ? 32 : 66)
                    if phase == .saving { ProgressView().tint(films ? .white : .black) }
                }
            }
            .frame(width: 84, height: 84).contentShape(.circle)
        }
        .disabled(!canPress).opacity(shots.count < most ? 1 : 0.4)
        .accessibilityLabel(phase == .filming ? "Stop filming" : phase == .counting ? "Cancel the timer" : films ? "Film a clip" : "Take a photo")
    }

    // MARK: Looking at a single one

    private func look(at shot: Shot) -> some View {
        VStack(spacing: 14) {
            HStack {
                Button { leave() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white).frame(width: 48, height: 48).background(.white.opacity(0.16), in: .circle).contentShape(.circle) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
                Spacer()
            }
            Color.clear.aspectRatio(shot.still.size.width / max(1, shot.still.size.height), contentMode: .fit)
                .overlay { Image(uiImage: shot.still).resizable().scaledToFill() }
                .overlay { if case .clip(let file) = shot.kind { LoopingPlayerView(url: file.url, isPlaying: !reduceMotion && UIAccessibility.isVideoAutoplayEnabled) } }
                .clipShape(.rect(cornerRadius: 16)).frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore).accessibilityLabel(shot.isClip ? "Your clip" : "Your photo").accessibilityAddTraits(.isImage)
            HStack(spacing: 10) {
                Button { shots = [] } label: {
                    Text("Retake").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 52).background(.white.opacity(0.16), in: .rect(cornerRadius: Radius.control)).contentShape(.rect)
                }
                .buttonStyle(PressableButtonStyle())
                PrimaryButton(title: shot.isClip ? "Use clip" : "Use photo") { finish() }
            }
        }
        .padding(.horizontal, 16).padding(.top, 4 + headroom).padding(.bottom, 8)
        .background(Color.black.ignoresSafeArea())
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    // MARK: Actions

    private func leave() { if shots.isEmpty { dismiss() } else { leaving = true } }
    private func turn() { if duo != nil { swap() } else { front.toggle(); apply(flipping: true) } }

    private var canPress: Bool { isBusy || (isReady && shots.count < most) }
    private func press() {
        guard canPress, !isSetting else { return }
        if phase == .filming { stop() } else if phase == .counting { counting?.cancel(); phase = .ready } else { take() }
    }

    private func start() async {
        if wantsDuo, DuoCamera.isSupported {
            let both = DuoCamera()
            both.place(inset)
            both.follow(follows)
            both.frame(framing)
            do {
                lens = try await both.start(front: duoFront, setup: setup, mic: mic)
                camera = both
                phase = .ready
                return
            } catch CameraBase.Trouble.denied { phase = .off; return } catch { await both.close(leaving: false) } // one camera still works
        }
        let one = Camera()
        do { lens = try await one.start(front: front, setup: setup, mic: mic); camera = one; phase = .ready }
        catch CameraBase.Trouble.denied { phase = .off }
        catch { phase = .missing }
    }

    /// Photo or video, with one camera or two. What was taken stays.
    private func rearrange() {
        guard isReady else { return }
        guard duo != nil || (wantsDuo && DuoCamera.isSupported) else { apply(); return }
        setLight(false)
        phase = .starting
        if !wantsDuo, let duo {
            duo.hideSmall()
            front = duoFront // the picture that fills the screen stays
        }
        Task {
            var used: [Bool]
            // A change made while the camera was still switching is picked up here.
            repeat {
                used = [films, wantsDuo]
                await camera.close(leaving: false)
                (zoom, bright, mark) = (1, 0, nil)
                await start()
            } while used != [films, wantsDuo] && isReady
        }
    }

    private func swap() {
        guard let duo, isReady || isBusy else { return }
        setLight(false)
        duoFront.toggle()
        lens = duo.swap(front: duoFront)
        (zoom, bright, mark) = (1, 0, nil)
    }

    private func apply(flipping: Bool = false) {
        guard isReady, let one = camera as? Camera else { return }
        phase = .starting
        setLight(false)
        Task {
            do {
                var used: CameraSetup
                repeat { used = setup; lens = try await one.change(front: front, setup: used, mic: mic) } while used != setup
                (zoom, bright, mark) = (1, 0, nil)
            } catch { if flipping { front.toggle() } }
            phase = .ready
        }
    }

    private func setLight(_ on: Bool) {
        light = on
        if isFront { screenLight(on) } else { screenLight(false); camera.light(on) }
    }

    /// The front camera has no lamp, so the screen is turned up and given a white frame.
    private func screenLight(_ on: Bool) {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        if on { if screenBefore == nil { screenBefore = screen?.brightness }; screen?.brightness = 1 }
        else if let before = screenBefore { screen?.brightness = before; screenBefore = nil }
    }

    private func take() {
        phase = .counting
        counting = Task {
            for number in stride(from: delay, through: 1, by: -1) {
                countdown = number
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled else { return }
            if films {
                (began, phase) = (.now, .filming)
                if camera.loudness == nil {
                    // Said over the shutter's new name, or a silent clip would be a surprise.
                    var words = AttributedString("No sound")
                    words.accessibilitySpeechAnnouncementPriority = .high
                    AccessibilityNotification.Announcement(words).post()
                }
                camera.record(upTo: Self.longest) { url in Task { @MainActor in await keep(clip: url) } }
            } else {
                phase = .saving
                blink = true
                withAnimation(.easeOut(duration: 0.35)) { blink = false }
                camera.photo { data in Task { @MainActor in await keep(photo: data) } }
            }
        }
    }

    private func stop() {
        (tooShort, phase) = (Date.now.timeIntervalSince(began) < 1, .saving)
        camera.stopRecording()
    }

    /// Small in the row, larger to look at.
    private var stillSize: Int { most == 1 ? 1600 : 320 }

    private func keep(photo data: Data?) async {
        guard !closed else { return }
        let size = stillSize, still = await Task.detached { data.flatMap { SetPhoto.read($0, maxPixels: size) } }.value
        add(data.flatMap { data in still.map { Shot(kind: .photo(data), still: UIImage(cgImage: $0)) } }, "Take the photo again.")
    }

    private func keep(clip url: URL?) async {
        // The file goes by itself when nothing needs it.
        let file = url.map(SetClipFile.init)
        guard !closed else { return }
        phase = .saving
        var shot: Shot?
        if let file, let clip = try? await SetClip.read(file), clip.duration > 0.3, let still = await clip.still(maxPixels: stillSize) {
            shot = Shot(kind: .clip(file), still: UIImage(cgImage: still))
        }
        add(shot, tooShort ? "That was too short. Film at least \(least)." : "The clip didn't save. Check that your iPhone has free space, then film it again.")
    }

    private func add(_ shot: Shot?, _ problem: String) {
        phase = .ready
        guard let shot else { notice = problem; return }
        shots.append(shot)
        AccessibilityNotification.Announcement((shot.isClip ? "Clip taken" : "Photo taken") + (most > 1 ? ", \(shots.count) of \(most)" : "")).post()
    }

    private func finish() {
        guard !shots.isEmpty, !closed else { return }
        closed = true
        let shots = shots
        if keeps { Task { await PhotoSaver.shared.keep(shots) } }
        done(shots)
        dismiss()
    }

    // MARK: Without a camera

    private var trouble: some View {
        ContentUnavailableView {
            Label(phase == .off ? "Camera is off" : "No camera found", systemImage: "camera")
        } description: {
            Text(phase == .off ? "Allow Camera for TrendFrame in Settings, or choose a photo instead." : "TrendFrame can't use a camera on this device. You can choose a photo instead.").foregroundStyle(Color.muted)
        } actions: {
            if phase == .off {
                Button { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } } label: { Text("Open Settings").foregroundStyle(Color.onBrand) }
                    .buttonStyle(.borderedProminent).tint(Color.brandFill).buttonBorderShape(.roundedRectangle(radius: Radius.control)).controlSize(.large)
            }
            Button { dismiss() } label: { Text("Close").frame(minWidth: 88, minHeight: 44).contentShape(Rectangle()) }
        }
        .background(Color.paper)
    }
}

extension Framing {
    var title: String { self == .wide ? "Wide" : self == .medium ? "Medium" : "Close" }
}

/// The round buttons on the corners of the small picture.
private struct CornerMark: ViewModifier {
    func body(content: Content) -> some View {
        content.labelStyle(.iconOnly).font(.caption.bold()).foregroundStyle(.white).frame(width: 28, height: 28).background(.black.opacity(0.65), in: .circle)
            .frame(width: 44, height: 44).contentShape(.rect)
    }
}
private struct CornerButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.modifier(CornerMark()).opacity(configuration.isPressed ? 0.6 : 1) }
}

private extension Image {
    func railIcon(_ on: Bool) -> some View {
        font(.title3.weight(.semibold)).foregroundStyle(on ? Color.brass : .white).frame(width: 48, height: 46).contentShape(.rect)
    }
}

/// The white frame that lights a selfie. It leaves the small picture free.
struct ScreenLight: Shape {
    var corner: CGFloat = 28
    var width: CGFloat = 34
    let gap: CGRect?

    func path(in rect: CGRect) -> Path {
        let frame = Path(roundedRect: rect, cornerRadius: corner, style: .continuous).subtracting(Path(rect.insetBy(dx: width, dy: width)))
        guard let gap else { return frame }
        return frame.subtracting(Path(roundedRect: gap, cornerRadius: gap.width * 0.12))
    }
}
