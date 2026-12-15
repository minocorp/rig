# Research report: input devices and small macOS tweaks (macOS 26/27)

The test machine runs macOS 27.3. Dates are 2026 unless noted. The tags `[A]` primary Apple, `[P]` press, `[G]` GitHub or competitor, and `[F]` forum are used inline. URLs are listed in section 4.

**Caveat that affects everything.** The macOS 27.3 permission change is the biggest OS-change risk for this suite. I found no Apple primary source for it. The evidence is press ([P] MacRumors, TidBITS), developer blogs, and one Apple Developer Forums thread. I could not fetch the Apple forum thread (HTTP 429), so those details come from search snippets.

## 1. Per-feature findings

### InputControl

**Mouse-only reverse scroll**
- Native: **no**.
  - Apple's Mouse page says only "Natural scrolling: Move the contents of a window in the same direction as your fingers." [A, S1]
  - Several 2026 guides still describe one shared preference. A MacRumors thread says macOS treats natural scrolling as one global setting [P/F, S12]. These are third-party, so I mark this UNVERIFIED for 27.3 on Apple's side; test on the 27.3 machine.
- OS-change risk: none found.
- Competitors:
  - Scroll Reverser: 2.1.1 shipped 2026-11-04. Its notes say a "system freeze" bug could block all keyboard and mouse events if the executable was replaced while running. [G, S6]
  - LinearMouse: v0.13.0 shipped 2026-11-15 and v0.14.0-beta.1 on 2026-12-02, so it is active. [G, S5]
  - Mos: 4.4.1 is the latest. Its notes mention only "Adapted visual style for macOS 26" and LaunchPad fixes on macOS 26+. Nothing mentions macOS 27. [G, S9]
  - SteerMouse: 5.8 (2026-09-09) lists macOS 27 support. It does not work with Magic Mouse or Magic Trackpad. [G, S10]

**Scroll speed multiplier**
- Native: **partial**.
  - Apple documents scroll speed under Accessibility > Pointer Control > Mouse Options, per device, with no multiplier. [A, S2]
  - The Apple page text I fetched is: "Adjust how quickly content moves when you scroll."
- OS-change risk: none found.
- Competitors: LinearMouse and Mos do this, with the same status as above.

**Smooth scrolling for wheel mice**
- Native: **no**.
- OS-change risk: Mos issue #807 reports that on Tahoe 26.1 (25B78) "scrolling stops working globally" with smooth scrolling on. It is open, and a commenter says the 4.0 beta works. [G, S11]
- Competitors:
  - LinearMouse issue #1511 is titled "Smooth Scrolling does not work correctly in fullscreen games" (2026-11-13). [G, S5]
  - Two smoothing tools running together feel "mushy" (hiritikk/smoothscroll README, a search-result summary). [G]

**Disable pointer acceleration (linear)**
- Native: **yes**.
  - Apple says of the Advanced option: "When this option is turned on, the pointer moves more quickly for fast mouse movements." [A, S1]
  - The page I fetched appears to be the macOS 27 guide, an inference from its version selector. I could not establish a "since version" from Apple. A third-party guide says the switch has been in the same place since Sequoia (UNVERIFIED).
- OS-change risk:
  - LinearMouse issue #1004: after the Sonoma to Tahoe upgrade, pointer speed has no effect on Magic Mouse and trackpad. A commenter says Apple blocks changes to the `HIDPointerResolution` property on Magic devices. A CursorSense FAQ is cited: "Magic Trackpad does not support sensitivity changes in macOS Sequoia or later." [G, S13]
  - The issue is open. Karabiner-Elements virtualizing the mouse was one user's cause.
  - Another user's partial workaround: turn acceleration off, then run `defaults write -g com.apple.mouse.scaling X`. [G, S13]
  - LinearMouse #1528: "pointer acceleration becomes inactive if screen saver activates." [G, S5]
- Competitors: LinearMouse, SteerMouse. Third-party mice are reportedly unaffected by the Magic-device problem.

**Side buttons to back/forward**
- Native: **no**.
- OS-change risk: none found.
- Competitors:
  - SensibleSideButtons: 1.0.9 shipped 2026-09-17. It restored minimum macOS 10.11 and was recompiled for Apple Silicon "for Xcode 26". It has no macOS 27 claim. [G, S7]
  - LinearMouse and SteerMouse do this too.

