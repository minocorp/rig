# Comparable macOS utility apps: UX structure, shortcut defaults, and user evidence (as of 2026-12-23)

Method note: GitHub claims were read through the GitHub API or raw files (source code, issue counts, dates). Doc pages were fetched through a summarising fetcher, so wording was filtered by a small model. Items marked "(snippet only)" came from a search result summary and were not opened as a page. User evidence from GitHub issues is biased toward people who file bugs and toward technical users. Press and blog coverage is biased toward launch-time impressions. No r/macapps thread could be opened, so nothing below counts Reddit sentiment.

## 1. What opens from the menu bar, search, Settings layout, first run, defaults on/off, preassigned shortcuts

### Takeaway
Utilities that are used constantly (Rectangle, Magnet, AltTab, Moom, Raycast) mostly ship with a global hotkey or no defaults and keep the menu bar for secondary actions. Single-purpose menu bar apps (Maccy, Amphetamine, One Switch, CleanShot) open a menu or popup. Raycast, PowerToys and AltTab add a search field inside Settings. Shortcut defaults differ widely: some ship none (Moom, Raycast window commands), some ask at first run (Rectangle), and some preassign (Magnet, AltTab, Maccy).

### Cited Findings
- Rectangle first run: a Welcome window says "Please select your default shortcuts and behavior" and offers two buttons, "Recommended" and "Spectacle". The Spectacle option carries the warning that its shortcuts "are more likely to conflict". Choosing Spectacle also turns on cycling of 1/2, 2/3, 1/3 on repeated presses. In code, "Recommended" sets `alternateDefaultShortcuts` and `subsequentExecutionMode = .acrossMonitor`. Closing the dialog also selects Recommended. — [WelcomeView.swift](https://github.com/rxhanson/Rectangle/blob/main/Rectangle/WelcomeWindow/WelcomeView.swift) (read via GitHub API)
- Rectangle "Recommended" defaults use Ctrl+Opt: halves on arrows, corners on U/I/J/K, maximize on Return, center on C, first/center/last third on D/F/G, two-thirds on E and T, restore on Ctrl+Opt+Delete, next/previous display on Ctrl+Opt+Cmd+arrows. The Spectacle set uses Cmd+Opt arrows and Cmd+Opt+F. In source, sixths have no default shortcut: the `alternateDefault` and `spectacleDefault` switches return nil for them. — [WindowAction.swift](https://github.com/rxhanson/Rectangle/blob/main/Rectangle/WindowAction/WindowAction.swift) (read via GitHub API)
- Rectangle README: shortcuts are described as self-explanatory and the page lists none. Rectangle Pro "is entirely built on top of Rectangle". — [README](https://github.com/rxhanson/Rectangle)
- Rectangle Pro product page: 10-day free trial, 16 throw sizes and positions, custom repeat behaviour per shortcut, configurable snap panel and menu bar menu (a shortcut or a click context menu). The page mentions a "hookshot selector" image but gives no text on how it works. No sixths or thirds mention. — [rectangleapp.com/pro](https://rectangleapp.com/pro)
- Moom: neither keyboard mode is active after install and no default hotkeys exist. The user must enter "Control active window via hot key" for the pop-up controller and "Access custom actions via hot key" for the pop-up menu. — [Moom keyboard help](https://manytricks.com/moom/help/keyboard.html)
- Moom's palette opens on hover over the green window button by default (movable to red or yellow). Cmd-hover swaps between Moom's and Apple's green-button menu. — [Moom palette help](https://manytricks.com/moom/help/palette.html) (snippet only)
- Magnet: default shortcuts are Ctrl+Opt with arrows (halves), Ctrl+Opt+Return (maximize), Ctrl+Opt+C (center), thirds on Ctrl+Opt+D/F/G, next/previous display on Ctrl+Opt+Cmd+arrows. Customisable and disableable. — [Apple App Store feature story](https://apps.apple.com/gb/story/id1467789819) and [The Sweet Setup review](https://thesweetsetup.com/magnet-snaps-windows-to-where-you-need-them/) (both snippet only)
- Magnet's own site documents drag-to-snap (corner gives a quarter, side gives a half, top gives maximize, bottom edge gives thirds). It lists no shortcuts and does not mention sixths. — [magnet.crowdcafe.com](https://magnet.crowdcafe.com/)
- Raycast: the default hotkey on macOS is Opt+Space, and Cmd+Space can be assigned to replace Spotlight. Settings has tabs: Account, General, Launcher, Shortcuts (overview of all hotkeys and aliases), Keyboard, Advanced, AI, Applications, Extensions, About. Cmd+F inside Settings searches settings, commands and extensions. — [Raycast settings manual](https://manual.raycast.com/settings.md)
- Raycast window management: the manual says to "Assign a Hotkey" to the commands you use. It lists no defaults. It offers Presets that apply hotkeys from other window managers. — [Raycast window management manual](https://manual.raycast.com/window-management)
- Maccy: opens on Shift+Cmd+C or a click on the menu bar icon. It is a popup with search. Pasting automatically needs Accessibility permission and the "Paste automatically" preference. Option-click on the icon disables recording. There is no first-run walkthrough. — [Maccy README](https://github.com/p0deje/Maccy)
- AltTab 11 (Pro tier introduced 2026-05-21): the website lists switching windows (including minimized, hidden, other Spaces) and previews as free. Search and extra styles are Pro. — [alt-tab.app](https://alt-tab.app/), [v11.0.0 release](https://github.com/lwouis/alt-tab-macos/releases/tag/v11.0.0)
- AltTab defaults in source: hold Opt, press Tab for shortcut 1. Shortcut 2 uses the key above Tab, taken from the current input source via a key-code lookup. While the switcher is active: Return focuses, W closes the window, M minimizes or deminimizes, Q quits the app, H hides or shows the app, S starts search. — [Preferences.swift](https://github.com/lwouis/alt-tab-macos/blob/master/src/preferences/Preferences.swift) (read via GitHub API)
- AltTab localisation strings show an "Override System Protections" option and a "Conflicting shortcut" warning. They also say macOS reserves Cmd+Opt+Esc, Cmd+Opt+Shift+Esc and Cmd+Opt+Shift+Ctrl+Esc for Force Quit, so AltTab cannot use them. — [en Localizable.strings](https://github.com/lwouis/alt-tab-macos/blob/master/resources/l10n/en.lproj/Localizable.strings) (read via GitHub API)
- Ice: lists hide and show sections, an "Ice Bar" below the menu bar, menu bar item search, appearance options, and hotkeys for toggling sections and search. The README gives no default key combinations. It says "currently in active development". — [Ice README](https://github.com/jordanbaird/Ice)
- Supercharge (v-current): $20 one-time, requires macOS 27, features are "each off until you want it" (opt-in), and the menu is configurable via a "Shown menu items" setting. Permissions: a "System & App Protection Override", Full Disk Access for some features, Apple Intelligence for AI naming. The trial gives 12-hourly reminders. — [sindresorhus.com/supercharge](https://sindresorhus.com/supercharge) (page truncated at 100k of 108k characters)
- One Switch: a menu bar dropdown of toggles that the user can customise through a Customize button, with per-toggle shortcuts. It is not on the Mac App Store because of sandboxing. — [Setapp](https://setapp.com/how-to/one-switch-smart-menu-bar-controller), [Cult of Mac](https://www.cultofmac.com/682923/oneswitch-gives-you-one-single-toggle-to-control-everything-useful-on-your-mac) (snippet only)
- Amphetamine: stays in the menu bar until Control-click or Cmd+I. Offers timed sessions, triggers (display, USB, app running). — [App Store listing](https://apps.apple.com/gb/app/amphetamine/id937984704) (snippet only)
- CleanShot X: on first launch it asks whether to become the default screenshot tool and then directs the user to disable the macOS screenshot shortcuts. The menu bar menu offers capture modes, and Settings has a Shortcuts tab with a button to use system default shortcuts. — [Podfeet review](https://www.podfeet.com/blog/2022/04/cleanshot-x/), [Setapp how-to](https://setapp.com/how-to/no-clutter-screen-capturing-for-mac) (snippets only)
- Stats (exelban): modules include CPU, GPU, memory, disk, network, battery, sensors, Bluetooth, clock. The README says to turn off heavy modules (Sensors, Bluetooth are "the most inefficient"). On macOS 26 the app must be allowed under System Settings, Menu Bar. — [Stats README](https://github.com/exelban/stats)
- Pearcleaner: needs Full Disk Access and a privileged helper, supports drag-and-drop. The README says the project is "on hold". — [Pearcleaner README](https://github.com/alienator88/Pearcleaner)
- BetterTouchTool: Window Snapping is a settings area that must be enabled. The app prompts for Accessibility on first start. Whether snapping shortcuts are preassigned was not found. — [BTT docs](https://docs.folivora.ai/docs/window-snapping/overview/) (snippet only)

### Inferences
- Rectangle's first-run choice is the one concrete "ask, with a recommended default" pattern in this set. It writes the choice into settings rather than leaving the user to configure each shortcut.
- No app in the set preassigns sixths shortcuts, which suggests sixths are treated as an opt-in, user-configured layer on top of a small default set.

### Gaps
- No Ice, Paste, SoundSource, iStat Menus or Amphetamine settings layout was verified from an opened page.
- BetterTouchTool's out-of-box shortcut state was not confirmed.
- Rectangle's menu bar menu contents were not read from source.

## 2. Default global shortcuts, modifier families, and conflicts

### Takeaway
Ctrl+Opt (with arrows or letters) is the dominant default family for window managers (Rectangle "Recommended", Magnet). Rectangle itself states that the alternative Cmd+Opt family conflicts more. The most documented real conflicts are with macOS itself: Sequoia's Option-only shortcut restriction and Secure Keyboard Entry, and Sequoia built-in tiling. No source was found for IME (Korean, Japanese) or VoiceOver conflicts with Rectangle or Magnet.

### Cited Findings
- Rectangle's in-app warning: Spectacle shortcuts "are more likely to conflict with other shortcuts". — [WelcomeView.swift](https://github.com/rxhanson/Rectangle/blob/main/Rectangle/WelcomeWindow/WelcomeView.swift)
- Rectangle handles per-app conflicts with "Ignore app" (unregisters shortcuts while that app is frontmost). The README advises changing the shortcut to test for conflicts. — [README](https://github.com/rxhanson/Rectangle)
- Rectangle issue #1592 "Shortcuts with option stop working" (opened 2025-04-14, 16 comments, 1 reaction, closed). The reporter traced it to Sequoia's Secure Keyboard Entry, triggered intermittently by a password manager. A commenter reported the fix was adding Rectangle to Input Monitoring. The maintainer declined to point users to Input Monitoring, saying earlier experience with combining it with Accessibility caused other breakage. He called the behaviour a macOS issue. — [issue 1592](https://github.com/rxhanson/Rectangle/issues/1592)
- Rectangle issue #1692 "Snapping Stopped working suddenly" (2026-01-14, 25 comments, 13 reactions, closed) on macOS 26.2. The maintainer suggested `systemWideMouseDown` defaults values 1 or 2, then refreshing Accessibility permission. A commenter said that refreshing Accessibility fixed it after a 26.2 beta. — [issue 1692](https://github.com/rxhanson/Rectangle/issues/1692)
- AltTab: 11.x ships a "Conflicting shortcut" and "Shortcut already assigned to" warning. It reserves Force Quit combinations. The second default shortcut is derived from the input source's key above Tab. — [Localizable.strings](https://github.com/lwouis/alt-tab-macos/blob/master/resources/l10n/en.lproj/Localizable.strings), [Preferences.swift](https://github.com/lwouis/alt-tab-macos/blob/master/src/preferences/Preferences.swift)
- AltTab issue #5627 (2026-05-16): a memory leak in `refreshShortcutRows()` of roughly 55 KB per input source change, reported as 1.8 GB after 3 days. Closed with the Pro release. This is evidence that input source switching is a live code path in a switcher. — [issue 5627](https://github.com/lwouis/alt-tab-macos/issues/5627)
- PowerToys Run Alt+Space conflict: issue #3650 (2020-05-24, 94 comments, 57 thumbs-up, closed 2021-01-09). Pressing the hotkey did nothing for users. — [issue 3650](https://github.com/microsoft/PowerToys/issues/3650)
- Raycast docs say Siri "hold Cmd Space" or "hold Opt Space" can delay Raycast's toggle if it shares the hotkey. — [Raycast hotkey page via search summary](https://manual.raycast.com/hotkey) (snippet only; the direct URL returned 404 when fetched)
- Apple threads and forums report Sequoia's built-in tiling (Ctrl plus Fn/Globe with arrows) overlapping text-navigation shortcuts. — [Apple Discussions](https://discussions.apple.com/thread/255886122) (snippet only)

### Inferences
- Both major window managers settled on Ctrl+Opt because the family is rarely used by system or app shortcuts, but Sequoia's Option-modifier restriction means any family containing Opt can fail silently when another app enables Secure Keyboard Entry.
- AltTab's second shortcut, derived from the current input source, shows that input-source-dependent key mapping is a known design risk.

### Gaps
- No evidence found of a Rectangle, Magnet or Raycast conflict specific to Korean or Japanese input switching. GitHub searches for "Korean", "Japanese" and "input source" in Rectangle returned only translation issues, a Chrome slowness issue (#912), and a sound-device issue (#1228). The Korean IME evidence found concerns other apps (Claude Code, Adobe) and is not about macOS window managers.
- No VoiceOver-key (Ctrl+Opt) conflict report found. A search of Rectangle issues for "VoiceOver" returned zero results. Note that VoiceOver's modifier is Ctrl+Opt by default, which is an inference from Apple's documented behaviour and not from a source I opened.
- No app that "asks" for modifier family other than Rectangle was found. Raycast and Moom ship no window-hotkey defaults.

## 3. Reaching thirds and sixths; repeated presses; palettes; overlays

### Takeaway
Dedicated per-layout actions are the baseline (Rectangle, Raycast, Magnet thirds). Repeated presses exist in several forms: Rectangle cycles 1/2, 2/3, 1/3 under the Spectacle mode, and other modes exist. Drag-snap handles sixths only after an opt-in. Moom uses a hover palette and a grid. PowerToys FancyZones uses a hold-Shift drag overlay.

### Cited Findings
- Rectangle repeated commands: with the Spectacle option the width of a window cycles 1/2, then 2/3, then 1/3 on each press of a half or quarter action. Without it, the repeat moves the window to the adjacent display. `subsequentExecutionMode` has seven values (0 to 6), including cycle positions on quadrants and cycle sizes on side. Thirds and fourths also cycle positions on the same display unless `thirdsAndFourthsAcrossDisplays` is set. — [TerminalCommands.md](https://github.com/rxhanson/Rectangle/blob/main/TerminalCommands.md)
- Rectangle code defines `cornerCycleExpansionAxis` (default horizontal) and a `CooperativeCornerResize` folder, so repeat-on-corner size change exists in the code base, though I did not open the behaviour details. — [Defaults.swift](https://github.com/rxhanson/Rectangle/blob/main/Rectangle/Config/Defaults.swift) (read via GitHub API; behaviour not verified)
- Rectangle sixths: 6 sixth actions plus vertical sixths, eighths, ninths, twelfths, sixteenths exist as actions, with no default shortcuts. Sixths snap areas for dragging are off until `sixthsSnapArea` is set. Corner thirds are available only through the CLI. — [WindowAction.swift](https://github.com/rxhanson/Rectangle/blob/main/Rectangle/WindowAction/WindowAction.swift), [TerminalCommands.md](https://github.com/rxhanson/Rectangle/blob/main/TerminalCommands.md)
- Raycast offers First, First Two, Center, Last Two, Last Third, plus six sixths commands, each assignable to a hotkey, plus presets from other apps. Left Half and Right Half can cycle sizes or screens through settings. — [Raycast manual](https://manual.raycast.com/window-management)
- Moom: hover palette, grid-click, keyboard-mode controller, custom actions. Grid size is configurable. — [Moom palette help](https://manytricks.com/moom/help/palette.html) (snippet only)
- Magnet: drag to bottom edge creates thirds, sliding expands to two-thirds. Sixths not mentioned. — [magnet.crowdcafe.com](https://magnet.crowdcafe.com/)
- FancyZones (PowerToys): drag then hold Shift to show zones (default), alternative non-primary mouse button, or show zones immediately if both are off. Zone index or relative position for Win+arrow override. Mouse wheel layout switching is off by default. — [FancyZones docs](https://learn.microsoft.com/en-us/windows/powertoys/fancyzones)
- PowerToys also has a Grab And Move utility (modifier plus drag anywhere on a window). — [PowerToys overview](https://learn.microsoft.com/en-us/windows/powertoys/)

### Inferences
- "Repeating a corner shortcut to change size" is represented in Rectangle's code (corner cycle options) and in its documented quadrant modes, but the user-facing default for the Recommended set is cross-display repeat, not size cycling.
- No source compared user opinions of palette versus shortcut versus overlay for sixths.

### Gaps
- No review or issue count found that expresses user praise or complaint about sixths reached by repeated presses versus dedicated shortcuts.
- Moom's palette page was seen only as a snippet.

## 4. Window switcher type-to-search versus action keys (AltTab)

### Takeaway
AltTab separates search from action keys with an explicit trigger key: letters W, M, Q, H act on the window while the switcher is open, and S starts search. Search is a Pro feature since version 11 (2026-05-21).

### Cited Findings
- Defaults in source: Close=W, Minimize=M, Quit=Q, Hide=H, Search=S, hold Opt. — [Preferences.swift](https://github.com/lwouis/alt-tab-macos/blob/master/src/preferences/Preferences.swift)
- The feature request "Add (fuzzy) search" (#590, opened 2020-09-09, 25 comments, 78 reactions of which 37 thumbs-up, closed). The maintainer in the thread wrote that "there needs to be a solution to allow shortcuts and search to co-exist", and proposed an optional modifier or a key trigger. A commenter observed that search without a trigger would collide with the close, minimize, quit and hide shortcuts, which "are really worth keeping". Another commenter cited Contexts, which uses a held Caps or Esc key while typing. — [issue 590](https://github.com/lwouis/alt-tab-macos/issues/590)
- Strings in v11 say "Search — find a window by typing", and "Search, extra styles, Auto Size, and additional shortcuts require Pro". — [Localizable.strings](https://github.com/lwouis/alt-tab-macos/blob/master/resources/l10n/en.lproj/Localizable.strings)
- Reaction to the Pro move: issue #1179 (2021-10-19) was titled as a search for someone to take over the project. A 2026 issue (#5655) shows a user could not find the last v10 binary after upgrading and a Nix cache copy was posted by other users. — [issue 5655](https://github.com/lwouis/alt-tab-macos/issues/5655)

### Inferences
- The only well-documented real-world resolution is a dedicated trigger key, not typing directly.

### Gaps
- How search triggers visually (does S enter a text field) and how Pro gating reads to users beyond issue titles was not verified.

## 5. All-in-one suites: evidence for and against, and PowerToys

### Takeaway
Evidence against suites is mostly essays and vendor-biased blogs, plus concrete repo issues. The closest real comparables are Supercharge (opt-in features, one permission-heavy app) and PowerToys (about 30 modules, dashboard, conflict detection). PowerToys' own design choices respond to bloat and conflict complaints.

### Cited Findings
- PowerToys has about 30 listed utilities (as of 2026-10-21 doc revision). Command Palette default shortcut is Win+Alt+Space and "must be enabled and running". The Home page toggles it. — [Command Palette overview](https://learn.microsoft.com/en-us/windows/powertoys/command-palette/overview)
- PowerToys 0.94 (2025-09-02) added a settings search box (Ctrl+F, fuzzy) and shortcut conflict detection: conflicts with other modules or Windows are marked red, a dashboard tile shows the count, and a window lets users reassign, ignore or remove. The announcement does not state a default on/off state. — [Windows Command Line blog](https://devblogs.microsoft.com/commandline/powertoys-0-94-is-here-settings-search-shortcut-conflict-detection-and-more/), [General settings doc](https://learn.microsoft.com/en-us/windows/powertoys/general)
- PowerToys Quick Access flyout toggles utilities without opening Settings. A Settings CLI lists and toggles utilities. Settings are backed up before updates. A system tray icon is optional. — [General settings doc](https://learn.microsoft.com/en-us/windows/powertoys/general)
- PowerToys defaults complaint: issue "Light switch: switching modes shouldn't be enabled by default" (2025-10-16, 25 comments, closed). — [issue 42386](https://github.com/microsoft/PowerToys/issues/42386); also issue 26150 on Peek's activation key interfering with other apps (34 comments). — [issue 26150](https://github.com/microsoft/PowerToys/issues/26150)
- PowerToys scale: about 142,800 stars and 6,300 open issues. Counts were read from the GitHub API on 2026-12-23. — [repository](https://github.com/microsoft/PowerToys)
- Supercharge: opt-in features, permissions listed by the vendor include System and App Protection Override (needed for most features), and the vendor's list of areas spans Finder, Windows, Dock, Apps, Keyboard, capture, audio and others. This is a single-developer, one-app approach on macOS. — [Supercharge page](https://sindresorhus.com/supercharge)
- Against, essay: a Korean blog post argues that merging ten utilities merges ten permission sets and concentrates abandonment risk. This is opinion with no data. — [braindetox.kr](https://braindetox.kr/en/posts/utility_consolidation_cost.html) (snippet only)
- For, vendor: TeenyTool's blog argues one icon, one settings panel and one developer replace five. The author sells that product. — [TeenyTool](https://teenytool-website.pages.dev/articles/how-to-access-mac-utilities-menu-bar.html) (snippet only)
- Trust and sale evidence on single-purpose apps: Bartender was sold to Applause without a public announcement. TidBITS reported the developer apologised after an uproar, and users moved to Ice. — [TidBITS forum](https://talk.tidbits.com/t/bartender-developer-explains-and-apologizes-for-quiet-acquisition/27980), [AppleInsider](https://appleinsider.com/articles/24/06/05/bartender-apps-new-owner-has-burnt-years-of-good-will-with-a-lack-of-transparency) (snippets only)
- Ice maintenance: stable release for Tahoe requested in issues #760 (2025-10-23) and #823 (2025-12-16, "is the app not in development anymore?"); issue #954 (2026-06-08, 45 comments) says Ice stopped working on macOS 27. Last push 2026-10-06, about 30,300 stars. — [Ice issues](https://github.com/jordanbaird/Ice/issues/954)
- Stats issues on stability: "Crash on sleep" (#1969, 75 comments), "Random crashes" (#2417, 32 comments). — [Stats issues](https://github.com/exelban/stats/issues/1969)

### Inferences
- Concerns users raise about suites in this evidence are permission concentration, shared abandonment risk, and defaults that are on without asking. The only direct counter-evidence for suites is vendor-authored.
- PowerToys' later additions (conflict dashboard, settings search, Quick Access toggles) can be read as responses to scale, but the announcement does not say that.

### Gaps
- No r/macapps thread or review quantifying memory use or resentment toward suites was opened.
- No macOS app comparable to "about 12 tools in one" besides Supercharge was found with sourced usage data.
- PowerToys module enabled-by-default list was not verified from docs.

## 6. Command search inside a menu bar utility's own panel

### Takeaway
Products that do it are mostly launchers where search is the whole product (Raycast, PowerToys Command Palette). In utilities with their own panel, search appears for the content of the panel (Maccy's clipboard items, Ice's menu bar items) or for settings (Raycast, PowerToys, AltTab). I found no evidence of users rejecting search inside a panel.

### Cited Findings
- Maccy: its popup is a clipboard list with typed search. — [Maccy README](https://github.com/p0deje/Maccy)
- Ice README lists menu bar item search; a user comparison says Bartender-style search was missing from Ice at that time. — [Ice README](https://github.com/jordanbaird/Ice), [MacRumors forum snippet](https://forums.macrumors.com/threads/six-bartender-alternatives-to-manage-your-macs-menu-bars.2428286/page-5)
- Raycast and PowerToys both put search on settings (Cmd+F; Ctrl+F). AltTab source includes a `SettingsSearch.swift` file. — [Raycast settings](https://manual.raycast.com/settings.md), [PowerToys 0.94](https://devblogs.microsoft.com/commandline/powertoys-0-94-is-here-settings-search-shortcut-conflict-detection-and-more/), [AltTab repo tree](https://github.com/lwouis/alt-tab-macos/tree/master/src/preferences/settings-window)
- Command Palette in PowerToys: `>` for commands, `$` for settings pages, Home page with pinned items, and a compact search-box mode. — [Command Palette overview](https://learn.microsoft.com/en-us/windows/powertoys/command-palette/overview)
- Supercharge's settings and menu are configured via a "Shown menu items" list rather than search. — [Supercharge page](https://sindresorhus.com/supercharge)

### Inferences
- The user requests that exist (AltTab #590 with 78 reactions; Ice search) are for finding things, not for running tool commands from a utility's own panel. I did not find a user request for command search in a multi-tool utility panel.

### Gaps
- No post or issue asking for command search in a single-purpose utility's panel was found.

## 7. Missing or lost Accessibility permission after updates

### Takeaway
Utilities handle it with documented reset recipes and, in a few apps, in-app prompts. No tool in this set auto-detects and repairs a lost grant; the standard advice is remove, reboot, re-add.

### Cited Findings
- Rectangle README: run `tccutil reset All com.knollsoft.Rectangle`, or disable and remove the app in Accessibility, restart the Mac, relaunch and re-enable. Debug builds use a separate bundle ID and need their own grant. — [README](https://github.com/rxhanson/Rectangle)
- Rectangle ships `AccessibilityAuthorization` views and a `ProtectionOverrideView` in source. — [Rectangle tree](https://github.com/rxhanson/Rectangle/tree/main/Rectangle/AccessibilityAuthorization) (file list read via GitHub API; behaviour not opened)
- Rectangle #1692 (see section 2): refreshing the permission fixed some users after macOS 26.2. — [issue 1692](https://github.com/rxhanson/Rectangle/issues/1692)
- Maccy: issue "Accessibility permissions request does not automatically appear" (#159, 2020-08-31, 15 comments, closed); "macOS Ventura clean install Maccy doesn't paste" (#482, 2022-10-26, 74 comments, closed); "Paste automatically doesn't work" (#148). — [Maccy issues](https://github.com/p0deje/Maccy/issues/482)
- Rectangle old issue #1065 "Chrome performance hit caused by Rectangle's accessibility permissions" (2023-02-02, 6 comments). — [issue 1065](https://github.com/rxhanson/Rectangle/issues/1065)
- AltTab shows a message when Screen Recording is not granted ("AltTab is running without Screen Recording permissions"), and its settings include a permissions section. — [Localizable.strings](https://github.com/lwouis/alt-tab-macos/blob/master/resources/l10n/en.lproj/Localizable.strings)
- Supercharge includes a Debug submenu with "Reset Permissions". — [Supercharge page](https://sindresorhus.com/supercharge)
- Pearcleaner needs Full Disk Access and a privileged helper. — [README](https://github.com/alienator88/Pearcleaner)

### Inferences
- A visible "Reset Permissions" action (Supercharge) and an in-app guided flow (AltTab's message, Rectangle's authorization views) are the only mitigation patterns seen; the stale-entry problem itself is attributed to macOS in the Rectangle threads.

### Gaps
- BetterTouchTool, Raycast, Magnet and Moom permission-loss handling was not examined.
- No count of how many users hit this after updates exists; GitHub issues are self-selected.
