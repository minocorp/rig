import AppKit

/// Speaks messages that only appear on screen for a moment, so VoiceOver users get them too.
@MainActor
enum Announcer {
    static func announce(_ parts: [String?], priority: NSAccessibilityPriorityLevel = .medium) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let text = parts.compactMap { $0 }.joined(separator: ", ")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: priority.rawValue
        ])
    }
}
