# Missing-module research: macOS 26/27 (as of 2026-12-15)

I fetched every claim below except where marked UNVERIFIED. Bracketed numbers point to the sources list at the end. I could not retrieve any r/macapps threads, so "demand" below comes from changelogs, roundups and GitHub issues. Apple's macOS 27 newsroom page and MacStories (403) were unreachable, so macOS 27 facts rest on MacRumors, Apple Support, and Apple developer sessions.

**Main finding.** Apple now covers charge limit, clipboard history, Spotlight actions, privacy dots and notification pausing during sharing. It still does not cover:
- a Launchpad-style app grid
- a file shelf
- always-on-top windows
- a menu bar calendar
- Bluetooth battery
- keyboard clicking
- idle auto-quit

**Existing-module risk (outside the table).** macOS 27 reportedly broke menu bar hiding. The Thaw maintainer wrote "since the icons are now actually hidden and not pushed out of the screen like past APIs" [15]. NotchDesk, a vendor blog (Dec 7, 2026), says "macOS 27 doesn't let a sandboxed app hide menu bar icons" and that Ice shows "many open reports of Ice not hiding anything" [14]. Treat the NotchDesk claims as secondary. Ice also had Tahoe 26.x bugs, such as "Unable to display menu bar items" [16]. Check MenuBarManager on 27.3 before shipping.

## Ranked candidates

