# Window management on macOS 26/27: what's native, what breaks, and what competitors offer

Research date is 2026-12-15. I fetched every quote below myself, except where a line is marked UNVERIFIED. I did not check the 2024 MacRumors Sequoia prompt page, so I list it as a search-snippet source only. Apple's developer release-notes pages render client-side, so I read them through Apple's JSON endpoints, `developer.apple.com/tutorials/data/documentation/macos-release-notes/macos-{26,27}-release-notes.json`.

## What Apple provides natively

**Sequoia 15 (2024)**
- Apple's guide says "Window tiling is available in macOS Sequoia 15 or later." (support.apple.com/guide/mac-help/mchl9674d0b0/15/mac/15)
- The green-button menu has Move & Resize and Fill & Arrange. Move & Resize covers halves, quarters, Center, Fill, and Return to Previous Size.
- The shortcuts are:
  - Fill: Fn-Control-F
  - Center: Fn-Control-C
  - Halves: Fn-Control-arrows
  - Return to Previous Size: Fn-Control-R
  - Two-window tiles: Fn-Control-Shift-arrows
  - Three-window "X & Quarters": Fn-Control-Option-Shift-arrows
  - Quarters and Split View: no shortcut
- MacRumors (2024-06-12, Tim Hardwick, beta 1): "When you drag a window to the edge of the screen, macOS Sequoia suggests a tiled position."
- The same article says "tiling can be activated by holding the Option key while dragging windows" and that turning off "Tiled windows have margins" reduces gaps.
- The settings live under Desktop & Dock, in the Windows section. The labels "Drag windows to screen edges to tile" and "Tiled windows have margins" come from search snippets only. Apple's page did not show them, so treat them as UNVERIFIED.
- Window tiling stops at the table above. There are no thirds, sixths, two-thirds, or almost-maximize.

**Tahoe 26 and macOS 27: no new tiling**
- The Tahoe 26 guide page (`.../mchl9674d0b0/26/mac/26`) has the same table as Sequoia. I found no mention of thirds, custom layouts, or margins.
- The macOS 27 page, which I read through the generic URL, has the same shortcuts.
- Apple's Tahoe feature overview is a PDF I could not extract. A search snippet says tiling "arrives as a Control Center control". I could not read the PDF to confirm that, so treat it as UNVERIFIED.
- The macOS 27 release notes contain exactly one tiling item: "Window > Move & Resize and Window > Full Screen Tile menus can be used to move, resize, open and save panels that are not displayed as a sheet." (developer.apple.com release notes, macOS 27). They also list a fix: "When you exit a window from fullscreen mode using Mission Control, the window might be lost."
- Let's Suite is a vendor with a stake in this, so weigh it accordingly. Its post (dated 2026-08-25, updated 2026-12-14) says: "Native tiling still offers only halves, quarters, and full screen. Cmd-Tab still switches apps rather than individual windows, and macOS still has no saved window layouts." It also says "window positioning is more consistent across external displays."
- Claims that Tahoe adds expanded snap zones or Stage Manager tiling presets come from the blog macos-tahoe.com and cvibes.com. Treat them as UNVERIFIED. Apple's documentation does not support them.
- I found no Stage Manager changes in the 26 or 27 release notes (UNVERIFIED beyond that). One Moom change is related: Moom 4.5 "can now leave room for Stage Manager, if it's visible and you've enabled Moom's setting" (manytricks.com/moom/help/whatsnew.html, via search snippet).
- The macOS 26 release notes list one known Spaces bug: "If System Settings > Desktop & Dock > Displays have separate Spaces is disabled, WindowServer will crash at login time." Reduce Transparency can also cause "flickering in background windows or the Dock."

## 1. Feature by feature

### WindowManager

