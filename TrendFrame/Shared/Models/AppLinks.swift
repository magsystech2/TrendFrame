import Foundation

/// The web pages the app links to, in one place.
///
/// Apple requires a working privacy link: publish that page before submitting. `terms` points at Apple's standard license agreement, which is allowed when an app has no
/// terms of its own; swap it if you write your own.
enum AppLinks {
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacy = URL(string: "https://magsystech.com/trendframe/privacy")!
}
