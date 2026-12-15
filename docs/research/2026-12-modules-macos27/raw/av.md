# macOS 26/27 audio and displays: native coverage, OS-change risk, competitors

**Evidence quality.** Apple's developer release-note pages and the Core Audio taps doc came back with no body text when fetched, so I have no Apple primary source for API changes. Everything about OS changes comes from competitor changelogs, GitHub issues and press. Claims marked (snippet) come from a search-result summary, not a fetched page. Page dates are given where the page showed them.

## 1. Per-feature findings

### AudioControl

**Device switching and master volume**
- **Native?** Yes, long-standing.
  - Apple's Sound page (covers Golden Gate 27 and Tahoe 26, © 2026) says "Select the device you want to use for sound output" and has an input-device list, mute, balance and an input level meter.
  - Source: support.apple.com/guide/mac-help/change-sound-settings-on-mac-mchl9777ee30/mac
- **OS-change risk:** None found.
- **Competitors:** SoundSource has output and input shortcuts ("Set as System Output" / "Set as System Input").

**Global mic-mute hotkey, HUD, menu bar icon**
- **Native?** No. I found no system mic-mute hotkey in the sources I fetched. This is absence of evidence, not a verified negative.
- **OS-change risk:** The HUD itself is the problem. In macOS 26 the native volume/brightness OSD changed, and third-party apps lost access to it.
  - MonitorControl maintainer, Jul 31, 2025: "MonitorControl won't be able to use the native OSD any longer on Tahoe." (github.com/MonitorControl/MonitorControl/issues/1778)
  - A user reported the `EnableSystemBanners` defaults workaround does not work on the macOS 27 beta or Golden Gate (discussions/1873).
  - Lunar v6.9.2, Oct 8, 2025: "the native OSD doesn't work anymore there" (lunar.fyi/changelog).
  - Use your own HUD window, not the system OSD.
- **Competitors:** SoundSource 6.2.0 (Nov 11, 2026) added a "volume banner" that "matches system style on macOS 26+". AirBuddy 3 has an Action HUD.

**Bluetooth mic lock**
- **Native?** No.
  - Apple gives only a manual choice under System Settings > Sound > Input (snippet, macos-tahoe.com).
  - NoMicSwitch README: "macOS has no API to lock the default input device." It reverts changes in under 100 ms using listeners on `kAudioHardwarePropertyDefaultInputDevice`.
  - Apple partly mitigates the quality drop: "On macOS 15 or newer with recent AirPods Pro 2 or AirPods 4 firmware, some apps can keep 48 kHz in headset mode." The README says Teams and Chrome still degrade in 2026.
  - Source: github.com/marks-zyz/NoMicSwitch (tested on 26.6.2).
  - Studio-quality AirPods recording shipped with iOS 26 and macOS Tahoe 26 on AirPods 4 and AirPods Pro 2. It covers "Camera app, Voice Memos…, third-party camera apps, and video conferencing apps". It is a quality feature, not an input-priority feature.
  - Source: macrumors.com/2025/06/09/airpods-features-ios-26/ (Jun 9, 2025).
- **OS-change risk:** None reported. The revert-listener approach still works on 26.6.2.
- **Competitors:**
  - SoundSource 6 offers per-device "Output Only", which it says gives "much better sound quality" (rogueamoeba.com/soundsource/whatsnew.php).
  - AirBuddy 3 has "Audio Input Lock": "Pick up to two preferred audio inputs, and AirBuddy will ensure one of them remains selected". Ordered priority, shortcut toggle and an optional HUD alert on a blocked switch (snippet, releasenotes.airbuddy.app). NoMicSwitch cites "since August 2026".
  - NoMicSwitch and other open-source reverters.

**Per-app volume, mute and 3-band EQ**
- **Native?** No.
  - Apple's Sound page lists only a single output volume.
  - A Golden Gate hands-on found no per-app volume (snippet, unverified).
  - One older blog (Chorus) claims Control Center shows a per-app list. It is uncorroborated, so treat it as UNVERIFIED and probably wrong.
