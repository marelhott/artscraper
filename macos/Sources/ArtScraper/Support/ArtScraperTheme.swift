import AppKit
import SwiftUI

/// Semantic AppKit colours keep the entire desktop app consistent in Aqua,
/// including sheets and settings windows that sit outside the SwiftUI detail.
enum ArtScraperTheme {
    static let sidebarBackground = Color(nsColor: .windowBackgroundColor)
    static let fieldBackground = Color(nsColor: .textBackgroundColor)
    static let raisedBackground = Color(nsColor: .controlBackgroundColor)
    static let separator = Color(nsColor: .separatorColor)
    static let cardBorder = Color(nsColor: .separatorColor).opacity(0.72)
    static let activityBackground = Color(nsColor: .underPageBackgroundColor)
}
