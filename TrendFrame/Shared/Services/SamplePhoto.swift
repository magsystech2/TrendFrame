import CoreGraphics
import Foundation
import ImageIO

/// The bundled photos the templates play on until the user picks their own. They are the ones
/// LineCut's template previews use, from Unsplash, and show no clear faces.
enum SamplePhoto: String {
    case lake, skyline, friends, dog, coffee, snow, crowd, meadow, city

    init(for template: MotionTemplate) {
        self = switch template.id {
        case "the-reveal", "depth", "color-pop": .lake
        case "golden-hour", "super-8": .skyline
        case "memory-glow": .friends
        case "photobooth", "cover-story": .dog
        case "orbit-3d": .crowd
        case "spotlight", "beat-drop-3d": .snow
        case "glow-up", "flash-on": .coffee
        case "instant-print", "vertigo-3d": .meadow
        case "contact-sheet": .city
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
