# macOS 26 and 27 baseline for a menu bar utility suite (as of 2026-12-15)

Nothing here is edited or written to disk. "UNVERIFIED" means I could not fetch a source for it. The Apple developer release-note pages are JavaScript-rendered, so I read them through the developer.apple.com `tutorials/data/documentation/macos-release-notes/macos-27-release-notes.json` and `macos-26-release-notes.json` endpoints. I searched both for the keywords below. The 26 notes appear to cover beta-era items only.

## (a) Names, dates, hardware

- **macOS 27 "Golden Gate"** was announced at WWDC on 2026-06-08 and released on 2026-09-14.
  - Sources: MacRumors, Jun 8 2026; MacRumors roundup (https://www.macrumors.com/roundup/macos-27/).
  - The updates were 27.0.1, 27.2 (Oct 26), 27.2.1 (Nov 9) and 27.3 (Dec 14).
  - Apple's latest-version table (https://support.apple.com/en-us/109033, published Dec 14 2026) lists "macOS 27 Golden Gate | 27.3".
  - Apple's "What's new in the updates for macOS 27" (https://support.apple.com/en-us/127257) has no 27.1 or 27.4 section. 27.4 beta notes are UNVERIFIED.
- **Intel is dropped in 27.** MacRumors, Sep 14 2026: "The update requires a Mac with an Apple silicon chip, and it is not available on Intel Macs."
  - The supported list at https://support.apple.com/en-us/127255 starts at the M1 and MacBook Neo.
  - Rosetta is not auto-installed. Release notes: "If Rosetta was previously installed, it is not automatically restored after upgrading to macOS 27.0."
  - The same notes: "All Intel-based software will no longer be compatible with macOS 28.0, excluding legacy games."
  - Siri AI needs M3 or later and 12 GB RAM (MacRumors roundup).
- **macOS Tahoe 26** went to general availability on 2025-09-15 (Wikipedia, https://en.wikipedia.org/wiki/MacOS_Tahoe; no Apple primary fetched). The latest is 26.7.4 per Apple's table above.
  - MacRumors' Tahoe roundup says it "drops support for the 2018 and 2019 MacBook Pro". That page is internally inconsistent, so treat this as secondary.
  - Wikipedia says Tahoe is the last major release for Intel Macs. No Apple primary was fetched for that.
- Your target is 26.0 and later on Apple Silicon. The Apple Silicon requirement is therefore now the OS floor on 27, and 26 is the last release to run on Intel.

## (b) User-facing system features

**Window management and tiling**
- Native tiling is unchanged in 27. It is still halves, quarters and full screen, and there are no thirds, custom grids or saved layouts. Source: Let's Suite (a competitor that sells tilers, so promotional), 25 Aug 2026, updated Dec 14 (https://www.lets-suite.com/blog/macos-27-window-management).
- 27 adds "Window > Move & Resize" and "Window > Full Screen Tile" for panels (Apple 27 release notes).
- 27 adds `NSApplication.presentationOptions .disableScreenCornerInteractions` to disable Hot Corners (Apple 27 release notes).
- Apple claims "window positioning is more stable when using external displays" (MacRumors, Jul 14 2026, https://www.macrumors.com/guide/macos-golden-gate-10-features/).
- Users report tiling and Mission Control bugs in 27. Evidence is anecdotal: a MacRumors forum thread and Let's Suite.
- Stage Manager has no listed changes (Let's Suite).
- Look and feel in 27: a Liquid Glass slider ("from ultra-clear to fully tinted"), uniform window corner radius, and inactive windows dimmed (Apple 127257; MacRumors forum wiki).

**Menu bar and Control Center**
- Tahoe 26 made the menu bar transparent and added controls in the menu bar. Apple Newsroom, Jun 9 2025 (https://www.apple.com/newsroom/2025/06/macos-tahoe-26-makes-the-mac-more-capable-productive-and-intelligent-than-ever/): "The menu bar is now completely transparent, making the display feel even larger."
- The same page says "more ways to customize what controls appear in Control Center and the menu bar."
- 27 changes, per the MacRumors forum wiki (community-edited, edit date Oct 12 2026): a new battery icon, an Ethernet item, a "new option to hide menu bar icons", and "New option to turn off Control Gallery's suggestions."
- In 27, menu item symbol images are hidden by default (Apple 27 release notes, NSMenu/SwiftUI).
- 27.3 puts Live Activities in the menu bar (MacRumors, Dec 14; Apple 127257): "show real-time updates from Now Playing, FaceTime, AirDrop, and Timers".
- 27 adds a system overflow arrow when the bar is full, and the user cannot choose which icons collapse (publicspace.net, a competitor's blog).

**Spotlight**
- Tahoe 26 added clipboard history, hundreds of actions, Quick Keys, and App Intents integration. Sources: Apple Newsroom, Jun 9 2025; MacRumors, Jun 9 2025.
- MacRumors quote: "users can view previously copied content—including both text and images".
- Apple: "Spotlight introduces quick keys, which are short strings of characters".
- Spotlight can also trigger the frontmost app's menu bar items (9to5Mac, Jun 10 2025).
- Launchpad is removed and replaced by an Apps view in Spotlight, with no folders (Wikipedia, https://en.wikipedia.org/wiki/MacOS_Tahoe: "Launchpad has been removed in favor of Apps"). I found no Apple primary for this.
- 27 turns Spotlight into "Search or Ask" with Siri AI, and Apple says it rebuilt the index (MacRumors, Jun 8 and Jul 14 2026). 27.2 adds "Excluded Apps" (Apple 127257).

**Screenshots and recording**
- 27 adds Visual Intelligence on Cmd-Shift-Space (MacRumors, Sep 14 2026). Cmd-Shift-6 also opens it.
- Screen recording can capture system audio, per the MacRumors forum wiki. This is not verified against an Apple primary.

**Audio**
- 27 adds "Independent alarm volume" and "Support for AirPods EQ" (MacRumors forum wiki).
- I found no native per-app volume in 26 or 27. Sources are vendor blogs, so this is weak.
- 27.2 "overhauls the brightness and volume sliders" (MacRumors, Oct 26).

**Displays**
- 27 adds HDR at scaled resolutions on third-party displays, but not on every Mac. 9to5Mac, Oct 5 2026 (https://9to5mac.com/2026/10/05/macos-27-just-fixed-the-most-annoying-problem-for-third-party-hdr-displays/): "you can have both a scaled resolution selected and HDR enabled simultaneously". The article has affiliate links and was tested on one setup.
- The MacRumors forum wiki also lists ultrawide support and 5K mirroring.

**Power and battery**
- Charge Limit is native on Apple Silicon from macOS 26.4. Apple Support, published Apr 6 2026 (https://support.apple.com/en-us/102338): "Requires macOS Tahoe 26.4 or later and a Mac with Apple silicon." The setting range is 80% to 100%.
- Low Power Mode scheduling: only secondary sources, so UNVERIFIED.

**Privacy**
- 27.3 adds "stronger Full Disk Access warnings and an option to give apps access to specific folders" (MacRumors, Dec 14).
- Tahoe 26.4 added Terminal paste protection (mjtsai.com, Apr 3 2026, https://mjtsai.com/blog/2026/04/03/macos-26-4-paste-protection/).

**Not found in any fetched source**
- Keyboard and input-source changes beyond layouts.
- A native clipboard-history setting beyond Spotlight.

## (c) Removed or significantly changed

- **27:**
  - Intel Macs, and Boot Camp (Wikipedia, https://en.wikipedia.org/wiki/MacOS_Golden_Gate; MacRumors forum wiki).
  - AFP and Time Capsule backup (same sources).
  - AirPort Utility is excluded from clean installs (Apple 27 release notes).
  - The `DVDPlayback` framework is removed from the SDK (Apple 27 release notes).
  - Encrypted HFS+ is deprecated (Apple 27 release notes).
  - Apps can no longer read the TCC database directly (Apple 27 release notes, TCC): "Apps can no longer access the local TCC database directly."
  - Menu icons are hidden by default.
  - `CGWindowListCreateImage` now returns a gray image for the desktop picture (see (d)).
  - The menu bar is rendered as one window (see (d)).
- **26:**
  - Launchpad is removed, the menu bar is transparent, and Control Center is redesigned (Wikipedia, Tahoe).
  - The AGL framework is removed from the SDK (Apple 26 release notes).
  - Intel Macs remain supported on 26 but 26 is the last Intel release (Wikipedia, Tahoe).

## (d) Developer-facing changes

- **Menu bar managers (27).** publicspace.net (Dec 2026, a competitor blog): "Golden Gate renders the entire menu bar as a single window."
  - Bartender 6 does not work. Bartender 7.3 works.
  - Ice is broken. Thaw 3 (macOS 27 only) works and needs a new "Menu Bar Layout Access" permission, plus Accessibility.
  - Barbee and Glow are broken. Hidden Bar 1.13 direct download works, but its App Store build cannot hide icons.
  - Thaw 2 covers macOS 26 (https://github.com/thaw-app/Thaw/blob/development/docs/VERSIONS.md, vendor doc). Ice also has an open "Loading menu bar items" issue on 26 (NotchDesk, via search snippet, not fetched).
  - No NSStatusItem API change is documented. The findings are behavioral and came from competitors.
- **Screen capture (27).** Apple Developer Forums thread 847998 (Sep to Nov 2026), quoting Apple DTS: "the same `CGWindowListCreateImage` call returned the desktop picture through macOS 26 and returns a gray image on macOS 27."
  - Another DTS reply: "I also can't offer a way to capture with ScreenCaptureKit without the alert."
  - Feedback FB25105074 and FB25105277 are filed, and Apple gave no fix timeline.
  - The Screen Recording monthly re-prompt on 26 and 27: UNVERIFIED. Only macworld.info (Sep 17 2026) claims it, citing Sequoia, with no Apple source.
- **Pasteboard.** Apple shipped `NSPasteboard.accessBehavior` and the `detect` methods in 15.4. mjtsai.com, updated through Dec 2026 (https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/):
  - On Tahoe the prompt was "absent unless enabled via defaults."
  - On 27.2 beta 2, the `EnablePasteboardPrivacyDeveloperPreview` toggle "no longer offers any functionality."
  - As of Dec 2026 the code is still present behind an incomplete feature flag.
  - The default on 27.x is therefore unclear. One GitHub issue (johnny4young/gancho #399) asks the same question. Test on 27.3 before relying on it.
- **Accessibility, ScreenCaptureKit consent, CGVirtualDisplay, SMAppService, CGEventTap/Input Monitoring, Carbon hotkeys.** I found no changes in the 26 or 27 release notes (keyword search). The 26 notes only cover the betas. Treat these as UNVERIFIED and test them.
- **Core Audio taps, WidgetKit Control widgets on macOS, App Intents in Spotlight.**
  - Apple's feature sheet says the Controls API is coming to macOS (search snippet only; the PDF could not be parsed). The `ControlWidget` doc page returned 404 for me.
  - Spotlight App Intents: WWDC25 session 260 (https://developer.apple.com/videos/play/wwdc2025/260/, URL only, content not read). MacRumors, Jun 9 2025: "allowing developers to integrate their apps with Spotlight using the App Intents API."
  - 27 App Intents adds a 10 MB cumulative limit per `AppEntity`, and the `calendar.deleteEvents` schema is renamed (Apple 27 release notes).
  - Core Audio taps availability: UNVERIFIED (the doc fetch returned only the title).
- **Rosetta.** Test with the `nox86exec=1` boot-arg (Apple 26 release notes).
- **Other 27 API notes.**
  - `launchd` rejects plists carrying the quarantine attribute.
  - The "Files & Folders" pane cannot grant access to other teams' containers for processes without a bundle ID.
  - Accessory Access works inside App Sandbox.

## Suite-specific implications

- Drop Intel and Rosetta paths. Since 26 is the last Intel release, an arm64-only build is fine.
- Audit anything using `CGWindowListCreateImage` for wallpaper or window pixels.
- Retest menu bar item discovery on 27.3.
- Re-verify clipboard monitoring, the paste prompt and hotkey/tap permissions on a clean 27.3 account.
- Native Charge Limit (26.4+), Spotlight clipboard history, and the Spotlight Apps view overlap with common utility features.

## Sources
- https://support.apple.com/en-us/109033
- https://support.apple.com/en-us/127255
- https://support.apple.com/en-us/127257
- https://support.apple.com/en-us/122868 (only the broad Tahoe Spotlight and menu bar quotes were usable)
- https://support.apple.com/en-us/102338
- https://developer.apple.com/tutorials/data/documentation/macos-release-notes/macos-27-release-notes.json
- https://developer.apple.com/tutorials/data/documentation/macos-release-notes/macos-26-release-notes.json
- https://developer.apple.com/forums/thread/847998
- https://www.apple.com/newsroom/2025/06/macos-tahoe-26-makes-the-mac-more-capable-productive-and-intelligent-than-ever/
- https://www.macrumors.com/roundup/macos-27/
- https://www.macrumors.com/2026/06/08/apple-announces-macos-golden-gate/
- https://www.macrumors.com/2026/09/14/apple-releases-macos-golden-gate/
- https://www.macrumors.com/2026/10/26/apple-releases-macos-golden-gate-27-2/
- https://www.macrumors.com/2026/12/14/apple-releases-macos-27-3/
- https://www.macrumors.com/guide/macos-golden-gate-10-features/
- https://www.macrumors.com/2025/06/09/apple-supercharges-spotlight-in-macos-tahoe-with-quick-keys-and-more/
- https://forums.macrumors.com/threads/macos-27-all-the-little-things.2483520/
- https://9to5mac.com/2025/06/10/macos-26-spotlight-gets-actions-clipboard-manager-custom-shortcuts/
- https://9to5mac.com/2026/10/05/macos-27-just-fixed-the-most-annoying-problem-for-third-party-hdr-displays/
- https://mjtsai.com/blog/2026/04/03/macos-26-4-paste-protection/
- https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/
- https://www.publicspace.net/blog/macos-27-menu-bar/
- https://github.com/thaw-app/Thaw/blob/development/docs/VERSIONS.md
- https://www.lets-suite.com/blog/macos-27-window-management
- https://www.macworld.info/article/macos-27-apps-keep-asking-permissions/
- https://github.com/johnny4young/gancho/issues/399
- https://en.wikipedia.org/wiki/MacOS_Tahoe
- https://en.wikipedia.org/wiki/MacOS_Golden_Gate

The task's other sections (native or not per feature, competitors, and gaps in the suite's feature list) were not done. No feature list was supplied, and the (a) to (d) layout replaces the per-feature format.