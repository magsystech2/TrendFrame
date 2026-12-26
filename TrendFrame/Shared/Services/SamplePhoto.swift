import CoreGraphics
import Foundation
import ImageIO

/// The bundled photos the templates play on until the user picks their own. They are the ones
/// LineCut's template previews use, from Unsplash, and show no clear faces.
enum SamplePhoto: String {
    case lake, skyline, friends, dog, coffee, snow, crowd, meadow, city

    init(for template: MotionTemplate) {
        self = switch template.id {
        case "the-reveal", "drift", "starfall": .lake
        case "beat-drop", "pulse", "beat-cut": .crowd
        case "slow-burn", "golden-hour", "flashback": .skyline
        case "memory-glow", "dream-float": .friends
        case "heartbeat": .dog
        case "spotlight": .snow
        case "glow-up", "ripple", "spin-drop": .coffee
        case "orbit", "breathe": .meadow
        case "moonrise", "handheld-35", "vertigo": .city
        // A template added to the hosted catalog later.
        default:
            switch template.artwork {
            case .landscape: .lake
            case .portrait: .friends
            case .night: .city
            }
        }
    }

    static func image(for template: MotionTemplate) -> CGImage? {
        guard let url = Bundle.main.url(forResource: "sample-" + SamplePhoto(for: template).rawValue, withExtension: "jpg"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
