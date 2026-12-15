# Screen capture and clipboard on macOS 26/27: native coverage, OS-change risk, competitors

Research date: 2026-12-15. I did not search for the suite's own name. UNVERIFIED means I found no Apple primary source. Several claims below rest on third-party blogs, and I flag those.

## 1. Feature-by-feature

### ScreenCapture

**Area and full-screen screenshots, annotation, quick-access overlay, cursor toggle**
- **Native?** Yes. The Screenshot app (⇧⌘5) has long covered these. I did not fetch Apple's screenshot page, so cursor toggle and the overlay are UNVERIFIED here.
- **OS-change risk:** Low. CleanShot's changelog lists fixes for Tahoe and Golden Gate area and window screenshots: "Fixed bug with area screenshots on macOS Tahoe Beta" (4.8.2). It also lists "Fixed issues with Capture Text (OCR) on macOS 27" (5.0.2, 26 Oct 2026).
- **Competitors:** CleanShot X 5.0.5 (10 Dec 2026) says "Improved compatibility with macOS 27.3" (cleanshot.com/changelog). Shottr 1.10 says "Some menu icons are no longer hidden on macOS 27" (shottr.cc/newversion.html). Snagit needs 2026.3.3 or newer on macOS 27 (TechSmith support). Xnapper: nothing found for macOS 27 (UNVERIFIED).

**Scrolling (long) capture**
- **Native?** No. I found no Apple source for it. Only vendor blogs say it is absent in macOS 26 and 27, so "no" is UNVERIFIED by Apple. Safari Web Inspector can capture a full web page, but nothing else is native.
- **OS-change risk:** Auto-scroll depends on synthesized input. Shottr's changelog v1.9 says "On the computers affected by macOS scrolling capture issue, the app should deploy a workaround", and "Shottr now uses a workaround when macOS blocks its request to activate on hotkey." A CleanShot review on 27.2.1 says Auto-Scroll "needs Device Control and Data Access permissions" (en.wadadigitallab.com/blog/cleanshot-x-review). That is a second permission on top of Screen Recording.
- **Competitors:** CleanShot X and Shottr (1.9.3 targets macOS 27) both do it and are still shipping fixes. Shottr's FAQ says scrolling capture works poorly in Terminal, VS Code and Finder Columns view (search snippet only, page not fetched).

**OCR "copy text from area"**
- **Native?** Partial.
  - Live Text works in Preview, Photos, Quick Look, Safari and the screenshot markup view. Apple's Preview guide: "Hover over the text and drag to select it", then Control-click and choose Copy Text (support.apple.com/guide/preview/interact-with-text-in-a-photo-prvw625a5b2c/mac, undated).
  - Visual Intelligence arrived on the Mac in macOS 27. MacRumors, 17 Sep 2026: "Visual Intelligence is now available on the Mac. Simply press Shift-Command-Space to select something onscreen." AppleInsider, 12 Jun 2026, gives ⇧⌘6 or an icon in the ⇧⌘5 toolbar. That article does not mention text copy or OCR.
  - So there is no native "drag an area and copy its text straight to the clipboard" flow. I could not confirm this beyond those two articles (UNVERIFIED).
- **OS-change risk:** Vision itself is not reported as changed. CleanShot had to fix its OCR on macOS 27 (5.0.2), so third-party OCR flows can break.
- **Competitors:** CleanShot "Capture Text" has added OCR languages on Tahoe (4.8.4). Shottr OCR has line-break removal (1.7).

**Screen color picker (HEX/RGB)**
- **Native?** Partial. Digital Color Meter has guides for macOS 27 and 26. It samples pixels, supports an aperture size, and copies as text with ⇧⌘C or as an image with ⌥⌘C (support.apple.com/guide/digital-color-meter/welcome/mac). The guide says "View > Display Values" changes the value format. HEX output specifically is UNVERIFIED.
- **OS-change risk:** None found. A picker built on screen capture still needs Screen Recording permission.
- **Competitors:** Shottr and CleanShot include pickers (not verified on 26/27).

**Pixel ruler / measure**
- **Native?** No. I found no Apple source for a native pixel ruler (UNVERIFIED).
- **Competitors:** Shottr is known for rulers (not verified here).

