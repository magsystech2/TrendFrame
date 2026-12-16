import Foundation

/// Mock catalog for V1. Replace `all` with a fetch from your backend; the rest of the
/// app only depends on `[MotionTemplate]`.
enum TemplateCatalog {
    static let all: [MotionTemplate] = [
        MotionTemplate(id: "slow-burn", name: "Slow Burn", tagline: "A cinematic push into the moment",
                       motion: .slowZoom, palette: [0x2B0F3A, 0xFF6B3D, 0xFFD27A],
                       isTrending: true, isNew: false, isEarlyAccess: false, duration: 5, weeklyUses: 48_200),
        MotionTemplate(id: "heartbeat", name: "Heartbeat", tagline: "Pulses on every beat drop",
                       motion: .heartbeat, palette: [0x2A0010, 0xE5383B, 0xFFB3C1],
                       isTrending: true, isNew: false, isEarlyAccess: false, duration: 5, weeklyUses: 39_700),
        MotionTemplate(id: "orbit", name: "Orbit", tagline: "Slow circle around your subject",
                       motion: .orbit, palette: [0x10002B, 0x7B2CBF, 0xE0AAFF],
                       isTrending: true, isNew: false, isEarlyAccess: false, duration: 6, weeklyUses: 31_050),
        MotionTemplate(id: "pull-away", name: "Pull Away", tagline: "The reveal everyone's posting",
                       motion: .pullBack, palette: [0x0B1D3A, 0x3A7BD5, 0xBFE3FF],
                       isTrending: true, isNew: false, isEarlyAccess: false, duration: 5, weeklyUses: 27_400),
        MotionTemplate(id: "flashback", name: "Flashback", tagline: "Strobe flashes, memory vibes",
                       motion: .flashback, palette: [0x000814, 0x003566, 0xFFC300],
                       isTrending: false, isNew: true, isEarlyAccess: false, duration: 5, weeklyUses: 12_900),
        MotionTemplate(id: "beat-cut", name: "Beat Cut", tagline: "Snap zooms that hit the rhythm",
                       motion: .beatCut, palette: [0x001219, 0x0A9396, 0xE9D8A6],
                       isTrending: false, isNew: true, isEarlyAccess: false, duration: 5, weeklyUses: 9_800),
        MotionTemplate(id: "golden-drift", name: "Golden Drift", tagline: "Smooth sideways glide",
                       motion: .drift, palette: [0x3D1E0F, 0xE0913A, 0xFFE8B0],
                       isTrending: false, isNew: false, isEarlyAccess: false, duration: 6, weeklyUses: 18_300),
        MotionTemplate(id: "rise-up", name: "Rise Up", tagline: "Tilt from ground to sky",
                       motion: .rise, palette: [0x081C15, 0x2D6A4F, 0xB7E4C7],
                       isTrending: false, isNew: false, isEarlyAccess: false, duration: 5, weeklyUses: 7_450),
        MotionTemplate(id: "handheld-35", name: "Handheld 35mm", tagline: "Raw, film-camera energy",
                       motion: .handheld, palette: [0x1C1C1C, 0x6B705C, 0xFFE8D6],
                       isTrending: false, isNew: false, isEarlyAccess: false, duration: 5, weeklyUses: 15_600),
        MotionTemplate(id: "dream-float", name: "Dream Float", tagline: "Weightless, soft and slow",
                       motion: .dreamFloat, palette: [0x22223B, 0x9A8C98, 0xF2E9E4],
                       isTrending: false, isNew: false, isEarlyAccess: false, duration: 6, weeklyUses: 6_200),
        MotionTemplate(id: "spin-drop", name: "Spin Drop", tagline: "Spins in and lands the shot",
                       motion: .spinDrop, palette: [0x03045E, 0x00B4D8, 0xCAF0F8],
                       isTrending: false, isNew: true, isEarlyAccess: true, duration: 5, weeklyUses: 2_100),
        MotionTemplate(id: "vertigo", name: "Vertigo", tagline: "Hitchcock dolly-zoom rush",
                       motion: .vertigo, palette: [0x1A0B2E, 0xC2185B, 0xFF8A65],
                       isTrending: false, isNew: true, isEarlyAccess: true, duration: 5, weeklyUses: 1_480),
    ]

    static var trending: [MotionTemplate] { all.filter(\.isTrending) }

    static func template(id: String) -> MotionTemplate? {
        all.first { $0.id == id }
    }

    /// Trends refresh every Monday at 00:00 local time.
    static func nextRefresh(after date: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.nextDate(
            after: date,
            matching: DateComponents(hour: 0, minute: 0, second: 0, weekday: 2),
            matchingPolicy: .nextTime
        ) ?? date.addingTimeInterval(7 * 24 * 3600)
    }
}
