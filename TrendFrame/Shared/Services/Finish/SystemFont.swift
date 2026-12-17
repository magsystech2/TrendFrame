import CoreGraphics
import CoreText
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The system faces the text presets use (SF Pro, SF Pro Expanded, SF Pro Rounded and New
/// York), as Core Text fonts.
///
/// The only place the finish touches a platform font type: UIKit on iOS, AppKit in the macOS
/// test program. Both build the font the same way and hand back the toll-free bridged
/// `CTFont`, so `TextLayout` and the renderers are plain Core Text everywhere.
enum SystemFont {
    static func ctFont(design: FontDesign, weight: FontWeight, width: FontWidth, size: CGFloat) -> CTFont {
        #if canImport(UIKit)
        let systemWeight: UIFont.Weight = switch weight {
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
        let systemDesign: UIFontDescriptor.SystemDesign? = switch design {
        case .standard: nil
        case .rounded: .rounded
        case .serif: .serif
        }
        var font = UIFont.systemFont(ofSize: size, weight: systemWeight, width: width == .expanded ? .expanded : .standard)
        // Rounded and New York are the same system font with another design; the weight carries over.
        if let systemDesign, let descriptor = font.fontDescriptor.withDesign(systemDesign) {
            font = UIFont(descriptor: descriptor, size: size)
        }
        return font as CTFont
        #else
        let systemWeight: NSFont.Weight = switch weight {
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
        let systemDesign: NSFontDescriptor.SystemDesign? = switch design {
        case .standard: nil
        case .rounded: .rounded
        case .serif: .serif
        }
        var font = NSFont.systemFont(ofSize: size, weight: systemWeight, width: width == .expanded ? .expanded : .standard)
        if let systemDesign, let descriptor = font.fontDescriptor.withDesign(systemDesign),
           let designed = NSFont(descriptor: descriptor, size: size) {
            font = designed
        }
        return font as CTFont
        #endif
    }
}