**Middle button to Mission Control**
- Native: **no** (UNVERIFIED; I found no Apple source for a native setting).
- Competitors: LinearMouse, SteerMouse, and Karabiner (via `consumer_key_code`/Mission Control keys).

**Hyper key (Caps Lock to ⌃⌥⇧⌘, tap = Esc)**
- Native: **partial**.
  - Modifier Keys can remap Caps Lock to Control, Option, Command, Escape, or No Action. Apple's text: "choose the action you want performed when you press the key, or choose No Action", with Control as the example. [A, S3]
  - Apple's page does not list every action. Hyper (all four modifiers) and tap-vs-hold are not native.
- OS-change risk:
  - The feedthejim/hyperkey README says Karabiner "broke on macOS 26.4 beta" and uses `hidutil` plus IOKit seizing of external keyboards on macOS 26+ (a search-result summary; I did not fetch the page). [G]
  - The macOS 27.3 permission gating (section 2) applies to taps that observe keys or post events.
- Competitors:
  - Karabiner-Elements: v17.0.0 (2026-11-26) adds macOS 27 UI fixes. After upgrade, "enable Karabiner-Elements Privileged Daemons v3 under Background App Activity". [G, S8]
  - Karabiner's beta notes: "Caps Lock in `to.modifiers` now affects only matching in later rules." [G, S8]
  - Karabiner v16.3.0 fixed stuck modifiers when "CGEventTap fallback" is enabled. [G, S8]
  - indiemaze/hyperkey: "Tap Caps Lock to send F19", needs Accessibility, macOS 13+, with no Tahoe mention on its page. [G, S14]

**Per-app input source**
- Native: **partial**.
  - "Automatically switch to a document's input source" (System Settings > Keyboard > Input Sources > Edit) assigns a source to a document, per document. It is not per app, and not rule-based. [A, S4]
  - A separate toggle lets Caps Lock switch to and from the last-used Latin source. This is the Korean-relevant one. [A, S4]
  - Apple's page does not mention an indicator near the cursor. It does say that Control+Space shows all sources "displayed close to where you're typing". [A, S4b]
  - The Sonoma-era cursor indicator claim in the brief is UNVERIFIED by an Apple page I could open.
- OS-change risk, `TISSelectInputSource` with CJK:
  - Karabiner issue #1602 documents that `TISSelectInputSource` "sometimes fails to switch some CJKV input sources". The maintainer's explanation (2020): "works properly for text area of the own app", but not for other processes. [G, S15]
  - A Jan 2026 comment says macism was "most reliable" after upgrading to Tahoe. [G, S15]
  - macism PR #35 (merged 2026-10-21) measured on macOS 26.7.1: with TISSelectInputSource from a background process, the menu bar changes but typing stays Latin. Typing immediately after exit worked 0 of 10 times before the fix and 10 of 10 after. The fix messages the focused app's TSM port. [G, S16]
  - Two other projects (LangSwitcher, InputSwitcher) work around it by sending F18 or by a brief focus change. The Hammerspoon IMKit work reached the same conclusion in Dec 2026. These are search-result summaries; I did not fetch the pages. [G]
  - Input Source Pro issue #92: a Vivaldi freeze on macOS 26 caused by an IMKInputSession deadlock triggered by source switching. It is open. [G, S17]
  - LinearMouse fixed a memory leak on every input-source change (beta.7, 2026-11-11). [G, S5]
- Competitors: Input Source Pro has betas on 2026-12-12 (beta-1245), so it is active. [G, S17]

**Input-source change HUD**
- Native: **partial**.
  - Control+Space shows a small indicator near the typing position (Apple). [A, S4b]
  - A persistent change HUD is not documented in Apple's pages I fetched. UNVERIFIED beyond that.
- Competitors: Input Source Pro.

### MacOSTweaks

**⌘Q guard**
- Native: **no** (UNVERIFIED claim to the contrary).
  - The QuitProtect README says: "on macOS 26 (Tahoe) and later, use System Settings → Menu Bar, which provides this natively." [G, S18]
  - Apple's Menu Bar pane is about icon visibility, and I found no Apple source for a hold-to-quit option. I could not confirm this. The test machine would settle it in 30 seconds.
  - The only native route is per-app Quit remapping in Keyboard > App Shortcuts (Still Dock guide). [G]