| # | Candidate | What users want | Native in 26/27? | Competitors | Demand evidence | Fit | Rec |
|---|---|---|---|---|---|---|---|
| 1 | **Launchpad-style app grid** | Folders and categories for apps | No. Apps replaced Launchpad: "Launchpad is now retired, replaced by Apps in macOS Tahoe" [7]. Six Colors calls it "the replacement for the now-deprecated Launchpad" [6]. Local 27.3: `Apps.app` exists, no Launchpad [34]. Custom layouts: UNVERIFIED. | Launchie, AppGrid, LaunchOS (vendor sites, not fetched) | Apple dev forum, Sep 2025: "The removal of Launchpad from macOS has cost me a huge amount of wasted time" [26] | High. Complements AppUninstaller and the app list in WindowSwitcher. | **Add** |
| 2 | **Drag shelf** | Temporary file shelf during drag | No. I found no native shelf (negative evidence only). | Yoink: "looks and runs beautifully on macOS 26 Tahoe" (Sep 15, 2025) [19]. Dropover 5.2 updated for Tahoe (Dec 14, 2025) [18]. | Both Setapp-style staples; Yoink appears in Setapp picks (search summary only, UNVERIFIED) | High. Pairs with Clipboard and ScreenCapture "pin". | **Add** |
| 3 | **Window pin / always-on-top** | PowerToys "Always On Top" ("Pin windows above other windows with a quick key shortcut") [30] | No. Open-source Mac pinners mirror the window via ScreenCaptureKit and need "Accessibility + Screen Recording (both required)" [21]. | WindowPin, Mac-Window-Pin, Floaty (search summaries; Tahoe testing claimed, UNVERIFIED) | PowerToys parity gap | High. Extends WindowManager. | **Add** (note the permission cost) |
| 4 | **Menu bar calendar + time zones** | Month popover, world clocks | No. The Control Center calendar surface is UNVERIFIED. | Itsycal; its help page warns "On macOS 26 Tahoe or higher, there is a new system setting that might be hiding Itsycal" [32]. Dato: no results found, UNVERIFIED. | Itsycal is a Reddit-recommended staple (Medium roundup, secondary) | High. Small and a good menu bar item. | **Add** |
| 5 | **Bluetooth battery / quick connect** | Battery levels, one-click connect | I found no evidence of a native Mac battery panel. UNVERIFIED. | AirBuddy 3 (Aug 17, 2026): widgets, "Audio Input Lock", AppleScript hooks [17] | Active, recent major release | High. Pairs with AudioControl device switching. | **Add** |
| 6 | **Keyboard-driven clicking** | Click any UI element from the keyboard | Partial. Voice Control: "Say 'Show numbers'… 'Click' followed by an item's number" [24]. No keyboard-only equivalent found. | Homerow 3.0.0 (Nov 16, 2026): "macOS 27: Mission Control labels and space switching work again" [13] | Still shipping major updates; it had to be patched for macOS 27 | Medium. Accessibility-heavy and brittle across OS releases. | **Add, later** |
| 7 | **Idle auto-quit** | Quit or hide apps after inactivity | No native option found. | Quitter. It is non-sandboxed by necessity (search summary). Tahoe compatibility: UNVERIFIED. | Low-moderate. Old coverage only. | High. Small; fits MacOSTweaks or ⌘Q guard. | **Add** |
| 8 | **Text expansion / snippets** | Abbreviation to expansion | Partial. Quick Keys only trigger Spotlight actions [8][9]. Native Text Replacements: UNVERIFIED (my Apple Help fetches returned the wrong page). | TextExpander, Typinator, Espanso, Raycast Snippets (search summaries) | Perennial | Medium-high. Natural with Clipboard (shared popup). | **Add** |
| 9 | **AI text actions** (Advanced Paste style: rewrite, summarize, translate selection) | PowerToys Advanced Paste: "Paste text… into any format needed. Includes an optional AI-powered feature" [30] | Partial. Spotlight actions include Change Case and Send Email [9]. Live Translation covers only Messages, FaceTime and Phone [4]. Translate app on Mac: UNVERIFIED (App Store page shows iOS/iPad only [36]; local 27.3 has no `Translate.app` [34]). | PowerToys; Raycast AI | PowerToys parity | High. Uses the free on-device Foundation Models framework (see section 2). | **Add** |
| 10 | **Presentation mode** | Hide desktop, pause notifications, keep awake | Partial. Setting "Show Notifications: when mirroring or sharing the display" with "Notifications Off" [23]. The rest is manual. | Scrim and similar (search summary only) | Moderate | High. Mostly a macro over existing KeepAwake, hide-desktop and Do Not Disturb. | **Add** (cheap preset) |
| 11 | **Network / Wi-Fi tools** | Wi-Fi details, ping, speed | Partial. Terminal `ping`, `networkQuality`, `nc`, and Wireless Diagnostics [33]. No menu bar UI. | Wi-Fi Explorer (named in my search; not fetched), iStat Menus | Moderate | Medium. Extends SystemMonitor. Reading the SSID may need a location permission (UNVERIFIED). | **Add** (small) |
| 12 | **Charge limit** | Cap battery at X% | Yes, since 26.4: "Requires macOS Tahoe 26.4 or later and a Mac with Apple silicon… between 80% and 100%" [1][2]. "A hard restriction" [3]. | AlDente: below-80 limits, discharge, heat (secondary summaries). A search result also reports AlDente conflicting with the native limit since 26.4 (UNVERIFIED). | Native feature removes most demand | Low. Needs a privileged helper. | **Skip** |
| 13 | **Notch utilities** | Dynamic Island-style shelf | No. Apple added "Live Activities to Macs Without Dynamic Island" in 27.3 (headline only; I could not fetch the article) [27]. | NotchNook: needs macOS 14.6+; Pro has clipboard, tray, lyrics and agent approvals [20] | Active competitors | Low. It overlaps Clipboard and the shelf, and 27.3 may erode it. | **Skip** |
| 14 | **Dock tweaks** | Dock customization | No new API found. Dock-folder bug reports exist (search summary). | None found | Weak | Low | **Skip** |
| 15 | **Cursor locator** | Find the pointer | Yes: "Quickly move the mouse from side to side. This will temporarily make the pointer larger." [25] | PowerToys Find My Mouse | Covered natively | Low. A click-highlight or crosshair for presenters could live inside #10. | **Skip** |
| 16 | **Camera/mic indicator** | See what is using the camera or mic | Yes. Orange mic dot, green camera dot [22]. Which app: UNVERIFIED (search summary says Control Center names it). | Search results show no popular dedicated app | Weak | Low. Only a usage log would add value. | **Skip** |
| 17 | **Launcher** | Raycast or Alfred | Partial. Spotlight now has actions, clipboard history and Quick Keys [4][5][8]. | Raycast v2 reportedly requires Tahoe and Apple silicon (search summary; versions disagree) | Strong, but crowded | Low. Don't compete. Expose App Intents instead. | **Skip** |

