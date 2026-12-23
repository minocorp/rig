# Apple guidance for a macOS 26/27 menu bar utility app (as of 2026-12)

Method: HIG pages read via the developer.apple.com/tutorials/data/design/human-interface-guidelines/<page>.json endpoint (fetched through a summarizing tool, so wording is paraphrased; treat as "opened"). Items marked [SNIPPET] were seen only in search snippets. Dev forum / press items are not Apple guidance and are labelled so.

## 1. Menu bar extras (menu vs popover, content, hide, status, count)

### Takeaway
Apple says to show a menu, and use a popover only when a menu is too limited. Let people turn the extra on/off (settings, ideally also during setup), do not rely on it being visible, and offer the same functions elsewhere (Dock menu).

### Cited Findings
- HIG: clicking an extra should show a menu, not a popover; popover only if the functionality is too complex for a menu. — [HIG The menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)
- HIG: let people choose whether the extra appears, usually via a toggle in the app's settings window; consider offering that choice during setup. — same page
- HIG: don't rely on the extra being present; the system hides/shows extras and you can't predict where yours lands. The system may hide extras when space is short. — same page
- HIG: consider exposing the same functionality elsewhere, e.g. a Dock menu, since the extra can be hidden. — same page
- HIG: icons should be black plus clear so the system recolors them for light/dark/selected; SF Symbols suggested; menu bar is 24 pt high. — same page
- SwiftUI MenuBarExtra (macOS 13+): default style is a menu; `.menuBarExtraStyle(.window)` gives a popover-like window, which the docs pitch for complex/data-rich content. `isInserted` binding flips to false when the user removes the item; a menu-bar-only app set to LSUIElement is automatically terminated if the user removes the extra. — [MenuBarExtra docs](https://developer.apple.com/documentation/swiftui/menubarextra)
- Controls from apps can also be placed directly in the macOS 26 menu bar and Control Center. — [WWDC25 278](https://developer.apple.com/videos/play/wwdc2025/278/)

### Inferences
- Apple's HIG stance is "menu first". A dense multi-tool popover is allowed only under the "too complex" exception; it is not Apple's default.
- Twelve tools behind one icon needs the in-settings toggle and a Dock menu or equivalent fallback, because the icon can vanish.
- Danger: if the app is LSUIElement-only and the user removes the extra, the app auto-terminates (per docs) unless another scene keeps it alive.

### Gaps
- No Apple guidance on what content to put in an extra, how to show status in the icon (badge/changing glyph), or how many icons an app should have. The HIG page is silent on all three.

## 2. Settings windows

### Takeaway
HIG for macOS: toolbar with buttons switching panes, noncustomizable and always visible; fixed-size window with dimmed minimize/zoom; title follows the pane; reopen to last pane; Settings in App menu, Cmd-Comma; keep settings few with good defaults.

### Cited Findings
- Toolbar of pane-switching buttons, noncustomizable, always visible, active button indicated. Sidebar not mentioned on the page. — [HIG Settings](https://developer.apple.com/design/human-interface-guidelines/settings)
- Dim minimize and maximize buttons (window opens fast via Cmd-Comma; it fits the current pane). — same
- Window title = current pane's name; single-pane window uses "App Name Settings". — same
- Reopen to the most recently viewed pane. — same
- Open from "Settings" in the App menu; avoid settings buttons in the window toolbar; Cmd-Comma expected. — same
- Offer as few settings as possible; defaults should serve the most people; don't duplicate system-wide options (accessibility, scrolling, auth). — same
- Searching and immediate-apply vs Apply button: page says nothing. — same

### Inferences
- A sidebar-style settings window with a Settings search is not endorsed by this HIG page; it is also not prohibited. Sidebar+detail is common in Apple's own System Settings but the HIG Settings page describes toolbar panes (could be stale vs. macOS 26; I did not find a newer statement).
- With ~12 tools, "as few settings as possible" argues for per-tool settings living with each tool and sane defaults.

### Gaps
- Search in settings, immediate apply, number-of-panes limit: no Apple guidance found.

## 3. Onboarding

### Takeaway
Apple prefers learning by using the app; onboarding only if necessary, optional, skippable, short, interactive, after launch, and not re-shown after being skipped.

### Cited Findings
- Ideally people learn by using the app; onboard only if needed; it follows launch, not part of it. — [HIG Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- Prefer contextual tips near the relevant UI (TipKit) over one upfront flow. — same
- Flow should be "fast, fun, and optional"; teach only a little; no numeric length limit given. — same
- Make it interactive so people try things safely. — same
- Let people skip; if skipped on first launch don't show again; keep it findable later (Help/Settings); provide sensible defaults and postpone nonessential setup. — same
- Ask for permissions in onboarding only if the app cannot function without that data; otherwise ask at first use of the feature. — same

### Inferences
- A permission-checklist onboarding is justified for only the permissions the core function needs; the rest should be lazy per tool.

### Gaps
- No Apple step-count/time limit.

## 4. Permissions

### Takeaway
Ask at point of need, avoid launch-time requests unless essential, never ask for several at once without context. A custom pre-permission screen is allowed only for essential context, with one button labelled Continue/Next, not Allow.

### Cited Findings
- Request only when clearly needed, ideally when the feature is used; avoid launch-time requests unless required for the app to function. — [HIG Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- Custom pre-permission screen only if essential; exactly one button titled "Continue" or "Next" (not "Allow"); no Cancel/Close unless legally required; no incentives; don't mimic the system alert or point at Allow buttons. — same
- Purpose strings: brief, complete, specific sentence, active voice, say how and why. — same
- Denied requests: HIG page gives no guidance; mentions only that people can change choices in Settings > Privacy. — same
- Accessibility: `AXIsProcessTrustedWithOptions` with `kAXTrustedCheckOptionPrompt` prompts asynchronously and doesn't affect the return value; the docs' one stated use is calling at startup to warn the user. — [AXIsProcessTrustedWithOptions](https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions)
- Screen recording: users grant per app in System Settings > Privacy & Security > Screen & System Audio Recording; Apple's support page mentions no recurring reminder. — [Apple Support](https://support.apple.com/guide/mac-help/control-access-screen-system-audio-recording-mchld6aa7d23/mac)
- Sample code note: after granting Screen Recording the app must be restarted for capture to work. — [ScreenCaptureKit sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)
- NOT Apple guidance (press/forums) [SNIPPET]: macOS 15 introduced a recurring screen-recording re-approval, moved from weekly to monthly in beta 6, with fewer prompts in 15.1; reports say it applies to ScreenCaptureKit apps too and has no permanent opt-out. — [TidBITS](https://tidbits.com/2024/08/19/apple-reduces-excessive-sequoia-permission-requests-shifts-to-monthly), [MacRumors](https://www.macrumors.com/2024/08/15/macos-sequoia-screen-recording-app-permissions/). I could not verify behavior on macOS 26/27.

### Inferences
- Do not fire Accessibility and Screen Recording prompts together at launch; trigger each when the tool needing it is first used. Pre-permission button text must be "Continue" or "Next".
- Design for the screen-recording permission lapsing: detect and show an in-context recovery state.

### Gaps
- Apple guidance on denied-state UX, on Accessibility specifics beyond the API doc, and on the recurring prompt in macOS 26/27: not found in primary sources. SCContentSharingPicker is not covered by the page I opened.

## 5. Keyboard shortcuts

### Takeaway
Apple says to avoid Control as a modifier, prefer Command (+Shift), use Option sparingly, and don't hijack system-reserved combos. Apple has no HIG text on global hotkeys or user-customizable shortcuts for non-game apps.

### Cited Findings
- Command primary; Shift secondary; Option sparingly for power features; Control avoid (system uses it). Modifier order Control, Option, Shift, Command. — [HIG Keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards)
- Don't repurpose standard shortcuts; the page lists reserved ones (Cmd-Space, Ctrl-Space, Cmd-Tab, Opt-Cmd-Esc, Ctrl-F1..F7, Cmd-Q/W/comma, Shift-Cmd-3/4, restart/shutdown chords). — same
- Define custom shortcuts only for frequent app-specific commands. — same
- Extra caution with non-Command modifiers on non-US layouts: prefer them only with letter keys. — same
- Full keyboard access: avoid overriding system shortcuts. — [HIG Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- Customization and global shortcuts: HIG silent (customization mentioned only for game key bindings).
- NOT Apple HIG [SNIPPET, forum/press]: on macOS 15, RegisterEventHotKey with only Option or Option+Shift fails (-9868), reportedly intentional; reports conflict on any later fix. — [Apple Developer Forums thread](https://developer.apple.com/forums/thread/763878), [heise](https://heise.de/-9951286)

### Inferences
- Defaults for global hotkeys should include Command (or Command+another) and be user-rebindable; Option-only or Option+Shift-only defaults are risky on Sequoia+.
- Ctrl-based defaults conflict with Apple's "avoid Control" advice.

### Gaps
- support.apple.com shortcut list not opened; HIG reserved list used instead.

## 6. Feedback, alerts, undo, destructive actions, notifications, transient messages

### Takeaway
Prefer in-context status over alerts; alert only for uncommon, irreversible destructive actions; make common destructive actions undoable instead; notifications only for timely high-value info.

### Cited Findings
- Avoid informational-only alerts; avoid alerts for common undoable destructive actions; do alert for uncommon irreversible ones; avoid alerts at startup. — [HIG Alerts](https://developer.apple.com/design/human-interface-guidelines/alerts)
- Button titles: specific verbs, "Cancel" for cancel, avoid OK/Yes/No; don't make Cancel default; destructive style only when the user did not deliberately choose the destructive action; Esc/Cmd-. should cancel; up to three buttons. — same
- Feedback: show status near the item; alert only for critical, ideally actionable info; warn before unexpected irreversible loss; confirm mainly failures; explain why a command can't run; don't rely on one channel (color, text, sound). — [HIG Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback)
- Undo: names in menu ("Undo Typing"), show the result of undo, allow multiple undos, support Cmd-Z / Shift-Cmd-Z on Mac. Page does not address destructive confirmation. — [HIG Undo and redo](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo)
- Notifications: for timely high-value info; use an alert, not a notification, for errors; skip if the app is foreground; avoid repeats; don't include app name/icon; up to four actions; no extra macOS considerations. — [HIG Notifications](https://developer.apple.com/design/human-interface-guidelines/notifications)

### Inferences
- Uninstalling an app (rarely-done, hard to undo) fits "alert for uncommon destructive". Window snap or toggles should be silent and undoable, not confirmed.

### Gaps
- Transient floating messages (HUD/toast): Apple has no HIG guidance on them in the pages opened (feedback page says it doesn't address them).

## 7. Toggles vs buttons; color-only state

### Takeaway
Toggles for two opposing states; switch preferred on macOS for emphasized settings, checkboxes for lists; state must not depend on color alone.

### Cited Findings
- Toggle = choose between two opposing values; checkboxes for single on/off or multi-select; radio for exclusive; pop-up for more than ~5 options; keep switches/checkboxes in the window body, not toolbars/status bars. On macOS, prefer a switch for emphasized/group-controlling settings; don't replace existing checkboxes with switches. — [HIG Toggles](https://developer.apple.com/design/human-interface-guidelines/toggles)
- Toggle-style buttons: use an icon and change appearance by state; make state differences obvious (fill, shape, checkmark), don't rely solely on color; custom accent switch color needs enough contrast against off. — same
- Don't rely on color alone; add shapes/icons. — [HIG Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)

### Inferences
- A control surface (popover) with on/off tiles must show state with more than hue (icon variant, fill vs outline, text).

### Gaps
- No Apple guidance specific to "control center style" tile grids on Mac beyond Control widgets.

## 8. Accessibility and localization

### Takeaway
Label every key/custom element for VoiceOver, support keyboard-only use and Full Keyboard Access, meet WCAG AA contrast, honor Reduce Motion; use string catalogs.

### Cited Findings
- Alternative labels for all key elements, including custom ones; keep current; hide decorative images; group and order; inform VoiceOver of visible changes. — [HIG VoiceOver](https://developer.apple.com/design/human-interface-guidelines/voiceover)
- Keyboard-only operation; Full Keyboard Access; contrast minimums 4.5:1 (up to 17 pt), 3:1 for large/bold; Reduce Motion replacements; mac control size default 28x28 pt, minimum 20x20 pt. — [HIG Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- MenuBarExtra icon title is used by accessibility. — MenuBarExtra docs above
- String catalogs: one place to manage strings with plural and per-device variants, Xcode fills the catalog on build, comments for translators (from search result description only). [SNIPPET] — [Localizing and varying text with a string catalog](https://developer.apple.com/documentation/xcode/localizing-and-varying-text-with-a-string-catalog); related WWDC25 session 225 and WWDC23 10155 not opened.

### Gaps
- String catalog page and the sessions were not opened; details above are from search descriptions.

## 9. App Intents, Spotlight, Control Center controls on Mac

### Takeaway
macOS 26: App Intents actions run from Spotlight on Mac; controls exist on Mac in Control Center and menu bar. macOS 27 App Intents session adds ExecutionTargets and more but I found no macOS-27-specific controls changes.

### Cited Findings
- Spotlight on Mac can run an app's actions; menu-bar-menu actions are surfaced in Spotlight automatically. — [WWDC25 macOS guide](https://developer.apple.com/news/?id=uf3qdaoe)
- To appear in Spotlight an intent needs a parameter summary containing all required params without defaults, must not be hidden from Shortcuts, not widget-config-only, and be available on macOS. Background intent plus Opens Intent pair for foreground. — [WWDC25 260](https://developer.apple.com/videos/play/wwdc2025/260/)
- Controls: macOS 26 can host controls from macOS SDK/Catalyst/iOS-on-Mac apps in Control Center and the menu bar; same S/M/L sizes. — [WWDC25 278](https://developer.apple.com/videos/play/wwdc2025/278/)
- Control requirements: widget extension with Include Control, `ControlWidget` with `StaticControlConfiguration` or `AppIntentControlConfiguration`, `ControlWidgetButton`/`ControlWidgetToggle`, intents shared by app and extension, `SetValueIntent` for toggles, `perform()` must finish and persist state. (This doc page does not mention macOS.) — [Creating controls](https://developer.apple.com/documentation/widgetkit/creating-controls-to-perform-actions-across-the-system)
- macOS 27 (WWDC26): `ExecutionTargets` pick which process runs an intent; EntityCollection, RelevantEntities, LongRunningIntent etc. Session does not mention macOS 27 specifically, menu bar apps or controls. — [WWDC26 345](https://developer.apple.com/videos/play/wwdc2026/345/)
- WWDC26 macOS guide: App Intents Testing framework, View Annotations API; Control Center mention is only NowPlaying. — [WWDC26 macOS guide](https://developer.apple.com/wwdc26/guides/macos/)
- Search snippet: HIG says App Shortcuts (AppShortcutsProvider) aren't supported on macOS while App Intents actions are. [SNIPPET; HIG page body did not load] — https://developer.apple.com/design/human-interface-guidelines/app-shortcuts

### Gaps
- No Apple text found on macOS 27 control changes; "quick keys" not in the transcript.

## 10. Liquid Glass

### Takeaway
Use it for the functional/navigation layer (toolbars, sidebars, transient controls), never for content; don't overuse in custom controls; HIG gives no macOS-specific Liquid Glass rule.

### Cited Findings
- Use for controls and navigation floating above content; most important functional elements of a custom app; clear variant only over rich media with ~35% dimming if bright. — [HIG Materials](https://developer.apple.com/design/human-interface-guidelines/materials)
- Don't use in the content layer; don't overuse in custom controls; regular variant for text-heavy components like popovers and alerts. — same
- API: `glassEffect(_:in:)`, `Glass.regular`/`.clear`. Related sessions WWDC25 219, 356. — same
- Page has no macOS-specific Liquid Glass guidance (macOS section covers NSVisualEffectView). The liquid-glass.json path returned 404; the materials page was used.

### Gaps
- Tinting/stacking guidance not on the page.