- Competitors:
  - CommandQ: Homebrew lists 3.0.1, last updated June 2022. Tahoe compatibility is UNVERIFIED. [G]
  - SlowQuit: source targets "macOS 12 and later", with an empty Releases section. Tahoe and macOS 27 are UNVERIFIED. [G, S19]
  - QuitProtect is a newer double-press or hold alternative. [G, S18]

**Finder cut/paste with ⌘X/⌘V**
- Native: **partial**.
  - Native move is ⌥⌘V: "Move the files in the Clipboard from their original location to the current location." Apple page dated Sept 14, 2026. [A, S20]
  - There is no ⌘X cut for files.
- OS-change risk: the ⌘X path needs control over Finder, which is covered by the macOS 27 permission change.
- Competitors: Command X requires macOS 26 or later. Its access setting is named "System & App Protection Override" on 27.3 and later, "Device Control and Data Access" on 27.0 to 27.2, and "Accessibility" on 26 and earlier. [G, S21]

**Return opens items in Finder**
- Native: **no** (UNVERIFIED).
  - Apple's shortcut page does not list Return as rename; the fetch reported it as "not listed". [A, S20]
  - Return renames in Finder by long-standing behavior, but I did not verify it from an Apple page.

**Delete key to Trash in Finder**
- Native: **partial**.
  - The native shortcut is ⌘Delete: "Move the selected item to the Trash." [A, S20]
  - A bare Delete is not native.

**Copy path shortcut in Finder**
- Native: **UNVERIFIED**.
  - Apple's page does not list ⌥⌘C for a pathname [A, S20].
  - Finder's Edit menu with Option held shows "Copy as Pathname" from memory only.

**Quit app when last window closes**
- Native: **no**.
- Competitors:
  - Swift Quit: I could not find a page (the GitHub URL I tried returned 404). UNVERIFIED.
  - A "Close windows when quitting an app" setting exists in Desktop & Dock. It is a different feature, and the Apple page I fetched did not list it.

**Hide desktop icons**
- Native: **yes**.
  - Desktop & Dock > Show Items: "On Desktop: Show items on the desktop." and "In Stage Manager: Show items on the desktop when Stage Manager is turned on." [A, S22]
  - One search summary says the two checkboxes are separate, so both may need changing. The Apple text only describes each one.
- OS-change risk: none found.

**Keyboard cleaning lock**
- Native: **no**. Multiple 2026 guides say there is no built-in mode (Mole.fit, Raycast guide). [G/P]
- OS-change risk:
  - Raycast's Clean Keyboard has a "Lock Fn / function row keys" setting on macOS 26+ (a search summary). [G]
  - KeyboardCleanTool v9 needs macOS 13+. A BetterTouchTool forum report from macOS 26.0.1: it kept grabbing the spacebar after being turned off. It may be fixed in v7, which I could not confirm. [G]
- Competitors: KeyboardCleanTool, Raycast Clean Keyboard, and the open-source Cleaning Mode.

**Eject all external disks; empty Trash shortcut; hide other apps**
- Not researched in depth.
  - Hide others is ⌥⌘H, which I believe is native; this is unverified.
  - Eject-all, and a native empty-Trash shortcut (⇧⌘Delete) are UNVERIFIED.

## 2. New macOS 26/27 capabilities and risks to adopt

- **Permissions in 27.3 (high impact, press/secondary only).**
  - The old Accessibility list is split into "System & App Protection Override" and a narrower "Accessibility" (MacRumors 2026-11-16, TidBITS 2026-12-08). [P, S23, S24]
  - On 27.0 to 27.2 it was called "Device Control and Data Access". [G, S21]
  - TidBITS says the override is for apps that "see every window and app, including ones in the background, and capture every keystroke", and "all app permissions previously granted by users will remain in effect". [P, S24]
  - Command X says a menu-bar indicator shows while an app controls another app and "cannot be turned off". [G, S21]
  - The suite's onboarding, deep links, and permission strings must handle all three names.
