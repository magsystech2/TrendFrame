import Photos
import PhotosUI
import SwiftUI
import Vision

/// Finds good photos and makes a short video of them, all on this iPhone. From LineCut.
@MainActor
@Observable
final class SurpriseMaker {
    enum Step { case welcome, working, ready, nothing, denied, failed }
    private(set) var step = Step.welcome
    private(set) var note = ""
    private(set) var title = ""
    private(set) var detail = ""
    private(set) var set = PhotoSet.recap
    private(set) var items: [PhotoSetItem] = []
    /// The small video that plays on the page.
    private(set) var movie: URL?
    private(set) var wide = false
    /// Set when photos that couldn't be opened leave no video, or a video without them.
    private(set) var failure: PickReport?
    private(set) var missing: PickReport?

    /// Always this week's photos. Otherwise a day of its own choosing.
    let week: Bool
    /// What the camera just took, to make a video of instead.
    let shots: [Shot]
    init(week: Bool = false, shots: [Shot] = []) { (self.week, self.shots) = (week, shots) }

    private var moments: [Surprise.Moment] = []
    private var at = -1
    private var ranks: [UUID: Double] = [:]
    /// The photos of the day shown. Empty for photos someone picked.
    private var shown: [String] = []
    private var work: Task<Void, Never>?

    static var allowed: Bool { [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }
    var isLimited: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited }
    var fromLibrary: Bool { !shown.isEmpty }
    var seconds: Int { Int(set.slots(Surprise.texts(set, title: title)).reduce(0) { $0 + $1.length }.rounded()) }
    var facts: String {
        let items = composed.items, count = items.count, clips = items.count { $0.clip != nil }
        return "\(count) \(clips == 0 ? "photo" : clips == count ? "clip" : "shot")\(count == 1 ? "" : "s") \(detail), \(seconds) seconds, \(set.title) style" + (week && fromLibrary ? ", \(mood.rawValue) mood" : "")
    }

    private static let key = "surprise.hidden"
    private(set) var hidden = Swift.Set(UserDefaults.standard.stringArray(forKey: key) ?? []) {
        didSet { UserDefaults.standard.set(Array(hidden), forKey: Self.key) }
    }

    /// The styles shown so far, newest last, and a photo of the last day. Kept so the next visit differs.
    private static let seenKey = "surprise.seen", lastKey = "surprise.last"
    private var seen: [PhotoSet] {
        get { (UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? []).compactMap(PhotoSet.init) }
        set { UserDefaults.standard.set(newValue.suffix(12).map(\.rawValue), forKey: Self.seenKey) }
    }
    private var visible = false
    /// Made ahead of time, and nobody has seen it yet.
    private var waiting = false

    /// The mood someone asked for. Nothing means the photos decide.
    private(set) var asked: Surprise.Mood?
    private(set) var mood = Surprise.Mood.calm
    /// The week's good photos, so another mood doesn't look through them all again.
    private var good: [Looked] = []
    private var moment: Surprise.Moment?
    /// The library id of each photo opened, and the ones already used since the page opened.
    private var sources: [UUID: String] = [:]
    private var used: Swift.Set<String> = []

    /// Whether the week has good photos the video doesn't show.
    var hasOthers: Bool { week && fromLibrary && good.count > composed.items.count }

    /// The same style with other photos of the week. Once all have been used it starts over.
    func others() {
        guard hasOthers, let moment else { return }
        let now = Swift.Set(composed.items.compactMap { sources[$0.id] })
        used.formUnion(now)
        if good.allSatisfy({ used.contains($0.id) }) { used = now }
        wanted = []
        run { [self] in
            note = "Choosing photos…"
            guard try await fill(moment, keepsStyle: true) else { nothing(); return }
            try await render()
        }
    }

    func feel(_ next: Surprise.Mood?) {
        guard week, next != asked, let moment else { return }
        asked = next
        run { [self] in
            note = "Choosing photos…"
            guard try await fill(moment) else { nothing(); return }
            try await render()
        }
    }

