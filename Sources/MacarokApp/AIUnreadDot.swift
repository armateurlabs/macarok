import MacarokAI
import SwiftUI

/// Orange for an unread reply, red when a routine failed.
struct AIUnreadDot: View {
    let state: AIThreadUnreadState
    var diameter: CGFloat = 7

    var body: some View {
        Circle()
            .fill(state == .failed ? Color.red : Color.orange)
            .frame(width: diameter, height: diameter)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