- **Event taps.**
  - Developer reports say `CGEvent.tapCreate` can succeed on macOS 27 without Input Monitoring, but WindowServer then delivers no events. The fix they use: check `CGPreflightListenEventAccess()` and confirm a baseline event arrives. [G, S25]
  - A forum post on 27.3 beta 2 claims a default tap could not read or modify events. I could not fetch it to verify. [F, S26]
  - Taps are also disabled by secure input (the lock screen) and must be re-enabled on `kCGEventTapDisabledByUserInput`. [G, Deskflow #10296]
  - Scroll Reverser's freeze bug shows a tap process must not outlive its binary.
- **Per-target Accessibility trust.** `kAXTrustedCheckOptionTargetBundleIdentifier` is a new option in the 27.3 AX APIs (Recall.ai). The article does not mention CGEventTap or CGEventPost. [G/P, S27]
- **Carbon hotkeys.**
  - Sequoia's rule: `RegisterEventHotKey` needs "at least one modifier that is not shift or option", an "intentional change" to limit keylogging. [A forum, S28]
  - Apple later wrote: "This issue has been addressed in macOS 15.2 Beta 2 (Build: 24C5073e)." That is a beta build, and a Nov 2025 user says it regressed. UNVERIFIED for 26 and 27. [A forum, S28]
  - Test Option-only and Shift-only hotkeys on 27.3.
- **Sandboxed or CJK input.** Use the TSM-port approach from macism PR #35. [G, S16]

## 3. Features competitors offer that this list lacks (and are not native)

- LinearMouse: per-app, per-device profiles; hold-to-scroll; auto-scroll; focus-follows-mouse; and Logitech support. [G, S5]
- Scroll Reverser: per-device vertical and horizontal reversal. [G, S6]
- Karabiner: `set_caps_lock_led`, and chained remaps and device profiles. [G, S8]
- Command X and QuitProtect: undo of a pasted move (Command X; I only verified that it does cut and paste) and a configurable quit-guard.
- Raycast Clean Keyboard: a timed lock, with optional function-row lock.

## 4. Sources

- S1 https://support.apple.com/guide/mac-help/mouse-settings-mh29222/mac (copyright 2026; no page date)
- S2 https://support.apple.com/guide/mac-help/mchlp1138/mac
- S3 https://support.apple.com/guide/mac-help/change-the-behavior-of-the-modifier-keys-mchlp1011/mac
- S4 https://support.apple.com/guide/mac-help/mchl84525d76/mac
- S4b https://support.apple.com/guide/mac-help/use-the-input-menu-mchlp1406/mac
- S5 https://github.com/linearmouse/linearmouse/releases
- S6 https://github.com/pilotmoon/Scroll-Reverser/releases
- S7 https://github.com/archagon/sensible-side-buttons/releases
- S8 https://github.com/pqrs-org/Karabiner-Elements/releases
- S9 https://github.com/Caldis/Mos/releases
- S10 https://plentycom.jp/en/steermouse/download.php
- S11 https://github.com/Caldis/Mos/issues/807
- S12 https://forums.macrumors.com/threads/how-to-set-natural-scrolling-for-mouse-and-trackpad-independently.2396187/
- S13 https://github.com/linearmouse/linearmouse/issues/1004
- S14 https://github.com/indiemaze/hyperkey
- S15 https://github.com/pqrs-org/Karabiner-Elements/issues/1602
- S16 https://github.com/laishulu/macism/pull/35
- S17 https://github.com/runjuu/InputSourcePro/issues
- S18 https://github.com/PerpetualBeta/QuitProtect
- S19 https://github.com/lbenicio/slowquitapps
- S20 https://support.apple.com/en-us/102650 (published Sept 14, 2026)
- S21 https://sindresorhus.com/command-x
- S22 https://support.apple.com/guide/mac-help/change-desktop-dock-settings-mchlp1119/mac
- S23 https://www.macrumors.com/2026/11/16/macos-27-3-full-desk-access/
- S24 https://tidbits.com/2026/12/08/macos-27-3-makes-powerful-app-permissions-scarier-and-more-confusing/
- S25 https://github.com/arnon-innovation/mac-mouse-controller/issues/9
- S26 https://developer.apple.com/forums/thread/857997 (not fetched)
- S27 https://www.recall.ai/blog/ax-app-access
- S28 https://developer.apple.com/forums/thread/763878

The Apple shortcut page (S20) and the pointer-acceleration page (S1) are the most useful for deciding which tweaks to drop as native. Nothing was edited.