- **OS-change risk (driver-based approach):** High, and it breaks.
  - Background Music issue #838, opened Dec 13, 2025, closed Jul 29, 2026: "Only the master one adjust the volume, but the per-app ones are broken."
  - Background Music issue #833, Oct 1, 2025, closed Jun 10, 2026: on launch, "Failed to send initial message to BGMXPCHelper."
  - eqMac issue #992 (Oct 28, 2025): enabling it hangs. eqMac issue #1035 (macOS 27.0 build 26A428): the driver update failed, "helper still quarantined". It was fixed by eqMac 1.9.1, Oct 2, 2026.
- **OS-change risk (Core Audio tap approach):** Medium, from Tahoe bugs and permissions.
  - SoundSource 5.8.6 (Sep 4, 2025): "capture failed when an app's external device sample rate differed from the default output's… These bugs need to be corrected by Apple." The workaround is an auto-adjust sample-rate setting (5.8.7).
  - SoundSource 5.8.8 uses "an alternate capture method" for FaceTime, Messenger, WhatsApp and Phone call audio.
  - SoundSource 5.8.10 (Nov 13, 2025): full Tahoe support, and it recommends 26.1 or later "in the strongest possible terms."
  - Golden Gate 6.1.4 (Sep 17, 2026): a crash with Bluetooth devices that ignore buffer-size requests.
  - Golden Gate 6.1.5 (Oct 5, 2026): the "AirPlay Receiver" source was replaced by a "Control Center" source "due to Golden Gate changes."
  - Source: rogueamoeba.com/support/releasenotes/?product=SoundSource.
  - Tap permission: UNVERIFIED from Apple. Secondary sources say "System Audio Recording", TCC `kTCCServiceAudioCapture`. BetterDisplay v5.2.1 (Oct 29, 2026) says its Software Audio "requires macOS audio-recording permission" and can show the capture indicator.
- **Competitors:** SoundSource 6 works on 26 and 27 and has per-app volume with keyboard control, per-app Headphone EQ, a 10-band EQ, Balance & Pan, output groups, and per-app AirPlay routing. eqMac (HAL driver) and Background Music (virtual device) work again only after fixes.

**Per-app output-device routing**
- **Native?** No (same sources as above).
- **OS-change risk:** Aggregate devices plus taps have the same Tahoe sample-rate issue that SoundSource worked around. Bluetooth buffer-size behaviour changed on 27.
- **Competitors:** SoundSource only. It also routes a single app to AirPlay devices.

**AirPlay on 27.3 (new risk)**
- SoundSource 6.3.0 (Dec 9, 2026): "AirPlay connection overhaul on macOS 27.3+, 'due to changes imposed by Apple.'" On 27.3+ the Accessibility permission is replaced by an "AirPlay Helper" permission.
- 6.3.1 (Dec 14, 2026) fixed a keyboard brightness-key regression.

### DisplayControl

**Native brightness for third-party monitors**
- **Native?** No. Apple's own displays only (snippet, no Apple page found). Nothing in the Golden Gate coverage I fetched adds native third-party brightness control (MacRumors "50 new features", Sep 17, 2026, checked).

