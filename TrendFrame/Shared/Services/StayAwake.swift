import UIKit

/// Keeps the screen from locking by itself while a video is being made: locking sends the app to
/// the background, which stops the render and starts it over.
@MainActor
enum StayAwake {
    enum Reason { case generation, finish, camera }
    private static var reasons: Set<Reason> = []

    static func set(_ on: Bool, for reason: Reason) {
        if on { reasons.insert(reason) } else { reasons.remove(reason) }
        let awake = !reasons.isEmpty
        if UIApplication.shared.isIdleTimerDisabled != awake { UIApplication.shared.isIdleTimerDisabled = awake }
    }
}