## 2. macOS 26/27 capabilities to adopt

- **Control widgets in Control Center and the menu bar.** WWDC25 says: "Controls can also be placed directly on the menu bar" [10], and 9to5Mac says third-party apps "can create Control Center applets" [11]. Risks:
  - A 2026-11-24 spike (run on macOS 27.2.1, not 26) found that ad-hoc signing is "Not feasible without a Developer ID" and that `chronod` "immediately purges the extension" [12].
  - Search results also mention a 26.x bug where controls stay hidden until the widget gallery is opened (UNVERIFIED).
  - Candidate controls: KeepAwake, mic mute, hide desktop, presentation mode.
- **App Intents into Spotlight Actions and Shortcuts.** Apple: "You can now take hundreds of new system and app actions right from Spotlight" [4]. 9to5Mac: developers can add actions "through the App Intents API" [8]. Expose WindowManager layouts, KeepAwake, mic mute and Clipboard items as intents. Shortcuts also gained Mac automations, with the wording "automations on Mac" [4].
- **Foundation Models framework.** "available with iOS 26, iPadOS 26, and macOS 26" [29]. On macOS 27, "The fm command line tool comes pre-installed" and there is a Python SDK [28]. Local 27.3 has `/usr/bin/fm` [34]. Use it for OCR post-processing, clipboard transforms and rename suggestions. It needs Apple Intelligence enabled, so keep a fallback.
- **Menu bar changes.** In 26 and 27, third-party icons are gated by "Allow in the Menu Bar" [32]. 27.3 adds a "System & App Protection Override" indicator icon [35]. A "Menu Bar Layout Access" permission on 27 comes from one secondary source (UNVERIFIED). Expect extra permission prompts.

## 3. Competitor features the suite lacks (not native)

From the PowerToys utility list [30] (this is the "all-in-one suite" reference):
- Advanced Paste (row 9).
- PowerRename and Image Resizer.
- Shortcut Guide (hold-⌘ overlay). I have no evidence of a native equivalent.
- ZoomIt-style screen zoom and draw for presenting.
- File Locksmith (who is using this file).
- Hosts File Editor.
- Quick Accent.
- Grab And Move (Alt-drag windows).
- Workspaces (launch app sets).

Also:
- **Setapp's most-downloaded utilities** are CleanMyMac, iStat Menus and AppCleaner [31]. Only CleanMyMac-style cache and disk cleanup is not in the suite.
- **BetterTouchTool** (trackpad and keyboard gestures) is named in a Setapp search summary only, so it is UNVERIFIED as a gap. InputControl covers only the mouse.

Priority order, drawn from the table: 1, 2, 3, 4, 5, 7, 10, 9, 8, 11, then 6.

## Sources

