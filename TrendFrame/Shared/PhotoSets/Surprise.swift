import Foundation

/// Finds days worth a short video among someone's photos, and what to make of them. LineCut's own
/// (KeelCore/Surprise.swift), so change it in both apps.
enum Surprise {
    struct Photo: Equatable, Sendable {
        var id: String, date: Date, favorite: Bool
        init(id: String, date: Date, favorite: Bool = false) { (self.id, self.date, self.favorite) = (id, date, favorite) }
    }

    /// Photos from one day, or one weekend.
    struct Moment: Equatable, Sendable {
        var title: String
        var photos: [Photo]
        var start: Date { photos.first?.date ?? .distantPast }
        var end: Date { photos.last?.date ?? .distantPast }
    }

    static let fewest = 3, most = 8

    /// The best days first. Lately, this day in another year, and favorites count for more.
    static func moments(_ photos: [Photo], hidden: Set<String> = [], now: Date = .now, calendar: Calendar = .current) -> [Moment] {
        let taken = photos.filter { $0.date <= now }.sorted { $0.date < $1.date }
        let days = Dictionary(grouping: taken) { photo in
            let day = calendar.startOfDay(for: photo.date)
            // Sunday joins the Saturday before it.
            return calendar.component(.weekday, from: day) == 1 ? calendar.date(byAdding: .day, value: -1, to: day) ?? day : day
        }
        return days.values.compactMap { all -> (Moment, Double)? in
            let kept = withoutBursts(all, hidden: hidden)
            guard kept.count >= fewest, let first = kept.first, let last = kept.last else { return nil }
            let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: last.date), to: calendar.startOfDay(for: now)).day ?? 0
            var score = Double(min(kept.count, 20) + 4 * min(kept.count(where: \.favorite), 5))
            score += ago <= 14 ? 12 : ago <= 60 ? 6 : 0
            if years(first.date, last.date, now, calendar) != nil { score += 15 }
            return (Moment(title: title(first.date, last.date, now, calendar), photos: kept), score)
        }
        .sorted { ($0.1, $0.0.end) > ($1.1, $1.0.end) }.map(\.0)
    }

    /// The last seven days together, if there is enough to show.
    static func week(_ photos: [Photo], hidden: Set<String> = [], now: Date = .now, calendar: Calendar = .current) -> Moment? {
        guard let from = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) else { return nil }
        let kept = withoutBursts(photos.filter { $0.date >= from && $0.date <= now }.sorted { $0.date < $1.date }, hidden: hidden)
        return kept.count < fewest ? nil : Moment(title: "This week", photos: kept)
    }

    /// Five of them from across the week, in the order they were taken. Each turn shows others until all have been shown.
    static func glimpse(_ ids: [String], turn: Int, count: Int = 5) -> [String] {
        guard ids.count > count else { return ids }
        // The first of each fifth of the week, then the second of each, and so on.
        let parts = (0..<count).map { Array(ids[$0 * ids.count / count..<($0 + 1) * ids.count / count]) }
        let mixed = (0..<(parts.map(\.count).max() ?? 0)).flatMap { row in parts.compactMap { row < $0.count ? $0[row] : nil } }
        let first = (max(0, turn) % mixed.count) * count % mixed.count
        let few = Set((0..<count).map { mixed[(first + $0) % mixed.count] })
        return ids.filter(few.contains)
    }

    /// One photo from each burst, a favorite if there is one. A burst with a hidden photo is left out whole, or the day would come back with its near copies.
    static func withoutBursts(_ photos: [Photo], hidden: Set<String> = []) -> [Photo] {
        var kept: [Photo] = []
        for photo in photos {
            if let last = kept.last, photo.date.timeIntervalSince(last.date) < 10 {
                if !hidden.contains(last.id), hidden.contains(photo.id) || photo.favorite && !last.favorite { kept[kept.count - 1] = photo }
            } else { kept.append(photo) }
        }
        return kept.filter { !hidden.contains($0.id) }
    }

    /// Whole years since, when it is this same day.
    private static func years(_ first: Date, _ last: Date, _ now: Date, _ calendar: Calendar) -> Int? {
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        for date in [first, last] {
            let day = calendar.dateComponents([.year, .month, .day], from: date)
            if day.month == today.month, day.day == today.day, let then = day.year, let this = today.year, this > then { return this - then }
        }
        return nil
    }

    private static func title(_ first: Date, _ last: Date, _ now: Date, _ calendar: Calendar) -> String {
        if let years = years(first, last, now, calendar) { return years == 1 ? "A year ago today" : "\(years) years ago today" }
        func text(_ template: String) -> String {
            let format = DateFormatter()
            (format.calendar, format.timeZone, format.locale) = (calendar, calendar.timeZone, calendar.locale ?? .current)
            format.setLocalizedDateFormatFromTemplate(template)
            return format.string(from: first)
        }
        let weekend = !calendar.isDate(first, inSameDayAs: last)
        let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: last), to: calendar.startOfDay(for: now)).day ?? 0
        if ago == 0, !weekend { return "Today" }
        if ago < 7 { return weekend ? "Your weekend" : "Your \(text("EEEE"))" }
        let same = calendar.component(.year, from: first) == calendar.component(.year, from: now)
        return weekend ? "A weekend in \(text(same ? "MMMM" : "MMMMy"))" : text(same ? "MMMMd" : "MMMMdy")
    }

    /// The best of them by score, back in the order they were taken.
    static func choose(_ ids: [String], scores: [String: Double], most: Int = most) -> [String] {
        let best = Set(ids.sorted { scores[$0, default: 0] > scores[$1, default: 0] }.prefix(most))
        return ids.filter(best.contains)
    }

    /// Calm styles that suit these photos. In the longer ones, one or two shots from the camera would come back too often.
    static func styles(_ count: Int, people: Bool = false, oneDay: Bool = false, wide: Bool = false) -> [PhotoSet] {
        if count < 3 { return [.storyText, .photoWords].filter { !wide || $0.suitsWide } }
        let calm: [PhotoSet] = count >= 6 ? [.recap, .filmCuts, .photoDump] : [.storyText, .recap, .filmCuts]
        return (calm + (people ? [.peopleFirst] : []) + (oneDay ? [.oneDay] : [])).filter { !wide || $0.suitsWide }
    }

    /// What a set of photos feels like.
    enum Mood: String, CaseIterable, Identifiable, Sendable {
        case calm, lively, together
        var id: Self { self }
        var title: String { rawValue.capitalized }

        private static let calmThings: Set<String> = ["sky", "blue_sky", "sunset_sunrise", "ocean", "lake", "water_body", "beach", "river", "waterfall", "mountain", "hill", "forest", "foliage", "flower",
            "garden", "field", "grass", "land", "snow", "moon", "night_sky", "coffee", "tea_drink", "book", "candle", "cat", "path", "shore", "sand"]
        private static let livelyThings: Set<String> = ["crowd", "concert", "celebration", "party", "fireworks", "sparkler", "sport", "ballgames", "dancing", "dog", "amusement_park", "carnival", "parade", "nightclub",
            "disco_ball", "birthday_cake", "cake", "balloon", "bicycle", "surfing", "skiing", "swimming", "skateboarding", "soccer", "basketball", "stadium", "cityscape", "singer", "games", "rollercoaster", "motorcycle", "cocktail"]

        /// How well one photo fits, from nothing to one, by what can be seen in it.
        func fit(_ things: [String: Double], people: Bool) -> Double {
            func most(_ wanted: Set<String>) -> Double { things.filter { wanted.contains($0.key) }.values.max() ?? 0 }
            return switch self {
            case .calm: most(Self.calmThings) * (people || things["crowd", default: 0] > 0.3 ? 0.5 : 1) // friends under a blue sky are about the friends
            case .lively: most(Self.livelyThings)
            case .together: people ? 1 : things["people", default: 0]
            }
        }

        /// The ones that suit this mood, or all of them when too few do.
        func fitting<Photo>(_ all: [Photo], _ fits: (Photo) -> [Mood: Double]) -> [Photo] {
            let kept = all.filter { fits($0)[self, default: 0] >= 0.3 }
            return kept.count >= Surprise.fewest ? kept : all
        }

        /// The mood most of the photos share. Calm when nothing stands out.
        static func shared(_ fits: [[Mood: Double]]) -> Mood {
            func total(_ mood: Mood) -> Double { fits.reduce(0) { $0 + $1[mood, default: 0] } }
            return allCases.reduce(.calm) { total($1) > total($0) + 0.001 ? $1 : $0 }
        }

        func styles(wide: Bool = false) -> [PhotoSet] {
            let all: [PhotoSet] = switch self {
            case .calm: [.recap, .filmCuts]
            case .lively: [.photoDump, .storyText, .moments]
            case .together: [.peopleFirst, .recap, .moments]
            }
            return all.filter { !wide || $0.suitsWide }
        }
    }

    /// The style not seen for the longest time. The last one in the list was seen last.
    static func next(_ styles: [PhotoSet], seen: [PhotoSet]) -> PhotoSet {
        styles.enumerated().min { (seen.lastIndex(of: $0.element) ?? -1, $0.offset) < (seen.lastIndex(of: $1.element) ?? -1, $1.offset) }?.element ?? .recap
    }

    /// The days in order, starting after the one shown last.
    static func following(_ last: String?, in moments: [Moment]) -> [Moment] {
        guard let last, let at = moments.firstIndex(where: { $0.photos.contains { $0.id == last } }) else { return moments }
        return Array(moments[(at + 1)...] + moments[...at])
    }

    /// The template's words, about this day.
    static func texts(_ template: PhotoSet, title: String) -> [String] {
        switch template {
        case .storyText: ["it started as", "just another", "ordinary day", "THEN THIS"]
        case .birthday, .holiday: template.lines.map(\.text)
        default: template.lines.indices.map { $0 == 0 ? title : "" }
        }
    }
}
