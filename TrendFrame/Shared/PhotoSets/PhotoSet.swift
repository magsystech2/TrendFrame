import CoreGraphics
import CoreText
import Foundation

// LineCut's designs for several photos and for words. The places, times, words and sizes are
// LineCut's own (KeelCore/Template.swift), so change them in both apps.

/// How a design shows one photo, and how that photo comes in.
struct Dressing: Equatable, Sendable {
    /// Filling the frame, as a printed photo, or as a small pile of them.
    /// Blur is a backdrop for words, inset puts color on black and white, and develop turns from one to the other.
    enum Layout: Sendable { case full, card, stack, blur, inset, develop }
    /// Through flies past whoever stands in front, into the next photo.
    enum Entrance: Sendable { case cut, fade, slide, rise, zoom, flash, spin, strips, sweep, through }
    var layout: Layout
    var entrance: Entrance
    /// Degrees.
    var tilt = 0.0
    /// How much darker, so words stand out.
    var dim = 0.0
    /// Words stand above the print, which sits lower and a little smaller, or at the top of a photo that fills the screen, which gets some shade there.
    var wordsOnTop = false
    /// The camera moves through the photo in 3D.
    var isDeep = false
    init(_ layout: Layout, _ entrance: Entrance, tilt: Double = 0, dim: Double = 0) { (self.layout, self.entrance, self.tilt, self.dim) = (layout, entrance, tilt, dim) }
}

/// A ready-made video for several photos: timed places for them, with words, a background and moves of its own.
enum PhotoSet: String, CaseIterable, Identifiable, Sendable {
    case moments, photoWords, storyText, photoDump, filmCuts, recap, oneDay, peopleFirst, threeWords, beforeAfter, list, quote, bigWords, birthday, holiday, product
    var id: Self { self }

    enum Face: Sendable {
        case clean, rounded, serif, poster, typed, script
    }

    enum Tint: Sendable {
        case white, black, yellow, red, green, blue, pink
        var rgb: (Double, Double, Double) {
            switch self {
            case .white: (1, 1, 1); case .black: (0.07, 0.07, 0.07); case .yellow: (1, 0.84, 0.2); case .red: (1, 0.27, 0.23)
            case .green: (0.35, 0.9, 0.45); case .blue: (0.35, 0.68, 1); case .pink: (1, 0.5, 0.75)
            }
        }
    }

    enum Back: Sendable {
        case shadow, outline, dark, light, plain
        /// Huge letters with the video showing through them, and black around them.
        case photo
    }

    enum Motion: Sendable {
        case none, fade, pop, rise
        /// One word after another.
        case words
    }

    /// Behind the printed photos. The blur is made from the photo itself.
    enum Paper: Sendable { case blur, colors((Double, Double, Double), (Double, Double, Double)) }
    enum Decor: Sendable { case none, confetti, snow, glow }

    struct Slot: Equatable, Sendable {
        var length: Double
        var dressing: Dressing
        /// Shows the picture of the place before it again.
        var again = false
    }

    /// Words the person can change.
    struct Line: Sendable {
        var prompt: String
        var text: String
        /// The first place it shows on, and how many it stays for.
        var from: Int, places: Int
        var y: Double, size: Double
        var face: Face, color: Tint, back: Back, motion: Motion
        var tall = 0.24
        var delay: Double? = nil
    }

    var title: String {
        switch self {
        case .photoDump: "Photo dump"; case .recap: "Recap"; case .birthday: "Birthday"; case .holiday: "Holiday"; case .bigWords: "Big words"; case .product: "Product"
        case .photoWords: "Photo words"; case .storyText: "Story text"; case .quote: "Quote"; case .filmCuts: "Film cuts"
        case .oneDay: "One day"; case .peopleFirst: "People first"; case .threeWords: "Three words"; case .beforeAfter: "Before & After"; case .list: "List"; case .moments: "3D moments"
        }
    }
    var detail: String {
        switch self {
        case .moments: "Fly from photo to photo in 3D."
        case .photoDump: "Quick cuts and piles of prints."
        case .recap: "A calm look back at a year, a trip or a day."
        case .birthday: "Prints and confetti for someone you love."
        case .holiday: "Prints and falling snow."
        case .bigWords: "Your sentence, one huge word at a time."
        case .product: "Show a product, two reasons and a price."
        case .photoWords: "Your photo inside huge letters."
        case .storyText: "A few lines build up, then your photos."
        case .quote: "One photo, words that come slowly."
        case .oneDay: "Prints in order, each with its time."
        case .peopleFirst: "Slow, warm looks at the people you love."
        case .threeWords: "Three quiet words, a photo for each."
        case .beforeAfter: "How it was, then how it is now."
        case .list: "A title, then one thing on each photo."
        case .filmCuts: "Strips, light and black and white to color."
        }
    }