**DDC/CI over IOAVService on Apple Silicon**
- **OS-change risk:** I found no report that IOAVService DDC broke on 26 or 27.
  - Competitors still use it. Lunar v7 claims DDC "on all Apple Silicon Macs".
  - Hardware limits are old. MonitorControl README: "DDC doesn't work over the built-in HDMI port on the 2018 Intel Mac mini, M1 Macs, and the entry-level M2 Mac mini." DisplayLink docks "do not allow for DDC control", so only software dimming works there.
  - BetterDisplay v5.3.3 (Nov 23, 2026) fixed "DDC and CEC issues, stale readings, backlight restoration and Samsung service-menu freezes".
  - Per-model DDC failures on Apple Silicon exist (BetterDisplay issue #6053, Dell S3225QS, snippet only).

**Built-in display brightness via private DisplayServices**
- **Native?** Yes, through Control Center and the F-keys.
- **OS-change risk:** I found no Tahoe-specific break of the API (snippet only). Two behaviours matter:
  - Auto-brightness conflicts with app-set brightness. The BetterDisplay workaround is "disable it for built-in and Apple displays, otherwise brightness 'may revert within a few seconds'" (github.com/waydabber/BetterDisplay/discussions/4418).
  - MonitorControl issue #1845 (macOS 26.2, Mar 18, 2026): the maintainer says 4.2.0 "is not compatible with Tahoe" and "may crash when the built-in display brightness is adjusted." Newer builds fix it.

**Software dimming**
- No OS-change risk found. MonitorControl still relies on it as a "shade" for DisplayLink, AirPlay, Sidecar and TVs.

**XDR/EDR boost via Metal overlay**
- **Native?** Partial. Apple caps the user-facing range.
- **OS-change risk:** Medium. Lunar changelog:
  - v6.9.6 (Jan 30, 2026): "falls back to tone-mapping XDR because macOS 26.3 blocked the native XDR algorithm".
  - v6.9.6 also disabled Enhance Contrast, "which macOS 26.3 blocked from working".
  - v6.9.7 (Feb 12, 2026): "Unlock preset" removed on 26.3 and later because it "no longer works".
  - v6.9.7 also reports XDR sync problems on 26.3 and later.
  - An EDR-headroom overlay is the mechanism Vivid uses. Vivid says it "does not use low level display hacks" and "macOS will limit the max brightness if necessary".
  - Brightness-boost approaches that rely on the native algorithm are what Apple broke in 26.3.

**HiDPI / scaled resolution picker**
- **Native?** Partial.
  - Golden Gate adds "more resolution and refresh-rate choices for compatible external displays, including '5K at 120Hz on certain ultrawide screens'" (MacRumors, Sep 17, 2026).
  - HDR now stays on at scaled resolutions on some third-party HDR10 displays. It works on an M4 MacBook Pro and not on an M1 Max (appauxin.com, Oct 6, 2026, citing a 9to5Mac test; secondary).
- **OS-change risk:** M4 and M5 Macs have a regression on 26.4. Per smcleod.net (Mar 2026), macOS "no longer offers or allows full-resolution HiDPI 4k modes for external displays". The cap is 3360x1890, attributed to DCP firmware. Apple Feedback FB22365722 was filed. The author's firmware attribution is unverified.

**Virtual displays via private CGVirtualDisplay (HiDPI on 1440p, headless)**
- **Native?** No public API.
- **OS-change risk:** Medium; works but fragile.
  - force-hidpi (macOS 26+) uses CGVirtualDisplay plus hardware mirroring as the M4/M5 workaround. It warns the private API "could break between macOS versions". smcleod.net says CGVirtualDisplay is also used by DisplayLink.
  - On macOS 26, programmatic mode changes on a virtual display fail with `kCGErrorIllegalArgument` (1001). Put the wanted mode first in `CGVirtualDisplaySettings.modes` (snippet, GitHub projects).
  - On 26.6.2, a virtual display that was switched to another mode stays alive after its object is released (Go binding, snippet).
  - BetterDisplay shipped virtual-screen reconnect fixes in v5.3.3 and v5.4.1 (Dec 13, 2026). These show the area is still unstable on 27.x.

**Intercepting brightness and volume keys**
- **Native?** Yes, for Apple displays and the built-in screen.
- **OS-change risk:** High; this is a permission and UI change.
  - MonitorControl: Accessibility is needed for "the native Apple keyboard brightness and media keys".
  - On macOS 27 the permission model changed. AirBuddy's page (support.airbuddy.app/articles/how-to-use-the-action-hud/): hiding system HUDs "needs Apple silicon and macOS 27 or later". It needs Accessibility for "AirBuddy Media Keys", under Privacy & Security > "Device Control and Data Access".
  - On 26.3 through 26.x, AirBuddy "can't hide the system indicators".
  - BetterDisplay v5.3.3 (Nov 23, 2026): on macOS 27.3, keyboard control defaults to "Limited Access" to "avoid the Transparency Indicator for keyboard access", and "volume keys are captured by default".
  - macOS 27.3 adds "stronger Full Disk Access warnings" (MacRumors, Dec 14, 2026).

**Display competitors on 26/27**
- **MonitorControl:** v4.4.0 or later is required for Golden Gate. It restored the legacy-style OSD on Sep 15, 2026. It still has no XDR or HiDPI.
- **BetterDisplay v5:** 26.3 or later and 27, v5.4.1 supports 27.3.
- **Lunar:** 6.11.x works on 27. It had click and menu bugs on 27 (6.11.0 and 6.11.1, Oct 11, 2026). v7 beta needs macOS 14+ and Apple Silicon.
- **Vivid:** claims support for macOS 27 (vendor page). It does not support non-XDR displays.

## 2. New capabilities to adopt
- **Native Control Center OSD access on macOS 27** (UNVERIFIED API name): the MonitorControl maintainer said "Golden Gate 'now has a way to access the native Control Center UI'" (discussions/1873). BetterDisplay's 27.2 rounded OSD is the sign that the native look changed.
- **Control Center controls and Shortcuts actions** (BetterDisplay v5.4.1 does both); Live Activities in the menu bar on 27.3 (BetterDisplay already uses it).
- **Core Audio taps** (14.2+) for per-app volume without a virtual driver. The competitor driver breakage supports this choice.
- **Per-feature gating:** hide or disable features per macOS version (e.g. the HUD-hiding option needs 27+).

## 3. Competitor features the list lacks
- **SoundSource:** output groups, AirPlay and HomePod routing, saved Quick Configs per device or location, per-device max volume and sample-rate or channel control, hidden devices.
- **AirBuddy:** a prioritised input lock (ordered list of two inputs) and a HUD alert on a blocked switch. Your lock is a single input.
- **BetterDisplay:** HDMI-CEC and TV remote control, EDID override, PIP and streaming, a CLI and Shortcuts actions, display-disconnect handling, Software Audio for monitors with no DDC volume.
- **Lunar:** Sync Mode (mirror the built-in display's adaptive brightness to external monitors), sensor-based BlackOut.
- **Vivid:** per-site HDR toggles.

## 4. Sources
- support.apple.com/guide/mac-help/change-sound-settings-on-mac-mchl9777ee30/mac
- macrumors.com/2025/06/09/airpods-features-ios-26/
- macrumors.com/2026/09/17/new-features-changes-macos-27/
- macrumors.com/2026/12/14/apple-releases-macos-27-3/
- 9to5mac.com/2026/09/14/macos-27-golden-gate-now-available-here-is-everything-new/
- rogueamoeba.com/support/releasenotes/?product=SoundSource
- rogueamoeba.com/soundsource/whatsnew.php
- support.airbuddy.app/articles/how-to-use-the-action-hud/
- github.com/MonitorControl/MonitorControl (README, issues/1778, issues/1845, discussions/1873)
- github.com/waydabber/BetterDisplay (README, releases, discussions/4418)
- lunar.fyi/changelog and github.com/alin23/Lunar/releases
- github.com/kyleneideck/BackgroundMusic/issues/833 and issues/838
- github.com/bitgapp/eqMac/issues/992 and issues/1035
- github.com/marks-zyz/NoMicSwitch
- github.com/sammcj/force-hidpi
- smcleod.net/2026/03/new-apple-silicon-m4-m5-hidpi-limitation-on-4k-external-displays/
- appauxin.com/macos-27-hdr-scaled-resolution/
- getvivid.app

**UNVERIFIED:**
- Apple's own docs on the Core Audio tap permission and any 26/27 tap changes.
- IOAVService or DisplayServices behaviour changes on 26/27.
- Whether AirBuddy Audio Input Lock shipped in August 2026 (the date comes from a third-party README).