    private func pick() {
        if week, fromLibrary {
            let styles = mood.styles(wide: wide)
            set = Surprise.next(styles.isEmpty ? Surprise.styles(items.count, wide: true) : styles, seen: seen)
            return
        }
        let dates = items.compactMap(\.taken), first = dates.first
        let oneDay = first.map { first in dates.count == items.count && dates.allSatisfy { Calendar.current.isDate($0, inSameDayAs: first) } } ?? false
        set = Surprise.next(Surprise.styles(items.count, people: items.contains { $0.faces != nil }, oneDay: oneDay, wide: wide), seen: seen)
    }

    /// Called when the page opens. It never asks for photos by itself, except for this week's,
    /// which someone just asked for.
    func open() {
        visible = true
        if step == .ready { show() } else if step != .working, week || !shots.isEmpty || Self.allowed { start() } else if step == .denied { step = .welcome }
    }

    private func show() {
        guard waiting else { return }
        waiting = false
        seen.append(set)
        if let first = shown.first, !week { UserDefaults.standard.set(first, forKey: Self.lastKey) }
    }

    /// Called when the page closes. Surprise makes the next video right away, ready for the next visit.
    func close() {
        visible = false
        if week || !shots.isEmpty {
            work?.cancel()
            (pending, interrupted) = (nil, nil)
            drop()
            (items, ranks) = ([], [:])
            (step, shown, asked, good, moment) = (.welcome, [], nil, [], nil)
            (sources, used) = ([:], [])
            return
        }
        // Photos someone chose stay, in a new style.
        if step == .ready, !fromLibrary { run { [self] in pick(); try await render() } }
        else if step == .ready || step == .welcome, Self.allowed { surprise() }
    }

    /// Gets a video ready after the app opens, for people who have used Surprise before.
    func prepare() {
        if !week, shots.isEmpty, step == .welcome, !visible, Self.allowed, UserDefaults.standard.string(forKey: Self.lastKey) != nil { surprise() }
    }

    /// iOS refuses the GPU in the background, so work stops there and starts again on return.
    func suspend() {
        guard step == .working else { return }
        work?.cancel()
        interrupted = pending
    }
    func resume() {
        if let job = interrupted { interrupted = nil; run(job) } else { prepare() }
    }
    /// What is being done, and what was when the app left the screen.
    private var pending: (@MainActor () async throws -> Void)?
    private var interrupted: (@MainActor () async throws -> Void)?

    /// A few of this week's photos, only once TrendFrame may see them.
    private(set) var recent: [UIImage] = []
    private var peeked: [String] = []
    /// Whether the week has more photos than the card shows.
    private(set) var hasMore = false
    /// The photos someone turned to on the card. The video uses them first.
    private var wanted: Swift.Set<String> = []
    private static let turnKey = "surprise.week.turn"
    private var turn: Int {
        get { UserDefaults.standard.integer(forKey: Self.turnKey) }
        set { UserDefaults.standard.set(newValue % 100_000, forKey: Self.turnKey) }
    }

    /// Shows other photos on the card, either because someone asked or for a new visit.
    func turnCard(asked: Bool) async {
        turn += 1
        wanted = []
        await peek()
        if asked { wanted = Swift.Set(peeked) }
    }

    func peek() async {
        guard Self.allowed else { return }
        let turn = turn
        let hidden = Swift.Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
        let ids = await Task.detached { Surprise.week(Self.photos(), hidden: hidden)?.photos.map(\.id) ?? [] }.value
        let few = Surprise.glimpse(ids, turn: turn)
        hasMore = ids.count > few.count
        guard few != peeked else { return }
        let assets = Self.assets(few)
        var found: [UIImage] = []
        for id in few { if let asset = assets[id], let image = await Self.image(asset, side: 240) { found.append(image) } }
        // Someone may have turned the card again while these were opening.
        guard turn == self.turn else { return }
        (recent, peeked) = (found, few)
    }

    func start() { if !shots.isEmpty { use(shots.map { shot in { try await PhotoSetItem.load(shot) } }, "you took") } else if week { makeWeek() } else { surprise() } }

    /// What someone picked, so that trying again means these photos and not another day.
    private var tried: [PhotosPickerItem] = []

    func retry() { if tried.isEmpty { start() } else { use(tried) } }
    func use(_ picks: [PhotosPickerItem]) { use(picks.map { pick in { try await PhotoSetItem.load(pick) } }, "you chose", picks) }

