import ApplicationServices

// Additions to the OS boundary clients needed by the window modules (WindowManager,
// WindowSwitcher). Kept in a separate file so the module ports merge independently.

public extension AXSession {
    /// The element of `app` under `point` (AX screen coordinates, top-left origin), wrapped
    /// with the session's messaging timeout. Honours the session deadline like every read.
    func hitTestElement(in app: AXRef, at point: CGPoint) -> AXRead<AXRef> {
        guard !isPastDeadline else { return .failed(.cannotComplete) }
        guard point.x.isFinite, point.y.isFinite else { return .failed(.illegalArgument) }
        var hit: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(app.element, Float(point.x), Float(point.y), &hit)
        guard error == .success else { return .failed(error) }
        guard let hit else { return .failed(.noValue) }
        return .value(wrap(hit))
    }
}