| Feature | Native? |
|---|---|
| Halves, quarters, maximize, center, restore | Yes, since Sequoia 15 (shortcuts above) |
| Thirds, two-thirds, sixths, almost-maximize | No |
| Same-shortcut cycling ½ → ⅔ → ⅓ | No |
| Move to next/previous display | No (UNVERIFIED; no such item on Apple's page) |
| Gaps | Partial. It is one on/off margins toggle, not configurable. |
| Snap on drag | Yes, since Sequoia 15 |
| Per-app exclusions | No |
| Saved named multi-window layouts | No (Let's Suite quote above) |

**OS-change risk: accessibility and private APIs**
- I found no Apple deprecation or restriction of the Accessibility API in the 26 or 27 notes. A grep of both notes for AXUIElement and Accessibility found nothing relevant.
- I found no source for `_AXUIElementGetWindow` working or failing on 26 or 27. It is private, so the risk is UNVERIFIED. My search returned nothing on it.
- Measured breakage is real but sits around the Accessibility API, not in a documented change:
  - **Rectangle #1692** (opened 2026-01-14, Tahoe 26.2, still reported on 26.3.1, closed 2026-09-02). Drag-snap stopped while shortcuts kept working. The maintainer said: "I think there was a change in 26.2 that combined with something else running can cause this." The fix was `defaults write com.knollsoft.Rectangle systemWideMouseDown -int 1`. Later he said Electron apps such as VS Code "will commonly stop cooperating" with the Accessibility API, and that out-of-sync Accessibility permissions can be fixed by removing and re-adding the app.
  - **Rectangle #1674** (Tahoe 26.1, still open as of the last comment, 2026-03-05). Dock and screen-frame values go stale after display hot-plug or KVM switching. The maintainer said: "there's some form of caching of screen dimensions macOS side." Restarting the app fixes it.
  - **Loop #830** (26.1 beta 1). A crash in Loop's window animation code ("Loop functions correctly when window animations are disabled"). Beta 2 reportedly fixed it. A user reported breakage again on 26.3.1 in the same closed thread, unconfirmed as related.
  - **Loop #967** (2026-01, 26.2). Moving a window under the cursor failed when "Use macOS window manager when available" was on. It was fixed in dev builds the next day.
  - **AeroSpace #2007** (2026-03-13, 26.3.1). WindowServer kills and relaunches it on screen lock, collapsing windows to workspace 1. It was unanswered at capture time. Ghost windows on the Tahoe betas (#1471, #1979) were partly fixed by 26.0 GM.
- **Conflicts with native tiling:** macOS tiling and third-party snappers can fight over the same drags and shortcuts. One search snippet says the fix is to turn off one of them. UNVERIFIED as a primary source.
- Drag-to-edge on macOS 15+ is a first-party feature. Your snap-on-drag should detect it and tell the user to disable one of the two, or default off.
- **Display-change caching bug (Rectangle #1674):** re-query screen frames on `NSApplicationDidChangeScreenParameters`, and on wake and unlock.

**Competitors on 26 and 27**

| App | Status on 26/27 |
|---|---|
| Rectangle | Works. v2.0 (Sep 2026) notes "Tweaked app icon for macOS 27". Quirks above. |
| Loop | Works with bugs. 1.4.3 pre-release notes "Fix wallpaper capture on macOS 27". Its 1.3.0 note: "macOS Tahoe users: you may encounter some bugs, so try the latest development build". |
| Moom | Works. Version 4.4 has visual updates for macOS 26. Moom 4.5.1 improves "window ordering when restoring layouts on newer macOS versions". |
| Magnet | Its FAQ says some installs "are experiencing issues with accessibility functions after macOS updates" (fix: remove it from the Accessibility list and relaunch). I found no dated 26/27 bug report. |
| AeroSpace | Works with bugs (#2007, #1979). |
| yabai | A search snippet says its wiki lists Tahoe 26.0+, but advanced features need SIP partially off. Per Hammerspoon and yabai-wiki search results, advanced Space features may break per OS release. UNVERIFIED in detail. |

### WindowSwitcher

**Native?**
- Partial. Native Cmd-Tab is per app, not per window (Let's Suite quote above).
- Mission Control and App Exposé exist but are not an Option-Tab window switcher.
- I found nothing in the Tahoe or macOS 27 notes about a new window switcher. A MacRumors forum list mentions "faster window switching", UNVERIFIED.

**OS-change risk: screen recording and permissions**
- ScreenCaptureKit's `SCScreenshotManager` has `captureImage(contentFilter:configuration:)`. Apple's page shows macOS 14.0 as the minimum platform and Mac Catalyst 18.2.
- It also lists `captureScreenshot(contentFilter:...)` and `captureScreenshot(rect:...)`. I could not confirm which macOS version introduced the latter, so treat that as UNVERIFIED.
- **Monthly re-prompt, macOS 15 (Sequoia):** per MacRumors (2024-08-15, search snippet), the system asks monthly: "Allow For One Month". 9to5Mac's headline: "macOS Sequoia will now prompt you monthly (not weekly) for screen recording permissions." I did not fetch the full page.
- **AltTab #6025** (2026-09-11, macOS 26.6.2 and also seen on 27): the system `tccd` process ran out of file descriptors while re-validating the app's signature on every screenshot, and the Screen Recording prompt appeared again. Each screenshot caused about three authorization requests. The maintainer said "there is no fix I can make on this side." Apple DTS replied "If tccd is running out of file descriptors then that's clearly a bug." Apple feedback FB24757092 is filed. Mitigation: coalesce and throttle captures, and cache thumbnails.
- **AltTab on 27** is the main evidence for switcher fragility:
  - #5757: black border or square corners on 27 betas. It was fixed in 11.7.0 (Sep 2026).
  - #6076: the switcher did not appear on 27. AltTab misread an off-screen layer-19 WindowManager window as the Mission Control overlay. It was fixed in 11.8.0.
  - AltTab 11.7.0 also lists "wrong windows listed or focused during Mission Control on macOS 27".
  - An open Stage Manager symptom was reported on 11.7.1.
- **Lesson:** do not infer system gesture or overlay state from window layer numbers.
- **Witch:** version 4.7 (December 2025) says the switcher is "rounder on macOS 26" and the settings open in a popover to work around a macOS preference-pane bug (search snippet). I found no 27 statement for Witch (UNVERIFIED).

**Competitor feature coverage**
- AltTab: window thumbnails, minimized windows, a Spaces filter, and search (search is in AltTab's feature set; I did not verify this from a fetched page).
- Witch: window lists with search.

## 2. New capabilities to adopt

- Add a runtime fallback to Apple's native tiling shortcuts (Fn-Control) or the Window menu items. This works only if the user keeps them enabled, and the Window menu's Move & Resize items can be invoked through menu automation (my inference).
- Re-query display frames and the Dock on display-change, wake, and unlock events. Rectangle #1674 shows macOS caches this.
- Guard against Electron and app-specific Accessibility failures, and detect stale Accessibility trust so you can prompt for a re-grant. Rectangle documents the same fix.
- Budget screenshots: use a single shared capture session, small thumbnails, and caching. This avoids the `tccd` file-descriptor exhaustion in AltTab #6025.
- Handle the monthly Sequoia-and-later re-prompt with a clear in-app message.
- Do not treat WindowManager-layer windows as system overlays (AltTab #6076).
- Consider persisting your workspace-to-window state. AeroSpace #2007 shows WindowServer can kill background apps on lock. The reporter's proposal was to write it to a file and restore it on launch.

## 3. What competitors have that the list lacks

All are not native in macOS 26 or 27, per the Apple pages above.
- **Custom zone layouts (FancyZones-style):** MacsyZones, BentoBox, RectZones, and MacZones are described in directory pages and vendor sites (snippet only; UNVERIFIED claims). BetterTouchTool also has custom snap areas.
- **Saved layouts that trigger on display connect or disconnect:** Rectangle Pro, per its own page text in search results. This also covers launching closed or minimized apps.
- **Cursor gestures and per-app settings:** Rectangle Pro, per a directory listing.
- **Tiling window managers:** AeroSpace and yabai (virtual workspaces, auto-tiling).
- **Not found in any source I fetched:** focus-window-by-direction, always-on-top, per-display layouts, window thumbnails in the Dock or app switcher, and window-title search. Treat these as UNVERIFIED gaps rather than confirmed competitor features.

## 4. Sources

- https://support.apple.com/guide/mac-help/mchl9674d0b0/15/mac/15 (Sequoia tiling, no date shown)
- https://support.apple.com/guide/mac-help/mchl9674d0b0/26/mac/26 (Tahoe tiling, no date shown)
- https://support.apple.com/en-us/guide/mac-help/mchl9674d0b0/mac (macOS 27 tiling, copyright 2026)
- https://developer.apple.com/documentation/macos-release-notes/macos-26-release-notes
- https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes
- https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager
- https://www.macrumors.com/2024/06/12/macos-sequoia-window-tiling/ (2024-06-12)
- https://www.macrumors.com/2024/08/15/macos-sequoia-screen-recording-app-permissions/ (search snippet only)
- https://9to5mac.com/2024/08/14/macos-sequoia-screen-recording-prompt-monthly/ (search snippet only)
- https://github.com/rxhanson/Rectangle/issues/1692
- https://github.com/rxhanson/Rectangle/issues/1674
- https://github.com/rxhanson/Rectangle/releases
- https://github.com/MrKai77/Loop/issues/830
- https://github.com/MrKai77/Loop/issues/967
- https://github.com/MrKai77/Loop/releases
- https://github.com/lwouis/alt-tab-macos/issues/5757
- https://github.com/lwouis/alt-tab-macos/issues/6025
- https://github.com/lwouis/alt-tab-macos/issues/6076
- https://github.com/lwouis/alt-tab-macos/releases
- https://github.com/nikitabobko/AeroSpace/discussions/2007
- https://github.com/nikitabobko/AeroSpace/discussions/1471
- https://www.lets-suite.com/blog/macos-27-window-management (vendor)
- https://magnet.crowdcafe.com/faq.html (snippet only)
- https://manytricks.com/moom/help/whatsnew.html (snippet only)
- Search results only, not fetched: manytricks.com/witch (Witch 4.7), github.com/capitanbarbosa/MacPowerZones, maczones.app, rectzones.app, macoswm.com/wm/rectangle-pro