**Area screen recording to MP4/MOV/GIF with optional system audio (SCStream)**
- **Native?**
  - Area recording and the ⇧⌘5 toolbar already existed.
  - "Record Selected Window" is "available in macOS Tahoe 26 or later", and SDR/HDR capture format is also 26 or later.
  - System audio is macOS 27 only. Apple, dated 14 Sep 2026: "To record system audio with the screen recording in macOS 27 Golden Gate or later, choose Include System Audio." On macOS 26 the toolbar offers only a microphone (support.apple.com/en-us/102618).
  - Native recordings are MOV. GIF output is not mentioned (UNVERIFIED).
- **OS-change risk:** The Sequoia monthly re-prompt is real. Macworld, 16 Aug 2024: Sequoia beta 2 "gives the option to allow the screen recording app to have permission for one month", after a weekly cadence in beta 1. The same article says Apple offered no way to make permission permanent.
  - Apple's page still says to review the list monthly (support.apple.com/guide/mac-help/screen-recording-privacy-settings-mchld6aa7d23).
  - The panel is now named "Screen & System Audio Recording". Per the Apple page, an app can be allowed audio only.
  - A macOS 27 permission change is UNVERIFIED. The only source is macworld.info, a self-described unaffiliated site (17 Sep 2026) whose own claims are uncited.
  - Apple Developer Forums report, via a GitHub issue: "Tahoe still prompts for permission and still allows the executable to capture the screen once permission is granted" (github.com/trycua/cua/issues/870, Jan–Mar 2026). That issue's actual cause was a VM compositor bug. A commenter said a display-level SCContentFilter worked better than window-level capture on Tahoe (anecdotal).
- **SCContentSharingPicker:** I did not fetch Apple's documentation. Press and forum snippets say developers were told to use the system picker to avoid the re-prompts, and one developer still saw warnings with plain ScreenCaptureKit (UNVERIFIED).
- **Competitors:** CleanShot records computer audio without drivers ("no longer requires additional drivers", 4.6). It still ships updates for 27.3. Its changelog never mentions ScreenCaptureKit.

**Floating pinned screenshot**
- **Native?** No. I found nothing (UNVERIFIED).
- **Competitors:** CleanShot and Shottr offer it (not verified here).

### Clipboard

**History (text, URL, color, image, files), search, pinning, filters**
- **Native?** Partial. Spotlight clipboard history started in macOS 26.
  - Open it with ⌘Space then ⌘4. First use asks to "Allow" Clipboard results, and Apple warns: "Sensitive information may appear on the Clipboard." You can search, copy an item again, and use More then Clear History (support.apple.com/guide/mac-help/search-your-clipboard-history-mchl40d5b86b/mac). That page does not cover retention, item types, pinning or the default.
  - Retention: before 26.1 it was "up to eight hours". MacRumors, 4 Nov 2025: 26.1 adds "three options – 30 minutes, 8 hours, or 7 days" and a "Clear Clipboard History" button. Vendor blogs say the same options exist on 27.
  - Pinning: a vendor blog says "Nothing to pin" and "No filter by source app" (dev.to/typefire, Nov 2025). Item types and the default on/off state are UNVERIFIED. One MacRumors commenter reported 1Password copies were not recorded.
  - I found no sourced macOS 27 change to this feature.