    private func mayLook() async -> Bool {
        note = "Looking through your photos…"
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        return status == .authorized || status == .limited
    }

    private func makeWeek() {
        run { [self] in
            guard await mayLook() else { step = .denied; return }
            let hidden = Swift.Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? []) // Surprise may have hidden some since
            guard let week = await Task.detached(operation: { Surprise.week(Self.photos(), hidden: hidden) }).value, try await load(week) else { nothing(); return }
            try await render()
        }
    }

    func surprise() {
        run { [self] in
            guard await mayLook() else { step = .denied; return }
            if at + 1 >= moments.count {
                let hidden = hidden, last = UserDefaults.standard.string(forKey: Self.lastKey)
                moments = await Task.detached { Surprise.following(last, in: Surprise.moments(Self.photos(), hidden: hidden)) }.value
                at = -1
            }
            while at + 1 < moments.count {
                try Task.checkCancellation()
                at += 1
                if try await load(moments[at]) { try await render(); return }
            }
            nothing()
        }
    }

    /// There is nothing to make a video of: too few good photos, or too many that didn't open.
    private func nothing() {
        step = .nothing
        if missed >= Surprise.fewest { tellAll("your photos", missed, PickTrouble()) }
    }

    private func tellAll(_ what: String, _ count: Int, _ error: (any Error)?) {
        failure = PickReport(title: "Couldn't open \(what)", why: PickTrouble.why(count, error))
        step = .failed
    }

    /// How many photos of the library didn't open, and when the last whole one did.
    private var missed = 0
    private var opened = ContinuousClock.now

    /// Going through every day without a photo that opens would take minutes.
    private func miss() throws {
        missed += 1
        if missed >= Surprise.fewest, opened.duration(to: .now) > .seconds(20) { throw PickTrouble() }
    }

    /// Never shows this day's photos again, and moves on.
    func hide() {
        hidden.formUnion(shown)
        (moments, at) = ([], -1)
        surprise()
    }

    func showHidden() { hidden = []; moments = []; at = -1; if step == .nothing { surprise() } }

    private func use(_ loads: [() async throws -> PhotoSetItem], _ detail: String, _ picks: [PhotosPickerItem] = []) {
        run { [self] in
            tried = picks
            note = "Getting your photos ready…"
            var found: [PhotoSetItem] = [], why: (any Error)?
            for load in loads {
                try Task.checkCancellation()
                do { found.append(try await load()) } catch { why = why ?? error }
            }
            try Task.checkCancellation()
            let count = loads.count - found.count
            guard !found.isEmpty else { tellAll(count == 1 ? "that photo" : "those photos", count, why); return }
            if count > 0 { missing = PickReport(title: "\(count) couldn't be opened", why: PickTrouble.why(count, why)) }
            (items, ranks) = (found, [:])
            (title, shown, self.detail) = ("Good times", [], detail)
            pick()
            try await render()
        }
    }

    func change(to next: PhotoSet) {
        set = next
        run { [self] in try await render() }
    }

    func turn(_ wide: Bool) {
        guard wide != self.wide else { return }
        self.wide = wide
        if wide, !set.suitsWide { pick() }
        run { [self] in try await render() }
    }

    /// The best photos the style has room for, in the order they were taken, and its words.
    var composed: (items: [PhotoSetItem], texts: [String]) {
        var texts = Surprise.texts(set, title: title)
        let room = set.room(texts)
        func rank(_ item: PhotoSetItem) -> Double { (ranks[item.id] ?? 0) + (set == .peopleFirst && item.faces != nil ? 10 : 0) }
        let best = Swift.Set(items.enumerated().sorted { (rank($0.element), -$0.offset) > (rank($1.element), -$1.offset) }.prefix(room).map(\.element.id))
        let chosen = items.filter { best.contains($0.id) }
        if set == .oneDay, !chosen.isEmpty {
            texts = [title] + (0..<room).map { chosen[$0 % chosen.count].taken?.formatted(date: .omitted, time: .shortened) ?? "" }
        }
        return (chosen, texts)
    }

    /// The best photo, for a style that takes one.
    var bestPhoto: PhotoSetItem? { items.max { (ranks[$0.id] ?? 0) < (ranks[$1.id] ?? 0) } }

    /// The whole video to make, with its photos at full size.
    func job() async -> PhotoSetJob? {
        let (items, texts) = composed
        let photos = await Task.detached(priority: .userInitiated) { items.compactMap { $0.photo() } }.value
        guard !photos.isEmpty, photos.count == items.count else { return nil }
        return PhotoSetJob(plan: PhotoSetPlan(set, texts: texts, photos: photos.count, wide: wide), photos: photos, title: title)
    }

    private func run(_ job: @escaping @MainActor () async throws -> Void) {
        let before = work
        before?.cancel()
        step = .working
        pending = job
        work = Task {
            await before?.value
            guard !Task.isCancelled else { return }
            (failure, missing, missed, opened, tried) = (nil, nil, 0, .now, [])
            do { try await job() } catch {
                if !Task.isCancelled { if error is PickTrouble { tellAll("your photos", missed, error) } else { step = .failed } }
            }
            if !Task.isCancelled { pending = nil }
        }
    }

    private func drop() {
        if let movie { try? FileManager.default.removeItem(at: movie) }
        movie = nil
    }

    private func render() async throws {
        note = "Making your video…"
        let (items, texts) = composed, plan = PhotoSetPlan(set, texts: texts, photos: items.count, wide: wide), title = title
        let place = ClipStorage.temporaryURL(for: "surprise-\(UUID().uuidString).mp4")
        let making = Task.detached(priority: .userInitiated) {
            let photos = items.compactMap { $0.photo(maxPixels: 1200) }
            guard !photos.isEmpty, photos.count == items.count else { throw PhotoSetError.photos }
            let job = PhotoSetJob(plan: plan, photos: photos, title: title)
            try await PhotoSetRenderer(job, size: job.size(short: 540)).write(to: place) { _ in }
        }
        do {
            try await withTaskCancellationHandler { try await making.value } onCancel: { making.cancel() }
            try Task.checkCancellation()
            drop()
            movie = place
            step = .ready
            waiting = true
            if visible { show() }
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
    }

    // MARK: The library

    /// Screenshots never make a good memory.
    nonisolated private static func photos() -> [Surprise.Photo] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d AND NOT ((mediaSubtypes & %d) != 0)", PHAssetMediaType.image.rawValue, PHAssetMediaSubtype.photoScreenshot.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeAssetSourceTypes = [.typeUserLibrary]
        options.fetchLimit = 6000
        var found: [Surprise.Photo] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            if let date = asset.creationDate { found.append(Surprise.Photo(id: asset.localIdentifier, date: date, favorite: asset.isFavorite)) }
        }
        return found
    }

    nonisolated private static func assets(_ ids: [String]) -> [String: PHAsset] {
        var found: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in found[asset.localIdentifier] = asset }
        return found
    }

    /// Opens a day's best photos. False when too few of them are any good.
    private func load(_ moment: Surprise.Moment) async throws -> Bool {
        // Looking closely takes time, so a busy day is sampled evenly.
        let all = moment.photos, step = max(1, Double(all.count) / 30)
        let picked = Swift.Set(stride(from: 0, to: Double(all.count), by: step).map { all[Int($0)].id }).union(week ? wanted : [])
        let sample = all.filter { picked.contains($0.id) }
        let assets = Self.assets(sample.map(\.id))
        var seen: [Looked] = []
        for photo in sample {
            try Task.checkCancellation()
            guard let asset = assets[photo.id] else { continue }
            guard let small = await Self.image(asset, side: 448) else { try miss(); continue }
            guard let look = await Self.look(small, id: photo.id, favorite: photo.favorite, feeling: week) else { continue }
            seen.append(look)
        }
        good = Self.withoutLookalikes(seen)
        return try await fill(moment)
    }

    /// Opens the best of the good photos, the ones that suit the mood first.
    private func fill(_ moment: Surprise.Moment, keepsStyle: Bool = false) async throws -> Bool {
        self.moment = moment
        if week { mood = asked ?? Surprise.Mood.shared(good.map(\.fits)) }
        // A mood someone asked for leaves out what doesn't fit it, if enough does.
        let best = asked?.fitting(good) { $0.fits } ?? good
        // Far enough apart that nothing else decides: photos someone turned to first, ones already used last.
        let scores = Dictionary(uniqueKeysWithValues: best.map { one in
            (one.id, one.score + (week ? one.fits[mood, default: 0] + (wanted.contains(one.id) ? 20 : 0) - (used.contains(one.id) ? 40 : 0) : 0))
        })
        let assets = Self.assets(best.map(\.id))
        var found: [PhotoSetItem] = [], ranks: [UUID: Double] = [:], sources: [UUID: String] = [:]
        for id in Surprise.choose(best.map(\.id), scores: scores) {
            try Task.checkCancellation()
            guard let asset = assets[id] else { continue }
            guard let whole = await Self.image(asset, side: 1920) else { try miss(); continue }
            opened = .now
            guard let data = whole.jpegData(compressionQuality: 0.92), var item = await PhotoSetItem.read(data) else { continue }
            item.taken = asset.creationDate
            found.append(item)
            ranks[item.id] = scores[id]
            sources[item.id] = id
        }
        guard found.count >= Surprise.fewest else { return false }
        (items, self.ranks, self.sources) = (found, ranks, sources)
        (title, shown) = (moment.title, moment.photos.map(\.id))
        let thisYear = Calendar.current.isDate(moment.start, equalTo: .now, toGranularity: .year)
        let days = Calendar.current.isDate(moment.start, inSameDayAs: moment.end) ? moment.start.formatted(thisYear ? .dateTime.month(.wide).day() : .dateTime.month(.wide).day().year())
            : (moment.start..<moment.end).formatted(thisYear ? .interval.month(.wide).day() : .interval.month(.wide).day().year())
        detail = "from \(days)"
        if !keepsStyle { pick() }
        return true
    }

    nonisolated private static func image(_ asset: PHAsset, side: CGFloat) async -> UIImage? {
        let options = PHImageRequestOptions()
        // One answer, and photos kept in iCloud are fetched from there.
        (options.deliveryMode, options.resizeMode, options.isNetworkAccessAllowed) = (.highQualityFormat, .fast, true)
        return await withCheckedContinuation { done in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: options) { image, _ in done.resume(returning: image) }
        }
    }

    private struct Looked: @unchecked Sendable { var id: String, score: Double, print: VNFeaturePrintObservation?, fits: [Surprise.Mood: Double] = [:] }

    /// How good a photo is, or nothing for receipts, notes and the like (from iOS 18, which can tell).
    nonisolated private static func look(_ image: UIImage, id: String, favorite: Bool, feeling: Bool) async -> Looked? {
        guard let picture = image.cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> Looked? in
            func see(_ request: VNRequest) { try? VNImageRequestHandler(cgImage: picture).perform([request]) }
            var score = favorite ? 0.5 : 0
            if #available(iOS 18.0, *) {
                let beauty = VNCalculateImageAestheticsScoresRequest()
                see(beauty)
                if let found = beauty.results?.first {
                    if found.isUtility, !favorite { return nil }
                    score += Double(found.overallScore)
                }
            }
            let copy = VNGenerateImageFeaturePrintRequest()
            see(copy)
            var fits: [Surprise.Mood: Double] = [:]
            if feeling {
                let things = VNClassifyImageRequest()
                see(things)
                let seen = Dictionary((things.results ?? []).map { ($0.identifier, Double($0.confidence)) }, uniquingKeysWith: max), people = SetPhoto.faces(picture) != nil
                for mood in Surprise.Mood.allCases { fits[mood] = mood.fit(seen, people: people) }
            }
            return Looked(id: id, score: score, print: copy.results?.first, fits: fits)
        }.value
    }

    /// The best one of each set of near copies.
    nonisolated private static func withoutLookalikes(_ all: [Looked]) -> [Looked] {
        var kept: [Looked] = []
        for one in all.sorted(by: { $0.score > $1.score }) {
            let copy = kept.contains { other in
                var distance = Float(1)
                guard let a = one.print, let b = other.print, (try? a.computeDistance(&distance, to: b)) != nil else { return false }
                // Closer than this, two photos show the same thing.
                return distance < 0.35
            }
            if !copy { kept.append(one) }
        }
        let ids = Swift.Set(kept.map(\.id))
        return all.filter { ids.contains($0.id) }
    }
}
