import Foundation
import ActivityKit
import PulseKit

/// Da Barre no longer runs its own Live Activity: iOS already puts the app in the Dynamic Island
/// and on the Lock Screen (with artwork and working controls) from the Now Playing info. This only
/// ends any that an older build left behind.
@MainActor
final class LiveActivityController {
    func endAll() {
        for a in Activity<NowPlayingActivityAttributes>.activities {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
