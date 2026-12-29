import Foundation

/// How a tune counts: its speed, and the beats in a bar.
struct Beat: Hashable, Sendable {
    var perMinute: Double
    var bar: Int
    init(_ perMinute: Double, bar: Int = 4) { self.perMinute = perMinute; self.bar = bar }

    /// Seconds from one beat to the next.
    var length: Double { 60 / perMinute }

    /// One place of a photo set, as far as a tune is concerned.
    struct Place {
        /// Seconds it stays without a tune.
        var length: Double
        var entrance = Dressing.Entrance.cut
        /// Seconds its words take to read.
        var reading = 0.0
    }

    /// How long each place stays, so that every photo changes on a beat and the video ends with a bar. Then it stays in time when it plays again.
    /// Of all the ways to do that, it takes the one closest to how the set is timed without a tune.
    func stays(_ places: [Place]) -> [Double] {
        // Photo sets are drawn at 30 frames a second.
        let frame = 1.0 / 30, whole = places.reduce(0) { $0 + $1.length }
        /// The beats each place gets, and how far that is from the set's own times.
        struct Way { var beats: [Int] = [], cost = 0.0 }
        /// The best way so far to end on each beat.
        var ways: [Way?] = [Way()]
        for (at, place) in places.enumerated() {
            let before = at > 0 ? places[at - 1] : nil, next = at + 1 < places.count ? places[at + 1] : nil
            // It starts a little before its own beat, and leaves a little before the next one's.
            let own = (before == nil ? 0 : place.entrance.lead) - (next?.entrance.lead ?? 0)
            let least = max(1, Int(((place.reading - own) / length - 0.03).rounded(.up)))
            let far = max(least + 2 * bar, Int((2.5 * place.length / length).rounded(.up)))
            var longer = [Way?](repeating: nil, count: ways.count + far)
            for beats in least...far {
                let off = log(Double(beats) * length / place.length), shape = off * off * (off < 0 ? 1.5 : 1)
                for (end, way) in ways.enumerated() {
                    guard let way else { continue }
                    let left = (end + beats) % bar
                    var cost = way.cost + shape
                    if let next, left > 0 {
                        // Flights end with a bar. The middle of one is nearly as good for the rest, and quick photos change on any beat.
                        if next.entrance == .through { cost += 10 } else if min(place.length, next.length) >= 1 { cost += left * 2 == bar ? 0.05 : 2 }
                    } else if left > 0 { continue }
                    // Places that are about as long as each other stay that way. Only the last one may wait for the bar to end.
                    if let before, let last = way.beats.last, beats < last || (beats > last && next != nil), max(place.length, before.length) < 1.2 * min(place.length, before.length) { cost += 0.2 }
                    if cost < longer[end + beats]?.cost ?? .infinity { longer[end + beats] = Way(beats: way.beats + [beats], cost: cost) }
                }
            }
            ways = longer
        }
        func cost(_ way: Way) -> Double { let off = log(Double(way.beats.reduce(0, +)) * length / whole); return way.cost + 2 * off * off }
        var cuts = [0.0], end = 0
        for (at, beats) in (ways.compactMap { $0 }.min { cost($0) < cost($1) }?.beats ?? []).enumerated() {
            end += beats
            cuts.append((Double(end) * length / frame).rounded() * frame - (at + 1 < places.count ? places[at + 1].entrance.lead : 0))
        }
        return zip(cuts, cuts.dropFirst()).map { $1 - $0 }
    }

    /// How long after its photo a line comes in that waits this long without a tune: on one of the next beats.
    func wait(_ delay: Double, _ entrance: Dressing.Entrance) -> Double {
        delay < entrance.lead ? delay : entrance.lead + (delay / 0.8).rounded(.up) * length
    }
}

extension Dressing.Entrance {
    /// How long before its beat a photo starts to come in. A cut is right on it, a move is half over there, and a flight has landed.
    var lead: Double { switch self { case .cut, .flash: 0; case .through: 17.0 / 30; default: 3.0 / 30 } }
}