1. Apple Support, Charge Limit: https://support.apple.com/en-us/102338 (Apr 6, 2026)
2. MacRumors, 26.4 release: https://www.macrumors.com/2026/03/24/macos-tahoe-26-4-now-available/ (Mar 24, 2026)
3. MacRumors, charge limit beta: https://www.macrumors.com/2026/02/16/mac-charge-limit-macos-tahoe-26-4/ (Feb 16, 2026)
4. Apple Support, macOS Tahoe updates: https://support.apple.com/en-us/122868 (Dec 14, 2026)
5. Apple Newsroom: https://www.apple.com/newsroom/2025/06/macos-tahoe-26-makes-the-mac-more-capable-productive-and-intelligent-than-ever/ (Jun 9, 2025)
6. Six Colors: https://sixcolors.com/post/2025/09/macos-26-tahoe-review-power-under-glass/ (Sep 15, 2025)
7. Macworld: https://www.macworld.com/article/2830963/macos-tahoe-apps-replaces-launchpad.html (Sep 18, 2025)
8. 9to5Mac: https://9to5mac.com/2025/06/10/macos-26-spotlight-gets-actions-clipboard-manager-custom-shortcuts/ (Jun 10, 2025)
9. MacRumors how-to: https://www.macrumors.com/how-to/do-more-with-spotlight-in-macos-tahoe/ (Dec 3, 2025)
10. WWDC25 session 278: https://developer.apple.com/videos/play/wwdc2025/278/
11. 9to5Mac: https://9to5mac.com/2025/06/28/new-macos-tahoe-feature-solves-common-complaint/ (Jun 28, 2025)
12. Signing spike: https://github.com/jryang2026-code/MenuBarHome/pull/460 (Nov 24, 2026)
13. Homerow changelog: https://www.homerow.app/changelog
14. NotchDesk (vendor): https://notchdesk.com/blog/menu-bar-icons-hidden-behind-notch (Dec 7, 2026)
15. Thaw discussion: https://github.com/orgs/thaw-app/discussions/737 (Jun to Jul 2026)
16. Ice issue: https://github.com/jordanbaird/Ice/issues/711
17. 9to5Mac, AirBuddy 3: https://9to5mac.com/2026/08/17/airbuddy-3-now-available-with-new-action-hud-widgets-now-playing-deeper-automation-more/ (Aug 17, 2026)
18. Dropover 5.2: https://dropoverapp.com/whats-new/5.2.0.html (Dec 14, 2025)
19. Yoink dev blog: https://blog.eternalstorms.at/tag/macos-26-tahoe/ (Sep 15, 2025)
20. NotchNook: https://lo.cafe/notchnook/
21. Mac-Window-Pin: https://github.com/iconoclas/Mac-Window-Pin
22. Apple Support, privacy indicators: https://support.apple.com/en-au/118449
23. Apple Support, notifications (macOS 27 guide): https://support.apple.com/guide/mac-help/change-notifications-settings-mh40583/mac
24. Apple Support, Voice Control: https://support.apple.com/guide/mac-help/use-voice-control-commands-to-interact-mh40719/mac
25. AbilityNet: https://mcmw.abilitynet.org.uk/how-to-find-the-mouse-pointer-in-macos-26-tahoe
26. Apple Developer Forums: https://developer.apple.com/forums/thread/792848 (Jul to Sep 2025)
27. MacRumors macOS 27 roundup: https://www.macrumors.com/roundup/macos-27/
28. WWDC26 session 334: https://developer.apple.com/videos/play/wwdc2026/334/
29. Apple Newsroom, Foundation Models: https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/ (Sep 29, 2025)
30. Microsoft Learn, PowerToys: https://learn.microsoft.com/en-us/windows/powertoys/ (updated Oct 21, 2026)
31. Setapp: https://setapp.com/app-reviews/most-downloaded-mac-apps (updated Jul 17, 2026)
32. Itsycal help: https://www.mowglii.com/itsycal/help.html
33. Apple Platform Support, network tools: https://support.apple.com/guide/platform-support/use-network-tools-to-test-connections-supa1bc776c6/26/web/27 (Oct 21, 2026)
34. Local check on macOS 27.3 (build 26C62): `/System/Applications/Apps.app` present, no `Translate.app`, `/usr/bin/fm` present
35. Macworld: https://www.macworld.com/article/3289705/apple-has-a-handy-new-menu-bar-icon-in-macos-27-3-heres-what-it-does.html (Nov 18, 2026)
36. App Store, Translate: https://apps.apple.com/us/app/translate/id1514844618 (lists iPhone, iPad, iPod touch and Apple Watch only)