    var paper: Paper {
        switch self {
        case .moments, .photoDump, .recap, .bigWords, .photoWords, .storyText, .quote, .filmCuts, .peopleFirst, .threeWords, .beforeAfter, .list: .blur
        case .oneDay: .colors((0.97, 0.95, 0.91), (0.93, 0.89, 0.82))
        case .birthday: .colors((1, 0.62, 0.72), (0.99, 0.82, 0.55))
        case .holiday: .colors((0.05, 0.3, 0.22), (0.02, 0.13, 0.12))
        case .product: .colors((0.99, 0.95, 0.88), (0.95, 0.85, 0.74))
        }
    }
    var decor: Decor {
        switch self { case .birthday: .confetti; case .holiday: .snow; case .recap: .glow; default: .none }
    }

    /// TikTok, Reels and Shorts draw over the top 11% of a tall video, its bottom 22% and most of its right side,
    /// and the badge sits just above that (see `SafeZone`). So the words stand together near the top: a first line, and a smaller second one.
    private static let first = 0.175, second = 0.243

    var lines: [Line] {
        let year = Calendar.current.component(.year, from: .now)
        return switch self {
        case .moments: [
            Line(prompt: "Title", text: "GOOD TIMES", from: 0, places: 1, y: 0.2, size: 0.2, face: .poster, color: .white, back: .shadow, motion: .rise, tall: 0.14),
            Line(prompt: "Ending, if you want one", text: "", from: -1, places: 1, y: 0.2, size: 0.2, face: .poster, color: .white, back: .shadow, motion: .rise, tall: 0.14, delay: 0.5)]
        case .photoDump: [Line(prompt: "Title", text: "photo dump", from: 0, places: 1, y: 0.155, size: 0.15, face: .rounded, color: .white, back: .shadow, motion: .pop, tall: 0.1)]
        case .recap: [
            Line(prompt: "Title", text: "My \(year)", from: 0, places: 1, y: 0.48, size: 0.2, face: .serif, color: .white, back: .shadow, motion: .fade),
            Line(prompt: "Ending", text: "See you in \(year + 1)", from: -1, places: 1, y: 0.48, size: 0.13, face: .serif, color: .white, back: .shadow, motion: .fade)]
        case .birthday: [
            Line(prompt: "Title", text: "Happy birthday", from: 0, places: 99, y: Self.first, size: 0.125, face: .rounded, color: .white, back: .shadow, motion: .pop, tall: 0.1),
            Line(prompt: "Name or message", text: "to my favorite person", from: 0, places: 99, y: Self.second, size: 0.075, face: .rounded, color: .white, back: .shadow, motion: .rise, tall: 0.07)]
        case .holiday: [
            Line(prompt: "Title", text: "Happy holidays", from: 0, places: 99, y: Self.first, size: 0.125, face: .serif, color: .yellow, back: .shadow, motion: .fade, tall: 0.1),
            Line(prompt: "Message", text: "from our home to yours", from: 0, places: 99, y: Self.second, size: 0.07, face: .serif, color: .white, back: .shadow, motion: .fade, tall: 0.07)]
        case .bigWords: [Line(prompt: "Your sentence, up to 10 words", text: "Keep going you are so close", from: 0, places: 1, y: 0.5, size: 0.42, face: .poster, color: .white, back: .plain, motion: .pop, tall: 0.34)]
        case .photoWords: [
            Line(prompt: "First words", text: "You make every day", from: 0, places: 1, y: 0.5, size: 0.46, face: .poster, color: .white, back: .photo, motion: .words),
            Line(prompt: "Last words", text: "Feel like summer", from: 2, places: 1, y: 0.5, size: 0.46, face: .poster, color: .white, back: .photo, motion: .words)]
        case .storyText: [
            Line(prompt: "First line", text: "it started as", from: 0, places: 1, y: 0.33, size: 0.08, face: .clean, color: .white, back: .shadow, motion: .words, tall: 0.06),
            Line(prompt: "Second line", text: "just a quiet", from: 0, places: 1, y: 0.41, size: 0.15, face: .script, color: .white, back: .shadow, motion: .words, tall: 0.12, delay: 0.8),
            Line(prompt: "Third line", text: "little weekend", from: 0, places: 1, y: 0.5, size: 0.12, face: .serif, color: .white, back: .shadow, motion: .words, tall: 0.1, delay: 1.5),
            Line(prompt: "Big ending", text: "THEN THIS", from: 0, places: 1, y: 0.62, size: 0.26, face: .poster, color: .yellow, back: .shadow, motion: .pop, tall: 0.2, delay: 2.2)]
        case .quote: [
            Line(prompt: "Quote", text: "Go slowly, look around, and take the long way home.", from: 0, places: 1, y: 0.45, size: 0.115, face: .serif, color: .white, back: .shadow, motion: .words, tall: 0.45),
            Line(prompt: "Name, if you want one", text: "", from: 0, places: 1, y: 0.67, size: 0.055, face: .clean, color: .white, back: .shadow, motion: .fade, tall: 0.05, delay: 3)]
        case .oneDay: [Line(prompt: "Title", text: "One day", from: 0, places: 99, y: Self.first, size: 0.13, face: .serif, color: .black, back: .plain, motion: .fade, tall: 0.1)]
            + zip(["First", "Second", "Third", "Fourth", "Fifth"], ["Morning", "Late morning", "Afternoon", "Evening", "Night"]).enumerated().map { at, words in
                Line(prompt: "\(words.0) photo", text: words.1, from: at, places: 1, y: Self.second, size: 0.075, face: .serif, color: .black, back: .plain, motion: .fade, tall: 0.07)
            }
        case .peopleFirst: [
            Line(prompt: "Title", text: "my people", from: 0, places: 1, y: 0.5, size: 0.24, face: .script, color: .white, back: .shadow, motion: .fade),
            Line(prompt: "Ending", text: "always", from: -1, places: 1, y: 0.5, size: 0.24, face: .script, color: .white, back: .shadow, motion: .fade)]
        case .threeWords: zip(["First", "Second", "Third"], ["Rest", "Wander", "Repeat"]).enumerated().map { at, words in
            Line(prompt: "\(words.0) word", text: words.1, from: at, places: 1, y: 0.5, size: 0.24, face: .serif, color: .white, back: .shadow, motion: .fade)
        }
        case .beforeAfter: [
            Line(prompt: "First label", text: "Before", from: 0, places: 1, y: 0.19, size: 0.17, face: .serif, color: .white, back: .shadow, motion: .fade, tall: 0.14),
            Line(prompt: "Second label", text: "After", from: 1, places: 1, y: 0.19, size: 0.17, face: .serif, color: .white, back: .shadow, motion: .rise, tall: 0.14, delay: 0.4),
            Line(prompt: "What changed, if you want", text: "", from: 1, places: 1, y: 0.27, size: 0.085, face: .clean, color: .white, back: .shadow, motion: .rise, tall: 0.08, delay: 1)]
        case .list: [Line(prompt: "Title", text: "5 small things I love", from: 0, places: 1, y: 0.48, size: 0.17, face: .serif, color: .white, back: .shadow, motion: .fade, tall: 0.36)]
            + zip(["First", "Second", "Third", "Fourth", "Fifth"], ["1. Golden evenings", "2. Long walks", "3. Good company", "4. City lights", "5. This face"]).enumerated().map { at, words in
                Line(prompt: "\(words.0) thing", text: words.1, from: at + 1, places: 1, y: 0.19, size: 0.09, face: .serif, color: .white, back: .shadow, motion: .rise, tall: 0.14)
            }
        case .filmCuts: [Line(prompt: "Title", text: "One good day", from: 0, places: 1, y: 0.5, size: 0.17, face: .serif, color: .white, back: .shadow, motion: .fade)]
        case .product: [
            Line(prompt: "Product name", text: "Your product", from: 0, places: 1, y: 0.195, size: 0.14, face: .poster, color: .black, back: .plain, motion: .rise, tall: 0.14),
            Line(prompt: "First reason", text: "Why people love it", from: 1, places: 1, y: 0.19, size: 0.08, face: .clean, color: .black, back: .light, motion: .rise, tall: 0.12),
            Line(prompt: "Second reason", text: "One more good reason", from: 2, places: 1, y: 0.19, size: 0.08, face: .clean, color: .black, back: .light, motion: .rise, tall: 0.12),
            Line(prompt: "Price", text: "$25", from: -1, places: 1, y: 0.162, size: 0.155, face: .poster, color: .red, back: .plain, motion: .pop, tall: 0.12),
            Line(prompt: "What to do next", text: "Link in bio", from: -1, places: 1, y: 0.247, size: 0.065, face: .clean, color: .white, back: .dark, motion: .rise, tall: 0.05)]
        }
    }