- **OS-change risk:** Low for a third-party manager. The native feature is basic.
- **Competitors:**
  - Raycast: v2.14 (27 Nov 2026) "Raycast now asks for and walks you through the new app protection permission in macOS 27.3". Its clipboard fixes continue through v2.16 (11 Dec 2026).
  - Alfred: 5.7 "ready for macOS 26 Tahoe" (15 Sep 2025). 5.8 (11 Sep 2026) has tweaks for macOS 27.
  - Pastebot 3 (July 2026) requires macOS 26 or later. It has a blacklist ("Add apps to the Blacklist and Pastebot will never store what you copy from them"), filters, stacks and a Shift-Command-V quick paste.
  - Maccy: no macOS 27 break seen, apart from a Control-click toggle bug fixed in master (issue #1560, closed 6 Oct 2026).
  - Paste: I found no confirmation of macOS 27 compatibility (UNVERIFIED). PastePal's docs say its paste-signal permission now sits under "Device Control and Data Access".

**Paste as plain text hotkey**
- **Native?** Yes, in the sense that Paste and Match Style (⌥⇧⌘V) exists. I did not verify it in this research, so treat it as UNVERIFIED.

**Auto-paste by synthesizing ⌘V (Accessibility)**
- **Native?** No. The Maccy author: "Maccy only needs it for simulating Cmd+V key combination, since macOS has no API to paste clipboard contents" (news.ycombinator.com/item?id=50755760).
- **OS-change risk: HIGH (the largest finding).**
  - macOS 27.0 renamed Accessibility to "Device Control and Data Access", and 27.3 splits it into "System & App Protection Override" and "Accessibility". MacRumors, 16 Nov 2026: "Users will pick the requesting app from a list", a menu bar indicator shows when one app controls another, and "Permissions granted before macOS 27.3 remain in effect."
  - The same article says known apps keep their current experience without an entitlement for now, and that entitlement details are "coming soon".
  - Third-party reporting says 27.3 shows an alarming warning even for narrow uses. Snippety's developer: "starting with 27.3, users will be informed that my app will be able to access their bank accounts."
  - Maccy issue #1306 (26.5.2, Aug 2026) says ⌥V paste behavior is hard to implement. There are also reports of auto-paste that stopped working after OS updates.
- **Competitors:** All depend on this permission. Raycast v2.16 (11 Dec 2026): "Fixed snippets not expanding right after you granted Accessibility access."

**Strip URL tracking parameters; exclude apps; record source app**
- **Native?** No for the first. Pastebot's blacklist covers app exclusion.
- **OS-change risk:** None found. For exclusion, the nspasteboard.org markers (for example 1Password's concealed type) are the convention, per the clipboardai.app page. That page is a vendor blog.

**Change detection by polling changeCount; pasteboard privacy**
- The facts below are mostly from third-party summaries. The Apple documentation pages returned 404, so Apple's own wording is UNVERIFIED.
- **The API exists.** `NSPasteboard.accessBehavior` ships from macOS 15.4. Michael Tsai, 12 May 2025, quotes Apple's notes: it "adds an accessBehavior property to determine if programmatic pasteboard access is always allowed". The same notes say "The system shows the alert only if the pasteboard access wasn't a result of someone's input."
- **Is the alert enforced?** I found no confirmation that macOS 26 or 27 shows it by default.
  - The clipboardai.app page says Apple's AppKit notes "still describe the user-facing alert as an upcoming feature". It also says Apple's macOS 26 Privacy and Security guide lists no Pasteboard category.
  - A comment on Tsai's post (dated 8 Dec 2026) cites the 27.2 beta 2 release notes as saying the developer-preview default "is deprecated and no longer offers any functionality". That is a commenter, not a primary source.
  - A GitHub probe on macOS 15.7.7 (myn/deskhopplus#41) polled changeCount every 200 ms and read on change with no alert. It found `accessBehavior` reading alwaysAllow. It tested neither 26 nor 27, and it did not test a sandboxed app.
  - PastePal's docs say "Starting with macOS 15.4, macOS asks before an app reads the clipboard in the background", with a setting under "Paste from Other Apps". That is a vendor claim, uncorroborated by Apple.
- **Does changeCount polling prompt?** Not documented. Clipboardai.app labels it "Not documented". The same page notes that `changeCount` "tells an app that something changed, not what it is." The alert, if it ever ships, would most likely fire on reading content, not on reading the count.
- **detectPatterns:** It is described as reading "without notifying the person using the app". Nobody tested it (the GitHub probe could not build it).
- **Competitors:** Raycast's macOS changelog mentions no pasteboard permission. Maccy's author says pasteboard reads need no extra permission, and another commenter agrees. On macOS 27, Maccy and Alfred show no pasteboard-prompt reports I could find.
- **Related:** The macOS 26.4 Terminal "paste protection" is a Terminal-only warning using a private source-app API. It does not restrict third-party pasteboard reads (Tsai, 3 Apr 2026).

## 2. New capabilities to adopt

- **macOS 27 system audio in Screenshot.** Apple's own recorder now has it, so a third-party recorder's selling point shrinks. Differentiate on GIF output, area presets and the quick overlay.
- **"Record Selected Window" and HDR/SDR capture format** (macOS 26 or later). Match these.
- **`NSPasteboard.accessBehavior`** (15.4 or later). Read it at launch and tell the user if the state is "ask" or "alwaysDeny". Avoid reading content when only the count changed. Polling `changeCount` alone looks safest, but this is not documented.
- **Plan for the 27.3 permission split.**
  - Request the Accessibility entitlement when Apple publishes details ("coming soon").
  - Make the app work when the permission is missing. Offer a copy-only mode, which is what Spotlight does.
  - Tell the user what the permission is for before the prompt. Raycast now "walks you through" it.
- **SCContentSharingPicker for permission-light capture.** Verify it against Apple's current documentation first (UNVERIFIED).
- **Screenshot-triggered Shortcuts automations** (new in macOS 27 per MacRumors): "Shortcuts automations can now be triggered simply by taking a screenshot or receiving a notification." Consider exposing your own captures to Shortcuts.

## 3. Competitor features missing from the list (not native)

- **Auto-scroll capture and manual stitching:** CleanShot, Shottr.
- **Pinned and floating screenshots:** CleanShot.
- **Clipboard rules and automation:** Pastebot smart pastebins, stackable filters, stack-paste (⌃⌘V), a CLI and Shortcuts support. Raycast adds AI search and pin tools.
- **Clipboard retention over 7 days:** Raycast offers 1 day to 3 months free and longer on Pro. Alfred offers 24 hours to 3 months. Pastebot holds up to 1,500 clippings.
- **iCloud sync of clips** (Pastebot, Paste).
- **Universal Clipboard capture options** (Raycast v2.7, Alfred 5.0.6).
- **Social screenshot backgrounds:** Xnapper, whose main product is beautified screenshots (details not verified on 26/27).
- **A source-app filter in clipboard search.** The native Spotlight view lacks one, per a vendor blog.

## 4. Sources

- support.apple.com/en-us/102618 (14 Sep 2026)
- support.apple.com/guide/mac-help/search-your-clipboard-history-mchl40d5b86b/mac
- support.apple.com/guide/mac-help/screen-recording-privacy-settings-mchld6aa7d23
- support.apple.com/guide/digital-color-meter/welcome/mac
- support.apple.com/guide/preview/interact-with-text-in-a-photo-prvw625a5b2c/mac
- macrumors.com/2025/11/04/more-spotlight-clipboard-settings-macos-26-1/
- macrumors.com/2026/09/17/new-features-changes-macos-27/
- macrumors.com/2026/11/16/macos-27-3-full-desk-access/
- appleinsider.com/inside/macos-27/tips/how-to-use-visual-intelligence-on-macos-golden-gate-and-when-its-worth-it (12 Jun 2026)
- mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/
- mjtsai.com/blog/2026/04/03/macos-26-4-paste-protection/
- macworld.com/article/2429205/macos-sequoia-requires-regular-permission-checks-when-using-certain-apps.html (16 Aug 2024)
- news.ycombinator.com/item?id=50755760
- github.com/p0deje/Maccy/issues/1306 and /1560
- github.com/myn/deskhopplus/issues/41
- github.com/trycua/cua/issues/870
- cleanshot.com/changelog
- shottr.cc/newversion.html
- alfredapp.com/changelog/v5/
- raycast.com/changelog/macos
- tapbots.com/pastebot/
- support.techsmith.com/hc/en-us/articles/219910027
- docs.indiegoodies.com/pastepal/Mac/features/paste-from-other-apps
- clipboardai.app/blog/articles/mac-paste-permission-prompt (vendor)
- dev.to/typefire/macos-tahoe-has-clipboard-history-now-heres-what-it-keeps-and-what-it-doesnt-5d87 (vendor)
- en.wadadigitallab.com/blog/cleanshot-x-review (review)
- macworld.info/article/macos-27-apps-keep-asking-permissions/ (low reliability)

Fetches that failed: Neowin (HTTP 403), the developer.apple.com NSPasteboard pages (404), and the macOS 26 and 27 developer release notes (empty body).