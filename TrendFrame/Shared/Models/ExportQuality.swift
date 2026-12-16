import CoreGraphics

/// Output resolution. Always 9:16 vertical.
enum ExportQuality: String, CaseIterable, Identifiable, Sendable {
    case fullHD
    case uhd4K

    var id: String { rawValue }

    var pixelSize: CGSize {
        switch self {
        case .fullHD: CGSize(width: 1080, height: 1920)
        case .uhd4K: CGSize(width: 2160, height: 3840)
        }
    }

    var label: String {
        switch self {
        case .fullHD: "1080p"
        case .uhd4K: "4K"
        }
    }

    var requiresPro: Bool { self == .uhd4K }
}
