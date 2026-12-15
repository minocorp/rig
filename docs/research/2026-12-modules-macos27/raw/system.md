# Research report: menu bar, system monitoring, power, app removal (as of 2026-12-15)

Apple's own macOS 26 and 27 release notes returned only a page title, so I could not read them. Most Apple-primary statements below come from Apple support pages. The OS-change claims come from developer write-ups and GitHub issues, and I label them as such. Apple's Mac User Guide page for the Menu Bar pane would not load, so the per-app "Allow in the Menu Bar" toggle is sourced to a third-party issue, not Apple.

## 1. Per-feature findings

### MenuBarManager

- **Native?** Partial on macOS 26, more on 27.
  - **macOS 26:** System Settings > Menu Bar has "Allow in the Menu Bar" toggles for third-party apps. Evidence is a Stats user on 26.6.2: "Check that Stats menu items are allowed in settings - MacOS Settings -> Menu Bar -> Allow in the Menu Bar." The user also reports "Toggling did the trick!" (https://github.com/exelban/stats/issues/3535, Aug–Sep 2026). MacRumors also reports a "Show menu bar background" toggle in the same pane (https://www.macrumors.com/2025/09/24/all-the-new-macos-tahoe-features/, 2025-09-24). I found no Apple page for the Allow toggle itself (UNVERIFIED as Apple-primary).
  - **macOS 27:** Press reports a native overflow arrow. "macOS now collapses the surplus behind an arrow at the edge of the bar" (https://www.publicspace.net/blog/macos-27-menu-bar/, updated Dec 2026). Also: "a native expand/collapse button for overflow icons," with no settings, rules or saved layouts: "We have not found any settings for the button in the public release" (https://badgeify.app/macos-27-golden-gate-menu-bar-changes/, 2026-12-10). A 9to5Mac reader comment says "The menu bar now automatically expands items that are hidden behind the notch" (https://9to5mac.com/2026/09/14/macos-27-golden-gate-now-available-here-is-everything-new/). That is a comment, not article text.
  - **Still missing natively:** the user-defined hide/show divider, search, and saved layouts.
- **OS-change risk: HIGH.**
  - **CGWindowList enumeration of status-item windows is dead on 27.** "macOS 27 draws the whole menu bar as one window instead of one small window per icon… There is nothing left to find." Managers "located each status item's window and moved it. Apple never documented that" (publicspace.net above; the author sells a competing app). Badgeify gives the same cause: macOS 27 "renders the entire menu bar as a single window." The macos-tahoe.com article dated 2026-09-30 says the same and notes this is "from developers' observations, not Apple documentation." Treat the cause as UNVERIFIED by Apple.
  - **Screenshot calls changed on 27.** Wallpaper-painting apps hit a removed screenshot call: "it fails silently" (publicspace.net). A search result says CGWindowListCreateImage was "deprecated in the macOS 14 SDK and obsoleted in the macOS 15 SDK," and reports it taking about 30 s per call on 26.6.2 with two displays. A Microsoft pull request on macOS 26 is the source for the 30 s figure. Another source reports a gray image on 27. These come from search snippets, and I did not open the Microsoft PR; the Apple forum thread returned HTTP 429.
  - **Accessibility is the key permission.** Per macos-tahoe.com (2026-09-30), Hidden Bar needs it "to see where your icons are." Thaw works "without Screen Recording." Bartender's page says "Bartender 7 never moves or interrupts your mouse" (https://www.macbartender.com/Bartender6/support/, undated, 2026). Bartender 6's cursor warping on Tahoe is documented there.
  - **Plain NSStatusItem creation is not hit by the window-model change.** The Badgeify vendor says so, so treat it as self-reported.
  - **Divider technique on 26 (Dozer write-up, 2026-10-06, https://pawiromitchel.com/blogs/reviving-dozer-menu-bar-hider-for-macos-26):**
    - "An item stretched past the screen edge isn't drawn at all."
    - "Even at zero width, an item takes about 16pt of padding."
    - macOS "forgets where a removed item was."
    - Reveal costs about 530 ms.
  - **Stats shows the 26 permission gate.** Its issue #3120 (2026-04-08) reports no menu bar items until the app is enabled in Menu Bar settings. Another commenter blames stuck per-bundle-ID state: "Same exact binary renders fine with a different CFBundleIdentifier." Neither cause is confirmed. Your own item needs to survive a user toggling "Allow in the Menu Bar" off.
- **Competitors:**
  - **Bartender 7:** works on 27 (7.3 stable per publicspace.net). It does not support 26 ("Support for macOS 26 Tahoe is coming soon after launch"); Bartender 6 covers 26. Forum reports of regressions: https://forums.macrumors.com/threads/macos-27-working-and-non-working-apps-thread.2483527/page-18 (Sep 2026).
  - **Ice:** broken on 26 and 27. Issue #710 ("Unable to display menu bar item," 26.0 to 26.2) is open. Issue #954 has been open since 2026-06-08 with no maintainer reply (https://github.com/jordanbaird/Ice/issues/954). The last release is 0.11.12 and "Development appears to have stopped" (badgeify).
  - **Thaw:** the repo moved to https://github.com/thaw-app/Thaw. "Thaw 2 for macOS 15 to 26, Thaw 3 for macOS 27," with 3 still in beta.
  - **Hidden Bar:** works from v1.11.1 on 27, and v1.13 is cited; the Mac App Store build cannot hide icons (publicspace.net).
  - **Dozer:** upstream crashes on 26. A maintained fork (lylehust/Dozer 5.0.0) targets 26.
  - **Others:** Boring Old Menu Bar 1.29 works on 27 per its own author. Barbee and Sane Bar: Sane Bar is discontinued and Barbee's status is unknown (badgeify, macos-tahoe.com). BetterTouchTool 6.884+ works, "Uses unofficial techniques that Apple could block."

### SystemMonitor

- **Native?** Partial. Activity Monitor persists on 27, with tabs CPU, Memory, Energy, Disk and Network (Brello guide, tested 27.0.1, via search snippet). Apple's Battery pane has Energy Mode with Low Power, Automatic and High Power (https://support.apple.com/guide/mac-help/change-battery-settings-mchlfc3b7879/27/mac/27). I found no Apple-native menu bar readouts of temperature, fan RPM or power in watts. UNVERIFIED that none exist.
- **OS-change risk: MEDIUM.**
  - SMC and IOReport are private and undocumented. A monitoring project states: "HID, SMC and IOReport are undocumented and can change in any macOS release." It also reports SMC GPU keys answering on an M5 Max on macOS 27.3: "7 of the M5's 8 SMC GPU keys answer" (https://github.com/Niko1221/Strata/pull/5793, 2026-11). Key tables are per chip, so new chips need new key tables.
  - Stats release notes show ongoing chip-specific fixes (https://github.com/exelban/stats/releases):
    - v3.1.3: "fixed missing CPU temperature readings on M6."
    - v3.1.4: "added support for the PD0R DC In Rail Power sensor."
    - v3.0.25: "fixed a crash on macOS 27.2 caused by Date comparisons."
  - I found no source describing a new entitlement or permission gate on SMC or IOReport. UNVERIFIED.
  - Your own readout items face the same Allow-in-Menu-Bar gate.
- **Competitors:**
  - **iStat Menus 7.5:** supports 27 with Liquid Glass menus, per search results, and a forum user (MacRumors, 2026-09-19) says "iStat Menus 7.5 is working with macOS 27." There were reports of conflicts with Bartender 7, and a Hidden Bar collapse issue (consolelabs/hidden #429) that was later fixed.
  - **Stats:** actively released on 27, but several 26.x reports of widgets not showing (#3120 on 26.4, #3535 on 26.6.1; the second has no root cause and was closed by the maintainer without explanation).

### KeepAwake

- **Native?** Partial.
  - **Idle sleep on AC only:** Apple documents "Prevent automatic sleeping on power adapter when the display is off" (Battery settings page above, macOS 27 version).
  - **caffeinate:** ships with macOS (Napless guide, tested 27.2.1, updated 2025-11-25). It does not keep a lid-closed MacBook awake. KeepingYouAwake wraps caffeinate and "can't keep a MacBook awake with the lid closed" (https://favtray.com/blog/keepingyouawake-mac, updated 2026-11-29; the author sells a competitor). Battery or lid behavior is not in Apple's page.
  - **No native timer UI or auto-activation by app.**
- **OS-change risk: MEDIUM.**
  - **`pmset -a disablesleep 1`:** one repo claims it "sets the kernel's `SleepDisabled` flag on Apple Silicon, confirmed firsthand on macOS 26.3" (https://github.com/Aboudjem/Sleepless). On 27.2.1 an independent test did not actually close the lid. It only observed the flag's state and powerd strings, and states "We have not closed the lid with it set on our test Mac yet" (https://napless.io/guides/macbook-lid-closed/, 2025-11-25). So it is UNVERIFIED for 27 in a real test.
  - It is undocumented, so Apple could change it. It persists across restart, so the helper must always restore it.
  - The privileged helper approach still needs user approval in System Settings.
  - The Amphetamine closed-display design (PowerProtect, runs as administrator) shows the same pattern.
- **Competitors:**
  - **Amphetamine:** the Mac App Store listing is 5.3.2 from 11/10/2023 and does not mention 26 or 27 (https://apps.apple.com/us/app/amphetamine/id937984704?mt=12). The developer's repo lists "Amphetamine 6 is a ground-up rebuild for macOS 27," via TestFlight only, with "PowerProtect keeps a MacBook awake with the lid closed" (https://github.com/x74353/Amphetamine). Third-party sources disagree on whether 5.x works on 27 (a MacRumors list says working; others report an activation loop on 27.2).
  - **KeepingYouAwake:** no known 27 problems, but untested by the source.

### AppUninstaller

- **Native?** Partial.
  - **Launchpad is gone:** "Launchpad is gone in macOS Tahoe." Apps in Spotlight "lack a right-click menu and can't be deleted from here." (MacRumors, 2025-09-24, items 41.)
  - **What does work:** Finder drag to Trash. Apple's page (published 2026-06-19) says an app's own "Uninstall" tool is "the best way," and it does not describe leftover cleanup (https://support.apple.com/en-sg/102610). Storage settings route (General > Storage > Applications > Delete) is reported by guides via search results, with no Apple source obtained.
  - **A MacRumors thread from 2026-06-28** says Spotlight deletion is "non-functional" and the User Guide still cites Launchpad jiggle mode. It also says "Trash-based removal leaves sandboxed data behind, such as in ~/Library/Containers" (https://forums.macrumors.com/threads/mac-app-store-apps-deletion-process-broken-in-macos-26-27-mac-user-guide-contradicts-reality.2484693/).
  - **No native leftover scan or orphan finder.**
- **OS-change risk: MEDIUM.**
  - **App Management** is a real TCC gate: "Allow apps to update or delete other apps on your Mac" (https://support.apple.com/guide/mac-help/change-privacy-security-settings-on-mac-mchl211c911f/mac). A search summary says a blocked delete shows a Notification Center banner, not a password dialog.
  - **Full Disk Access** is described there as "Allow apps to access all files on your computer."
  - **Group containers:** since Sequoia, "app group containers (in ~/Library/Group Containers) are now protected by System Integrity Protection," and a non-qualifying app may get a prompt (https://developer.apple.com/forums/thread/756701, June 2024). Extensions are denied without a prompt. I did not verify whether Full Disk Access suppresses the prompt. Expect this on scans of ~/Library/Group Containers.
  - **App Management protection weakness** (Jeff Johnson, 2026-07-23): "Mysk has demonstrated that it does not prevent applications from deleting other applications." Apple could tighten this (https://lapcatsoftware.com/articles/2026/7/11.html).
- **Competitors:**
  - **Pearcleaner:** README lists 26.x as supported and says "issue responses, feature work, PR reviews, and new releases are effectively on hold indefinitely." It requires "Full Disk permission." Open 27 issues: #600 "Can't use on macOS 27" and #577 glass rendering (https://github.com/alienator88/Pearcleaner).
  - **AppCleaner:** search result says 3.7 is labeled macOS 15+; not verified directly. Treat Tahoe and 27 support as UNVERIFIED.
  - **CleanMyMac:** per search result, MacPaw's support page lists Golden Gate 27 (https://macpaw.com/support/cleanmymac/knowledgebase/operating-systems). The legacy X is "last officially supported" on Tahoe.

## 2. New macOS 26/27 capabilities or APIs worth adopting

- Respect the "Allow in the Menu Bar" setting (26). Detect when your item is disabled and tell the user how to re-enable it. Do not assume your item always renders.
- The 27 overflow arrow means your own divider and overflow logic should check for, or defer to, the native arrow where it appears.
- Move screenshot-based features to ScreenCaptureKit. One report says it is "NOT a full replacement" for CGWindowListCreateImage (Apple forums thread, via search snippet; the page returned 429).
- Use only documented IOKit power assertions plus the documented Energy and Battery settings for keep-awake. Document `disablesleep` as a fragile, undocumented fallback.

## 3. Competitor features not native in 26/27 that your list lacks

- **Menu bar:** saved layouts or profiles, per-item rules and triggers, bar styling, URL or automation hooks (Thaw: "Every action is also a thaw:// link"), and an always-hidden section (Ice).
- **Keep-awake:** Amphetamine-style triggers, scripting, a closed-display failsafe (Amphetamine Enhancer, PowerProtect). Your list has no scheduled keep-awake or power-source triggers beyond AC.
- **Monitoring:** fan control (Stats has fan helper code in v3.1.1), a sensor popup view, per-sensor alerts, and weather or astronomy items (iStat Menus 7.5). Whether Stats supports fan control without a helper is UNVERIFIED.
- **Uninstaller:** TCC-record cleanup. A search-result source notes that deleting an app leaves its permission rows behind. Also pre-uninstall login-item and extension removal, which Apple's page recommends the app's own uninstaller for.

## 4. Sources

- https://www.publicspace.net/blog/macos-27-menu-bar/ (updated Dec 2026)
- https://badgeify.app/macos-27-golden-gate-menu-bar-changes/ (2026-12-10)
- https://macos-tahoe.com/blog/macos-27-menu-bar-apps-broken-bartender-ice-icons-hidden-behind-notch-fix-2026/ (2026-09-30)
- https://www.macbartender.com/Bartender6/support/ (undated)
- https://github.com/jordanbaird/Ice/issues/710 and /issues/954
- https://github.com/exelban/stats/issues/3120, /issues/3535, /releases
- https://github.com/thaw-app/Thaw
- https://pawiromitchel.com/blogs/reviving-dozer-menu-bar-hider-for-macos-26 (2026-10-06)
- https://9to5mac.com/2026/09/14/macos-27-golden-gate-now-available-here-is-everything-new/
- https://www.macrumors.com/2025/09/24/all-the-new-macos-tahoe-features/
- https://forums.macrumors.com/threads/macos-27-working-and-non-working-apps-thread.2483527/page-18
- https://support.apple.com/guide/mac-help/change-battery-settings-mchlfc3b7879/27/mac/27
- https://support.apple.com/guide/mac-help/change-privacy-security-settings-on-mac-mchl211c911f/mac
- https://support.apple.com/en-sg/102610 (2026-06-19)
- https://developer.apple.com/forums/thread/756701 (June 2024)
- https://lapcatsoftware.com/articles/2026/7/11.html (2026-07-23)
- https://github.com/Aboudjem/Sleepless; https://napless.io/guides/macbook-lid-closed/; https://favtray.com/blog/keepingyouawake-mac
- https://github.com/x74353/Amphetamine; https://apps.apple.com/us/app/amphetamine/id937984704?mt=12
- https://github.com/alienator88/Pearcleaner
- https://github.com/Niko1221/Strata/pull/5793
- https://forums.macrumors.com/threads/mac-app-store-apps-deletion-process-broken-in-macos-26-27-mac-user-guide-contradicts-reality.2484693/

## UNVERIFIED items

- An Apple page for "Allow in the Menu Bar".
- Apple's confirmation of the single-window menu bar on 27.
- A real lid-closed test of `disablesleep` on 27.
- App Management's exact behavior on 27.
- Full Disk Access suppressing group-container prompts.
- Apple release-note entries on any of these topics.

I did not call the advisor before finishing.