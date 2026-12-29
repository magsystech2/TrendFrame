import Foundation

/// How a tune counts: its speed, and the beats in a bar.
struct Beat: Hashable, Sendable {
    var perMinute: Double
    var bar: Int
    init(_ perMinute: Double, bar: Int = 4) { self.perMinute = perMinute; self.bar = bar }

    /// Seconds from one beat to the next.
    var length: Double { 60 / perMinute }

    /// How long each photo of 3D moments stays. Every flight is over on the first beat of a bar, and the video ends with a bar,
    /// so it stays in time when it plays again.
    func stays(_ count: Int, title: String, ending: String) -> [Double] {
        // Photo sets are drawn at 30 frames a second, and a flight is over 17 frames after it starts.
        let frame = 1.0 / 30, flight = 17 * frame
        /// One bar, or two where that is too short to read the words.
        func beats(_ text: String, less: Double) -> Int {
            let words = text.split(whereSeparator: \.isWhitespace).count, needed = words == 0 ? 1.2 : max(1.7, 0.4 + 0.25 * Double(words))
            return Double(bar) * length - less < needed ? bar * 2 : bar
        }
        var cuts = [0.0], landed = 0
        for at in 0..<count {
            let isFirst = at == 0, isLast = at == count - 1
            // The ending comes in half a second after its flight starts.
            landed += isFirst ? beats(title, less: isLast ? 0 : flight) : isLast ? beats(ending, less: 0.5 - flight) : bar
            cuts.append((Double(landed) * length / frame).rounded() * frame - (isLast ? 0 : flight))
        }
        return zip(cuts, cuts.dropFirst()).map { $1 - $0 }
    }
}