    /// The ones also laid out for a wide picture.
    var suitsWide: Bool { [.recap, .filmCuts, .photoDump, .storyText].contains(self) }

    /// The words placed for a wide picture, where sizes are shares of its height.
    var wideLines: [Line] {
        guard suitsWide else { return lines }
        /// How far down, how large, and the most height each may take.
        let places: [(y: Double, size: Double, tall: Double)] = switch self {
        case .photoDump: [(0.1, 0.12, 0.17)]
        case .storyText: [(0.17, 0.08, 0.12), (0.3, 0.14, 0.2), (0.455, 0.115, 0.17), (0.7, 0.27, 0.36)]
        default: [(0.5, 0.2, 0.5), (0.5, 0.15, 0.4)]
        }
        return zip(lines, places).map { line, place in
            var line = line
            (line.y, line.size, line.tall) = place
            return line
        }
    }

    static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).prefix(10).map(String.init) }

    /// Its words are near the top, so a cropped sample keeps that part.
    var startsAtTop: Bool { [.moments, .oneDay, .birthday, .holiday, .product, .beforeAfter, .list].contains(self) }

    /// Whether its photos change on the beat of a tune. One photo alone has nothing to change to.
    var keepsBeat: Bool { self != .quote }

    /// The places to fill. Big words has one for each word. With a tune, they keep to its beat.
    func slots(_ texts: [String], beat: Beat? = nil) -> [Slot] {
        let all = places(max(1, texts.first.map { Self.words($0).count } ?? 1)), lines = said(texts, places: all.count)
        let words = all.indices.map { at in lines.filter { $0.from == at && $0.places == 1 }.map { (text: $0.text, delay: $0.line.delay) } }
        let stays = keepsBeat ? beat.map { self.stays(all, said: words, beat: $0) } : nil
        return all.enumerated().map { at, place in
            var slot = place
            if let stays { slot.length = stays[at] }
            // A white box reads well on any photo, and the list's own title stands in the middle.
            if startsAtTop { slot.dressing.wordsOnTop = [.card, .stack].contains(slot.dressing.layout) || self == .beforeAfter || (self == .list && at > 0) }
            if self == .moments {
                slot.dressing.isDeep = true
                // Only the photos that have words need the shade behind them.
                slot.dressing.wordsOnTop = !words[at].isEmpty
            }
            return slot
        }
    }
    /// Every line that says something, with the place it comes in at and how many it stays for.
    func said(_ texts: [String], places count: Int, wide: Bool = false) -> [(line: Line, text: String, from: Int, places: Int)] {
        var all: [(line: Line, text: String, from: Int, places: Int)] = []
        func add(_ line: Line, _ text: String, from: Int, places: Int) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, (0..<count).contains(from) { all.append((line, text, from, places)) }
        }
        for (at, line) in (wide ? wideLines : lines).enumerated() {
            let text = texts.indices.contains(at) ? texts[at] : line.text
            switch self {
            case .bigWords:
                for (place, word) in Self.words(text).enumerated() { add(line, word.uppercased(), from: place, places: 1) }
            case .threeWords:
                add(line, text, from: at, places: 1)
                // All three together at the end.
                var last = line
                last.y = 0.32 + 0.14 * Double(at)
                add(last, text, from: 3, places: 1)
            default:
                add(line, text, from: line.from < 0 ? count + line.from : line.from, places: line.places)
            }
        }
        return all
    }
    /// How long each place stays with a tune. `said` is what has to be read on it.
    private func stays(_ places: [Slot], said: [[(text: String, delay: Double?)]], beat: Beat) -> [Double] {
        beat.stays(places.enumerated().map { at, place in
            let entrance = place.dressing.entrance
            // One word is read at a glance.
            let reading = said[at].map { line in
                let words = line.text.split(whereSeparator: \.isWhitespace).count
                return (words > 1 ? 0.4 + 0.25 * Double(words) : 0) + (line.delay.map { beat.wait($0, entrance) } ?? 0)
            }.max() ?? 0
            // 3D moments flies on with every bar, and what it says stays a little longer.
            let flies = self == .moments
            return Beat.Place(length: flies ? Double(beat.bar) * beat.length : place.length, entrance: entrance, reading: flies && !said[at].isEmpty ? max(at == 0 ? 1.7 : 2.2, reading) : reading)
        })
    }
    /// `words` is how many big words has, one on each place.
    private func places(_ words: Int) -> [Slot] {
        func slot(_ length: Double, _ layout: Dressing.Layout, _ entrance: Dressing.Entrance, _ tilt: Double = 0, dim: Double = 0, again: Bool = false) -> Slot { Slot(length: length, dressing: Dressing(layout, entrance, tilt: tilt, dim: dim), again: again) }
        switch self {
        case .moments: return [slot(2.6, .full, .cut)] + (0..<4).map { _ in slot(2.2, .full, .through) } + [slot(2.8, .full, .through)]
        case .photoDump: return [slot(1.6, .stack, .cut, -3), slot(0.5, .full, .flash), slot(0.5, .full, .cut), slot(0.5, .full, .cut), slot(0.9, .card, .spin, 5), slot(0.5, .full, .flash),
                                 slot(0.5, .full, .cut), slot(0.9, .card, .slide, -4), slot(0.5, .full, .flash), slot(1.6, .stack, .zoom, 3)]
        case .recap: return [slot(2.2, .full, .cut, dim: 0.35), slot(1.6, .full, .fade), slot(1.6, .full, .slide), slot(1.6, .full, .zoom), slot(1.6, .full, .rise), slot(1.6, .full, .fade), slot(2.4, .full, .fade, dim: 0.4)]
        case .birthday: return [slot(2, .card, .cut, -4), slot(1.6, .card, .spin, 5), slot(1.6, .card, .slide, -3), slot(1.6, .stack, .rise, 3), slot(1.6, .card, .spin, -5), slot(2.2, .card, .zoom, 2)]
        case .holiday: return [slot(2.2, .card, .cut, 3), slot(1.8, .card, .fade, -4), slot(1.8, .card, .slide, 4), slot(1.8, .stack, .fade, -2), slot(1.8, .card, .rise, 3), slot(2.4, .card, .fade, -2)]
        case .bigWords:
            return (0..<words).map { slot($0 + 1 == words ? 1.6 : 0.8, .full, $0 == 0 ? .cut : $0 % 3 == 0 ? .zoom : $0 % 3 == 1 ? .cut : .flash, dim: 0.35) }
        case .photoWords: return [slot(3.2, .full, .cut), slot(1.2, .full, .cut, again: true), slot(3, .full, .flash), slot(1.8, .full, .cut, again: true)]
        case .storyText: return [slot(4.6, .blur, .cut, dim: 0.94), slot(1.6, .full, .flash, again: true), slot(1.4, .full, .fade), slot(1.4, .full, .zoom), slot(2, .full, .fade)]
        case .quote: return [slot(7, .full, .cut, dim: 0.42)]
        case .filmCuts: return [slot(2, .develop, .cut, dim: 0.15), slot(1.3, .full, .strips), slot(1.4, .inset, .sweep), slot(1.2, .full, .strips), slot(1.8, .develop, .sweep), slot(1.4, .inset, .strips), slot(2, .full, .sweep)]
        case .oneDay: return [slot(2, .card, .cut), slot(1.8, .card, .fade), slot(1.8, .card, .fade), slot(1.8, .card, .fade), slot(2.4, .card, .fade)]
        case .peopleFirst: return [slot(2.6, .full, .cut, dim: 0.3), slot(2.6, .develop, .fade), slot(2.4, .card, .fade, -2), slot(2.6, .develop, .fade), slot(2.8, .full, .fade, dim: 0.35)]
        case .threeWords: return [slot(1.9, .full, .cut, dim: 0.3), slot(1.9, .full, .fade, dim: 0.3), slot(1.9, .full, .fade, dim: 0.3), slot(2.8, .blur, .fade, dim: 0.35, again: true)]
        case .beforeAfter: return [slot(2.2, .full, .cut, dim: 0.12), slot(3.4, .full, .sweep)]
        case .list: return [slot(2, .full, .cut, dim: 0.4), slot(1.8, .full, .slide, dim: 0.12), slot(1.8, .full, .slide, dim: 0.12), slot(1.8, .full, .slide, dim: 0.12), slot(1.8, .full, .slide, dim: 0.12), slot(2.4, .full, .zoom, dim: 0.12)]
        case .product: return [slot(2.2, .card, .cut, -2), slot(2, .full, .slide), slot(2, .full, .slide), slot(1.6, .stack, .zoom, 2), slot(2.6, .card, .rise, 2)]
        }
    }

    /// Which of the chosen pictures each place shows.
    func pictures(_ texts: [String]) -> [Int] {
        var at = -1
        return slots(texts).map { if !$0.again || at < 0 { at += 1 }; return at }
    }
    /// The best order for some photos and clips: the longest places get the clips that fill them and
    /// the pictures that need the least cropping. The ones left over come last.
    func arrangement(_ texts: [String], candidates: [(duration: Double?, aspect: Double)], wide: Bool = false, beat: Beat? = nil) -> [Int] {
        guard !candidates.isEmpty else { return [] }
        let count = min(room(texts), candidates.count)
        var needs = Array(repeating: 0.0, count: count)
        // A picture that stays across places needs to last through all of them.
        let plan = PhotoSetPlan(self, texts: texts, photos: count, beat: beat)
        for run in plan.runs {
            let picture = plan.pictures[run.lowerBound] % count
            needs[picture] = max(needs[picture], run.reduce(0) { $0 + plan.slots[$1].length })
        }
        var unused = Array(candidates.indices), chosen = Array(repeating: 0, count: count)
        for i in needs.indices.sorted(by: { needs[$0] > needs[$1] }) {
            func score(_ index: Int) -> Double {
                let media = candidates[index]
                return max(0, needs[i] - (media.duration ?? needs[i])) * 10 + abs(log(max(0.01, media.aspect) / (wide && suitsWide ? 16.0 / 9 : 9.0 / 16)))
            }
            guard let best = unused.min(by: { score($0) < score($1) }) else { break }
            chosen[i] = best
            unused.removeAll { $0 == best }
        }
        return chosen + unused
    }
    /// How many different pictures there is room for.
    func room(_ texts: [String]) -> Int { (pictures(texts).last ?? 0) + 1 }

    /// The largest size, up to the design's own, at which no word breaks and the text keeps to its place.
    static func fit(_ text: String, _ line: Line, wide: Bool = false) -> Double {
        func measure(_ text: String, _ points: Double, _ room: Double) -> CGSize {
            let text = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): SetWords.font(points, line.face)])
            return CTFramesetterSuggestFrameSizeWithConstraints(CTFramesetterCreateWithAttributedString(text), CFRange(), nil, CGSize(width: room, height: 1e5), nil)
        }
        func reach(_ points: Double, _ room: Double) -> Double {
            let text = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): SetWords.font(points, line.face)])
            return SetWords.reach(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(), CGPath(rect: CGRect(x: 0, y: 0, width: room, height: 1e5), transform: nil), nil))
        }
        let longest = text.split(whereSeparator: \.isWhitespace).map(String.init).max { measure($0, 100, 1e5).width < measure($1, 100, 1e5).width } ?? text
        var size = line.size
        // The short side is 1000, and the long one 1778.
        let across = wide ? 1600.0 : 900, down = wide ? 1000.0 : 1778
        while size > 0.03, measure(longest, size * 1000, 1e5).width > across - 40 || measure(text, size * 1000, across).height > line.tall * down
                || reach(size * 1000, across) > (wide ? 889 : 500) - 16 { size *= 0.94 } // a script "j" must not swing out of the picture
        return size
    }
}
