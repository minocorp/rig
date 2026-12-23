import Foundation

public extension LocalizedStringResource {
    /// Text that is not ours to translate: a file, app or display name, or an error that
    /// already comes from the system in the user's language.
    static func verbatim(_ text: String) -> LocalizedStringResource {
        // An argument, not the key, so a file named like one of Rig's words is not translated.
        "\(text)"
    }
}
