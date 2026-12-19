# Rig 전수 점검 원본 (2026-12-19)

[README.md](README.md)의 근거 자료다. 7개 영역을 에이전트가 하나씩 맡아 모든 줄을 읽었다. 아래는 각 영역 보고서의 원문이며 영어로 되어 있다.

## 발견 ID

- 영역 접두사 다음 숫자는 각 보고서 안의 번호다. 예: W1은 windows 보고서의 1번 발견이다.
- 영역
  - W: WindowSwitcher, WindowManager
  - C: Clipboard, KeepAwake, InputControl
  - A: AudioControl, SystemMonitor, RigMonitorWorker
  - D: DisplayControl, PlatformCBridge, RigIPC, 워커, 헬퍼
  - S: ScreenCapture
  - M: MenuBarManager, MacOSTweaks, AppUninstaller
  - K: 코어(App, CoreKit, CoreUI)
- 보고서 밖에서 정리한 항목
  - A0: `AudioControlModule.swift:1263` pid -1 중복 키 trap. 크래시 리포트 11건으로 확정 [로컬].
  - X1: 릴리스가 dSYM을 버린다(`release.yml:73`).
  - X2: 로그가 사실상 없다(`Logger`, `os_log` 사용 0건).

## 보고서 이후 검증

- **W2, D1, K5 (TIS를 백그라운드 스레드에서 호출)**: 27.3에서 `NSApplication`을 띄운 앱 컨텍스트로 200회 호출해도 죽지 않았다 [로컬]. 크래시 원인 목록에서는 뺐다.
- **C7, D2 (`disablesleep` 잔류)**: 이 맥의 `pmset -g`에는 `SleepDisabled`가 없다. 지금 잔류한 것은 없다 [로컬].
- **C2 (클립보드 기록 정지)**: 마지막 기록이 2026-12-18 21:53이다. 기록이 정말 멈춘 것인지는 확인하지 못했다.
- **K1, K3, K4, M1, M4, S1**: 코드를 다시 읽어 확인했다.

---


# W: windows

Audit of `WindowSwitcherModule.swift` (1115 lines) and `WindowManagerModule.swift` (1365 lines). I read both files in full. I also read `CoreKit/EventTapEngine.swift`, `HotkeyRegistry` and `PlatformCBridge.m` for the code paths they call. Nothing was run.

## Findings (most severe first)

**1. WindowSwitcherModule.swift:401-406 — crash, HIGH, confirmed (same pattern as the known bug)**
- Code: `Dictionary(uniqueKeysWithValues: NSWorkspace.shared.runningApplications.compactMap { app in guard let icon = app.icon ...; return (app.processIdentifier, icon) })`.
- Trigger: every Option+Tab runs this on the main actor, in `beginCycle`. Unlike the `appSnapshots` list above it, this call has no filtering for pid -1. Any two running apps with `processIdentifier == -1` and a non-nil `icon` give "Duplicate values for key: '-1'".
- It is also called for every running app, including hundreds of background agents, not only regular apps.
- Fix: build it from `appSnapshots`, or use `Dictionary(_, uniquingKeysWith: { a, _ in a })` and skip pid <= 0.

**2. PlatformCBridge.m:190-222, called from WindowSwitcherModule.swift:350 and 358-370 — crash, MEDIUM-HIGH, likely**
- `RigTranslateKeyCode` calls `TISCopyCurrentASCIICapableKeyboardLayoutInputSource`, `TISGetInputSourceProperty` and `LMGetKbdType` (HIToolbox/TSM).
- The call comes from `handleTapEvent`, which runs on the keyboard-lane `Thread` ("ai.minocorp.rig.tap.keyboard", EventTapEngine.swift:55). That is not the main thread.
- Trigger: while the switcher is open, the user types any search character. Newer macOS asserts main-queue use for TSM input-source APIs and aborts with a dispatch assertion. macOS 27.3 is likely to do the same, but I could not verify that.
- Fix: precompute the keycode-to-character map on the main thread (on layout change, via the `kTISNotifySelectedKeyboardInputSourceChanged` notification), or use `CGEvent.keyboardGetUnicodeString` on the event, which is thread-safe.

**3. WindowSwitcherModule.swift:206-355 with EventTapEngine.swift:141-155 — silent-stop / keyboard-dead, MEDIUM, possible**
- While `tapState.isActive` is true, the default case (349-354) swallows every key, including keys that are not search characters.
- `isActive` is cleared only by an Option-release `flagsChanged` event, Esc or Return.
- Trigger: the tap is disabled by timeout or user input mid-session, or the release event is lost. The engine re-enables the tap but never tells the switcher. `isActive` stays true and all typing system-wide is swallowed until Esc or Return.
- Fix: on `keyDown`, if `isActive` and the held modifiers are no longer in `activeMods`, reset the state and pass the key through. Also clear the switcher state when the engine re-enables the tap.
- Related: after 5 consecutive disable events the engine calls `stop()` and `onFailure` (EventTapEngine.swift:149-151). Nothing restarts the tap; the keyboard lane stays down until a handler is re-set.

**4. WindowManagerModule.swift:1050, 1062-1066, 1123 — hang (shared queue), LOW-MEDIUM, likely**
- Only `snapOnDrag` mode is affected. `captureDragStartWindow` runs on every left mouse-down and enqueues AX work on the serial `axQueue`.
- `winEl` (from `kAXFocusedWindow`) and `hit` (from `AXUIElementCopyElementAtPosition`) never get `AXUIElementSetMessagingTimeout`, so they use the default timeout, which is long, about 6 s or more. The `appEl` timeout is not inherited by child elements.
- Trigger: the frontmost app is hung or beachballing. Each click queues a long blocking job, and snap hotkeys, layout capture and restore all queue behind it. The main thread is not blocked, but snapping appears dead.
- The same applies at line 931, where `standardWindows` filters `win` with no timeout, and at line 1123, where `winEl` has no timeout.
- Fix: set a timeout of about 0.1 s on every element, and add an in-flight guard like `dragCheckInFlight` to `captureDragStartWindow`.

**5. WindowSwitcherModule.swift:391-406, 1115 — hang / perf, LOW, confirmed**
- `app.icon` is fetched for every running process on the main thread on every Option+Tab, which adds latency before the HUD appears.
- Fix: look up icons only for `appSnapshots`.

**6. WindowManagerModule.swift:1323 — crash, LOW, possible**
- `Int(config.gap)` traps for a Double that is out of Int range or NaN. `gap` comes straight from the JSON config, which is not clamped on decode; only `perform` clamps it.
- Trigger: a hand-edited or corrupt config such as `"gap": 1e30`, then opening the settings view.
- Fix: `Int(min(24, max(0, config.gap)))`, or clamp on decode.

**7. Unbounded growth, LOW, confirmed but tiny**
- WindowSwitcherModule.swift:675: `windowMRUTimestamps` is never pruned, so it gains one entry per window ID ever focused.
- WindowManagerModule.swift:268 and 271: `restoreFrames` and `cycleTracker` are keyed by window ID and pruned only when the app terminates. Windows closed while the app keeps running leave entries behind.
- Fix: prune against a `CGWindowList` snapshot occasionally.

**8. WindowSwitcherModule.swift:392-406 and 596-601 — hang (long AX run), LOW, possible**
- `collectWindowsInMRUOrder` is serial, with up to six AX calls per window at 0.18 s each, across all apps. A hung app with many windows can take 10 s or more.
- During that time `isActive` is true and keys are swallowed, as in #3. It recovers on Option release or Esc.
- Fix: add a total deadline for the collection.

## Checked and SAFE

- **Dictionary/uniqueKeys:** 869 `scMap` is keyed by SC `windowID`, which is unique. WindowManager 912-915 builds `pidByBundle` with a `== nil` guard, so there is no trap.
- **Index math:** 435-437 `resolvedIndex` is guarded by `count > 0` and uses a non-negative modulus. `stepSelection` guards on non-empty. `renderHUD` clamps `selectedIndex`. `removeLast` is guarded. `screenRects[...]` is always non-empty (guarded by `!screens.isEmpty`), and `explicitScreenIndex` comes from the same snapshot.
- **Numeric conversions:** `UInt32(kVK_*)`, `UInt32(bitPattern: pid)` and `Int32(truncatingIfNeeded:)` are safe. `(UInt16)keyCode` is a C truncation. There is no `Int(x)` on a Double other than #6. Float/CGFloat math in `computeTargetFrame` and the ratio code has no trapping conversion. Ratios guard for zero width and height, and NaN does not trap.
- **Force unwraps and try!:** none that can fire. `trimmedTitle!` at 654 is guarded by `isEmpty == false`.
- **Actor isolation:**
  - The tap `KeyHandler` is `@Sendable`, so the closure at 144 is nonisolated. It calls the `nonisolated` `handleTapEvent`, which only hops to the main actor via `Task { @MainActor }`.
  - `axQueue.async` closures touch only `Self.` statics and Sendable boxes, and hop back with `Task { @MainActor }`.
  - Workspace observers use `queue: .main` and only spawn Tasks.
  - NSEvent global monitors only spawn `@MainActor` Tasks.
  - `bindCarbonAction` takes a `@MainActor` closure.
  - The thumbnail task is a main-actor Task that awaits a nonisolated static function and then uses `MainActor.run`.
- **AX on the main thread:** none. Every AX call runs on `axQueue`, and `SetMessagingTimeout` is set on the app and window elements in the switcher and in `applySnap`. See #4 for the exceptions.
- **CF and Unmanaged:** no `takeRetainedValue` or manual retain/release in these files. The `unsafeDowncast` uses are on AX-typed attribute values. `RigAXGetWindowID` checks for a NULL function pointer, element and out pointer.
- **C code:** `RigTranslateKeyCode` has a bounds-checked `strlcpy` into a 16-byte buffer and releases `source` on every path after it is non-NULL (the `layoutData` NULL path releases it too). Only the threading is a problem (#2).
- **Multi-display and zero screens:** `perform`, `captureWorkspaceLayout` and `restoreWorkspaceLayout` guard on empty screens. `showSnapPreview` and `captureDragStartWindow` guard with `first?`. A display unplugged mid-operation is safe because the AX work uses an immutable snapshot of rects. `targetScreen` becomes nil and `screenIndex(for:)` falls back. The one cosmetic issue is that a restore may place a window off-screen.
- **Event tap disable handling:** `EventTapEngine` re-enables the tap on `tapDisabledByTimeout` and `tapDisabledByUserInput`. The caveat is #3.
- **Sort comparator:** it is a strict weak ordering, so there is no trap.
- **Thumbnail cache:** it is pruned to 40 entries once it passes 48, and the capture task is cancelled per session.
- **Observer and monitor cleanup:** observers and monitors are removed in `stop()` and in `removeDragMonitors`. Closures capture `self` weakly, so there are no retain cycles. The `terminate` observer prunes `appMRUTimestamps`.
- **ForEach ids:** the id embeds the index, so it is unique.

---

# C: clip_input_awake

**Audit: Clipboard, KeepAwake, InputControl.** I read all three files in full and found no Swift trap, actor-isolation or CF/Unmanaged crash in them. The real problems are silent-stops and unbounded growth. I read `EventTapEngine.swift`, the `PlatformCBridge.m` mouse-scaling code and the helper's `pmset` call to check callers and threads. I didn't edit, build or run anything.

## Findings (most severe first)

**1. InputControlModule.swift:424-431 — Hyperkey stops working after every reboot**
- Category: silent-stop. Severity: high. Confidence: confirmed by reading the code, not by running it.
- The module records "HID mapping active" in UserDefaults (`rig.input.hyperkeyHIDActive`) and returns early when the requested state equals that flag (line 427).
- `hidutil property --set` is not persistent. After a reboot or logout the Caps Lock to F18 mapping is gone, but the flag still says true.
- On launch, `applyConfiguration` calls `setHyperkeyHIDMapping(enabled: true)`, sees `enabled == currentlyMapped` and skips `hidutil`. F18 never arrives, so Hyper and Caps-tap-Escape do nothing until the user toggles the setting off and on.
- Fix: don't cache the flag. Always run `hidutil` on start, or read `hidutil property --get UserKeyMapping` first.

**2. ClipboardModule.swift:661-735 — Recording can stop silently on macOS 15.4 and later**
- Category: silent-stop. Severity: high. Confidence: possible. This is my best explanation for history.json not changing in 22 hours.
- The code polls `changeCount` every 0.4 s, then reads content with `pb.readObjects`, `pb.string` and `pb.data`. Nothing in the repo checks `NSPasteboard.accessBehavior` (I grepped).
- If the user's pasteboard-access setting for Rig is Deny or Ask-and-declined, `changeCount` still moves but the reads return nil or empty. The code then falls through at line 716 and returns without adding an item or logging anything.
- Other causes that would also match: the timer not being re-armed after sleep and wake (see item 8), or a failed history write (item 5).
- Fix: check `accessBehavior` on start and on each failed read, and show a HUD or notice. Log a counter of changes that produced no item.

**3. ClipboardModule.swift:696-733, 380-390 — No size limit on images or text**
- Category: leak / hang. Severity: medium-high. Confidence: confirmed (no cap anywhere).
- Image blobs: any PNG or TIFF is converted to PNG on the main thread (`NSBitmapImageRep(data:)` then `representation(using: .png)`) and written to disk. A large screenshot or image-editor copy causes a visible hang.
- Disk: up to `maxHistoryCount` blobs (up to 1000 by the picker). Pinned items are exempt from `enforceLimit`, so pinned images grow forever.
- Text: stored whole in `ClipboardItem.text`. Every item stays in memory and is re-encoded to pretty-printed JSON on the main thread at every save (line 463-467). A single 50 MB copy makes every later copy hang for a long time and bloats history.json.
- Image dedupe is checked only after the PNG is written (line 699 then 302-303). Re-copying the same image rewrites the file each time.
- Fix: cap text (for example 1 MB, skipped or truncated), cap image bytes and pixel count (for example 25 MB), move the PNG conversion and the JSON write off the main actor, and use the compact JSON encoder.

**4. InputControlModule.swift:424-445, 346-353 — Caps Lock stays remapped after a crash or force-quit**
- Category: other. Severity: medium. Confidence: likely.
- The HID mapping lives in the system and is only cleared in `stop()`. Given the repeated crashes, Caps Lock stays mapped to F18 with nothing handling it until reboot.
- `hidutil` runs on the global concurrent queue (line 436). A quick off-then-on toggle can apply in the wrong order.
- `{"UserKeyMapping":[]}` wipes any other remaps the user has.
- Fix: serialize the work on a serial queue, and merge with the existing mapping instead of replacing it. Reapply or clear on launch.

**5. ClipboardModule.swift:460-470 — History write failures are swallowed**
- Category: silent-stop. Severity: medium. Confidence: confirmed.
- `writeHistoryToDisk` has an empty `catch`. A write failure (disk full, permissions, a damaged `clipboard` directory) leaves history in memory only and nothing on disk changes.
- `saveImageBlob` (line 387) also returns nil silently, which drops the image.
- Also, `loadFromDisk` (line 479) uses `try?`. A decode failure gives empty items, the next save overwrites the file, and all history is lost. `pruneOrphanedBlobs` only runs when decode succeeds, so those blobs are orphaned until the next successful load.
- Fix: log the errors, retry, and keep a `.bak` copy before overwriting.

**6. InputControlModule.swift:648-692 — Keyboard stuck in Hyper state if the key-up is missed**
- Category: silent-stop. Severity: medium. Confidence: possible.
- On F18 key-down, `hyperHeld` is set and the event is swallowed. It is cleared only on F18 key-up or when config disables hyperkey.
- `EventTapEngine.swift:141-152` re-enables a tap that macOS disabled, but events during the gap are lost. After 5 consecutive disables (streak 5) it calls `stop()` permanently with only `onFailure`.
- If the key-up is lost, every later key-down and key-up gets Ctrl+Opt+Shift+Cmd added (line 686-689) until F18 is pressed again. Stale `swallowedButtons` entries for mouse buttons can also survive a tap restart.
- After a tap stop, scroll reversal, side buttons and Hyper all stay dead until the module is restarted. I did not see a restart path in these files.
- Fix: clear `hyperHeld` and `swallowedButtons` when the tap restarts or is disabled, or add a staleness timeout. Give the engine a retry or backoff instead of a permanent stop.

**7. KeepAwakeModule.swift:458-480, 482-504 — "On" can be shown without an assertion**
- Category: silent-stop. Severity: medium. Confidence: confirmed in the code, trigger rare.
- If `IOPMAssertionCreateWithName` fails, `state.isActive` is already true, but `hasAssertion` stays false. The UI shows Keep Awake on and the Mac sleeps. There is no retry or error.
- `replaceAssertionForCurrentMode` failure leaves the old assertion with a mismatched mode flag.
- Clamshell (line 513-525): `syncClamshellOverride` has an await, so two concurrent Tasks can both see `clamshellApplied == false` and both call the helper. A failed helper call is never retried.
- `pmset -a disablesleep 1` is system-wide and persistent (`Workers/RigSystemHelper/main.swift:16`). If Rig crashes or is force-quit while clamshell mode is active, sleep stays disabled until someone resets it. `stop()` is the only reset and it is not crash-safe.
- Fix: set `isActive` only when the assertion exists, or retry on the 30 s tick. Serialize `syncClamshellOverride`. On launch, query `getClamshellSleepDisabled` and reconcile.

**8. ClipboardModule.swift:610, 629-646 — Poll timer is not re-armed in some cases**
- Category: silent-stop. Severity: low-medium. Confidence: possible.
- The timer is scheduled in default run-loop mode only. It does not fire during menu tracking or a modal loop (for example an open `NSOpenPanel` from `AppReference.choose()`). The 3 s KeepAwake timers behave the same way, but KeepAwake works from `endDate`, so it recovers.
- Polling is stopped on `willSleep` and restarted only on `didWake`. If `didWake` is ever not delivered, polling is dead until relaunch.
- Fix: add the timer in `.common` mode. Don't stop the timer on sleep (it costs nothing), or add a watchdog that restarts it.

**9. InputControlModule.swift:393-422 — Linear pointer reset rewrites system prefs on every config load**
- Category: other. Severity: low. Confidence: confirmed.
- With `linearPointer` off, `restoreLinearPointerIfNeeded` runs on every `applyConfiguration` (start and each reload). It calls `RigSetPointerLinear(false)`, which writes the global `com.apple.mouse.linear=false` and synchronizes preferences on the main thread.
- This overrides the user's own system setting even if Rig never enabled it.
- Fix: only restore when the saved-scaling key exists.

**10. ClipboardModule.swift:949-952, 982-985 — Paste can go to the wrong app**
- Category: other. Severity: low. Confidence: possible.
- `Cmd-V` is sent after a fixed 95 ms or 60 ms delay, without confirming the target app is frontmost.
- Fix: poll `frontmostApplication` before posting the keystroke.

## Checked and found SAFE

- **Trap-prone patterns:** No `Dictionary(uniqueKeysWithValues:)` in any of the three files. KeepAwake line 648 uses `Dictionary(_:uniquingKeysWith:)`, and InputControl uses `Set.insert` for dedupe.
- **Force operations:** No `try!` or `as!`. There is no `fatalError`, and no `removeFirst`, `removeLast` or unchecked subscripts. The two force unwraps (Clipboard lines 142 and 1375) are guarded by `!= nil` checks. The `updated[min(oldIdx, count-1)]` access (line 921) is guarded by `!isEmpty`.
- **Numeric conversions:**
  - `Int32(fracX.rounded(.towardZero))` (InputControl 263) is safe because remaining is clamped to ±2400.
  - `Int64(...rounded())` on scroll deltas (517, 533) is safe because the inputs come from events and are finite.
  - `Int(round(Double))` in KeepAwake (58) is safe because `maxCap >= 1`.
  - `Int(ceil(timeIntervalSinceNow))` (KeepAwake 402, 447) is finite.
  - The Clipboard `UInt8` conversions are masked first.
- **Event tap threading:** Tap handlers are typed `@Sendable` and call `nonisolated` methods. They touch only the `OSAllocatedUnfairLock` state (`pointerState`, `hyperState`) and `SmoothScrollAnimator`, which has its own lock. That avoids actor-isolation traps on the tap thread.
- **Smooth-scroll animator:** The impulse, stop and timer start/stop interleavings on its serial queue are sound. The timer is cancelled and niled, and state is lock-protected.
- **Notification observers:** All observers use `queue: .main` with `[weak self]` and a `Task { @MainActor }` hop. They are removed in `stop()` (Clipboard, KeepAwake, InputControl).
- **IOPS callback:** The C callback runs on the main run loop. `Unmanaged.passRetained` is balanced by `release` in `removePowerSourceObserver`, and the source is invalidated first. `IOPSCopy*` uses `takeRetainedValue`, and `IOPSGetPowerSourceDescription` uses `takeUnretainedValue`, both correct.
- **TIS calls:** `TISCreateInputSourceList` and `TISCopyCurrentKeyboardInputSource` use `takeRetainedValue` (correct), and `TISGetInputSourceProperty` uses `takeUnretainedValue` (correct). They only run on the main actor.
- **Blob cleanup:** Evicted, deleted and cleared images remove their blob files, and orphan blobs are pruned at load. NSCaches are bounded (48 and 64 entries, 24 MB).
- **Timers and closures:** The Clipboard poll timer and KeepAwake countdown and power timers use `[weak self]` and are invalidated in `stop()`. I found no retain cycles. Both modules use `Task { @MainActor [weak self] }`.
- **KeepAwake assertions:** Released in `stop()` and `deactivateInternal`. No IOPM assertion is leaked, because replace creates the new one before releasing the old.
- **Synthetic input:** `CGEvent` creation is nil-checked, and the synthetic tag prevents event feedback loops.
- **Clipboard paste:** `synthesizeCommandV` and the key monitor run on the main actor. The monitor is removed on hide.
- **Config decode:** A custom decode with defaults for missing keys, and the clamped `scrollMultiplier` and `lowBatteryPercent`.

**Main file paths**
- Packages/RigKit/Sources/Modules/Clipboard/ClipboardModule.swift
- Packages/RigKit/Sources/Modules/KeepAwake/KeepAwakeModule.swift
- Packages/RigKit/Sources/Modules/InputControl/InputControlModule.swift
- Packages/RigKit/Sources/CoreKit/EventTapEngine.swift (permanent stop after 5 timeouts, lines 141-152)

---

# A: audio_monitor

I found no second certain crash in these three files. The main risks are main-thread hangs and per-app audio logic that silently misbehaves. Everything below is from reading the code. I also read the C helpers `RigReadSystemMetrics` and `RigReadProcesses` in `PlatformCBridge.m` (lines 420-720), because the monitor depends on them.

## Findings (most severe first)

**1. Synchronous CoreAudio HAL work on the main thread, retried every 3 s on failure**
- Location: `AudioControlModule.swift:1349-1401` (`reconcilePerAppTaps`), `:1071-1095` (`refreshDevicesAndLevels`), `:845-863` (`ProcessAudioTapSession.init`), `:871-888` (`stop`)
- Category and rating: hang, medium, likely.
- Trigger: `reconcilePerAppTaps` runs on `@MainActor` from the 3 s timer, from every HAL listener (`DispatchQueue.main`) and from every slider change. It calls `AudioHardwareCreateProcessTap`, `AudioHardwareCreateAggregateDevice` and `AudioDeviceStart`. `stop()` calls `AudioDeviceStop`, which waits for the IO proc to finish. These are all XPC round-trips to coreaudiod.
- Slow case: a Bluetooth, AirPlay or virtual output that is waking or wedged blocks the main thread, and the menu bar stops responding.
- Retry case: if tap creation fails (permission denied, process just exited, target device gone), `activeApps` still holds the non-default app. Every 3 s the code redoes create, fail, and destroy on main.
- `refreshDevicesAndLevels` reads UID, name and stream configuration for every device on main. It runs on every `Devices` notification and has no debounce.
- Fix: run HAL create and teardown on a dedicated serial queue and publish the results to main. Add a per-app failure backoff or cooldown.

**2. Tap on the wrong process when two processes share a bundle ID, and the app audio stays muted**
- Location: `AudioControlModule.swift:1269-1295`, with `muteBehavior = .mutedWhenTapped` at `:793`
- Category and rating: other (silent misbehaviour), medium, likely.
- Trigger: `key = bundleID ?? pid:N`. The guard `proc.isRunningOutput || isAlreadyTapped` uses the key, not the process. If process A is first in the list, is idle, and shares a key with a tapped, playing process B, A passes the guard and wins `seenKeys`.
- Result: `activeApps` carries A's `processObjectID`. `reconcile` at `:1367` sees it differs from the session's, then stops and recreates the tap on idle A.
- B is no longer tapped, so per-app volume does nothing for the process that is playing. The tap on A can also churn.
- Fix: dedupe per process, or prefer the process with `isRunningOutput`. Test `isAlreadyTapped` against `session.processObjectID == proc.objectID`.

**3. Any tap failure is reported as a missing permission, and the app is left muted when IO produces nothing**
- Location: `AudioControlModule.swift:1396-1399` and `:1403-1421`
- Category and rating: silent-stop, medium, likely.
- Failure reporting: the `catch` sets `audioCaptureBlocked = true` and `markAudioCaptureGranted(false)` for every `ProcessTapError`. That includes a stale process object or a vanished output device. The UI then shows "Per-app audio can't hear your apps" even though permission is fine.
- Silence check: the check at `:1413` marks capture blocked when `callbacks > 15`, `nonSilent == 0` and `isRunningOutput` is true. Ordinary silence (a paused video, or an app that holds the output open) triggers it.
- Muted app: `mutedWhenTapped` mutes the app's own output. If the aggregate device runs but delivers silence, or the target output sleeps, that app is silent until the user resets its profile or the 3 s tick tears the session down.
- Fix: only treat the permission-related OSStatus codes as "blocked". Do not mark capture blocked from a silence heuristic unless the tap is also confirmed non-functional.

**4. In-flight XPC samples are not limited, and a hung worker never triggers the fallback**
- Location: `SystemMonitorModule.swift:385-397` (`MonitorXPCClient.sample`), `:667-684` (`sampleOnce`)
- Category and rating: silent-stop and leak, low, possible.
- Trigger: `sampleOnce` fires every 1-5 s with no in-flight guard. If `RigReadSystemMetrics` blocks in the worker (an IOKit registry stall), the worker's serial queue and the XPC reply blocks pile up. The error handler never fires, so `LocalMetricsFallbackSampler` is never used.
- Result: the metrics freeze and memory grows slowly.
- Fix: keep an `inFlight` flag with a roughly 5 s watchdog that falls back to the local sampler.

**5. The XPC invalidation handler can clear a newer connection**
- Location: `SystemMonitorModule.swift:399-427`
- Category and rating: leak, low, possible.
- Trigger: `invalidate()` nils `connection` and invalidates the old one. The old connection's `invalidationHandler` later runs `clearConnection()`, which sets `connection = nil` unconditionally.
- If `stop()` then `start()` happens quickly (module toggle or reload), a fresh connection is orphaned and left resumed. The next sample creates another.
- Fix: compare the identity of the connection in `clearConnection`. Also set an `interruptionHandler` so the failure is explicit.

**6. `Int(Double)` on config data in the settings view**
- Location: `SystemMonitorModule.swift:1302`: `Int(configStore.moduleValue(...)?.doubleValue ?? 2.0)`
- Category and rating: crash, low, possible.
- Trigger: a hand-edited config with `pollIntervalSeconds` set to `1e30` or a similarly out-of-range value traps when the Advanced section renders. The module's own loader at `:632` validates the value, so only the settings view is exposed.
- Fix: use `Int(exactly:)` or clamp the value.

**7. Custom metrics watcher: main-thread read and no re-arm**
- Location: `SystemMonitorModule.swift:794-863`
- Category and rating: hang and silent-stop, low, possible.
- Hang: `Data(contentsOf:)` runs on main. A FIFO, a slow network mount or a huge file chosen through "Metrics file" blocks the UI.
- No re-arm: the watcher is a vnode source on the parent directory. If that directory is deleted or renamed, the source stays on the dead inode. If the parent did not exist at start (`:806`), nothing watches it. Custom cards then stop updating until the module reloads.
- Fix: read off-main, and re-establish the watch on `.delete` and `.rename`.

**8. Other low-severity items**
- `SystemMonitorModule.swift:1166`: `CustomMetricCard.id` is `label`. A user JSON array with duplicate labels gives duplicate `ForEach` IDs (a SwiftUI warning and glitchy rendering, not a trap).
- `SystemMonitorModule.swift:689`: `rescheduleRunnerTimer()` runs on every sample and invalidates and recreates the animation timer each time. This is churn, not a leak.
- `AudioControlModule.swift:1306-1318`: `updateAppProfile` writes the config to disk on every slider tick. `appProfiles` is never pruned, so default-valued entries accumulate, but the count is small.
- `PlatformCBridge.m:650`: process sampling is silently capped at 1024 processes, so the top-N lists can miss processes on a busy machine.
- The `XPC -> NaN` fallback: if any C sensor value were NaN or infinite, JSON encoding in the worker would fail on every sample. The app would then use the in-process fallback permanently. No trap results.

## Checked and SAFE

- **HAL listener queues** (`AudioControlModule.swift:1037, 1046`): listeners are added and removed with `DispatchQueue.main` and the same block objects. The blocks only spawn `Task { @MainActor }`, so there is no isolation violation.
- **IO proc block** (`:842`): `AudioDeviceCreateIOProcIDWithBlock` is given a nil queue, so it runs on the realtime thread. The closure is formed in a nonisolated init and captures only `dspEngine`, a `@unchecked Sendable` class, never `self` or any MainActor state. The IO proc uses only `Atomic` loads and stores and a few pointers, with no allocation or locks.
- **`LockFreeAppDSP`**: the channel index is clamped with `min(..., maxChannels - 1)` and `0..<bufCount` is bounded. `Float(Double)` and `tanhf` cannot trap, and `NaN` volume is clamped. The state pointers are freed only after `stop()` has stopped the IO proc, and the block holds `dsp` strongly.
- **`ProcessAudioTapSession.init` failure paths**: each error path destroys the objects it created and resets the IDs to unknown. `deinit` calls `stop()`, which is idempotent, so there is no double destroy. The tap and aggregate device are private, so the HAL cleans them up if the app dies.
- **`copyCFStringProperty`**: `takeRetainedValue` is correct for HAL `CFString` properties, which are returned at +1. The size and buffer handling in `listDevices`, `listAudioProcesses` and `channelCount` is bounded. A device-count change between calls returns an error, not an overrun.
- **`Dictionary(uniqueKeysWithValues:)` at `:1358`**: keys are `activeApps` IDs, which are unique because they pass `seenKeys.insert`. Only `:1263` is unsafe, and it is the already-known bug.
- **Force unwraps, `try!`, `as!`, `fatalError` and unchecked subscripts** in the audio module: none. The only `fatalError` is `required init?(coder:)` in `MonitorMenuBarView`, which is unreachable. `activeApps[idx]` is guarded by `firstIndex`.
- **Timers** (`:967`, `SystemMonitorModule.swift:640, 660`): the closures only spawn `Task { @MainActor [weak self] }`, with no retain cycle. The audio module's 3 s timer is invalidated in `stop()`.
- **Hotkey closure**: `bindCarbonAction` takes a `@MainActor` handler, so the closure at `:957` is correctly isolated.
- **Sleep and wake observers** (`SystemMonitorModule.swift:779-782`): the observers use `queue: .main` and the closures are `@Sendable` Tasks, so isolation holds. Timers are restarted on wake. `startPollTimer` respects `isAsleep`.
- **Numeric traps in the monitor**: `Int(...rounded())` at `SystemMonitorModule.swift:285, 292, 299, 336` only sees finite 0-100 values. CPU is computed from tick deltas, GPU is range-checked in C, and `memoryUsagePercent` guards `total > 0`. All the `UInt64(Double / dt)` conversions (`main.swift:37-46`, fallback `:462-471`) use `dt >= 0.25` and are guarded by `>=`, so no negative or overflow case is reachable. Tick deltas are guarded, and `Int(Int32)` conversions cannot trap.
- **`MetricRingBuffer.append`**: `removeFirst(count - capacity + 1)` is valid whenever `count >= capacity`, and non-finite values are sanitized.
- **`RigReadProcesses` and the worker** (`main.swift:87-121`): the C code caps writes at `maxCount` (1024) and returns 0 for bad arguments. `for 0..<count` is within the buffer, and the name read is bounded by `strlcpy`.
- **XPC reply and error handlers**: they run on XPC queues but only call `@Sendable` completions that hop to main with `Task { @MainActor }`. The worker's mutable state is touched only on its serial queue. Interruption is recoverable because the connection stays valid and the service relaunches on the next call. Invalidation is handled by `clearConnection`, with the race noted in finding 5.
- **Main-thread blocking** in the monitor: there is no synchronous XPC, sleep, `waitUntilExit` or AX call. The only file read on main is the custom metrics file (finding 7).
- **Unbounded growth**: the history buffers are capped at 60 entries and `previousProcessCPUTimes` is replaced on each sample. `appIconCache` is keyed by app, so it is bounded by the number of distinct apps.
- **Status items**: `removeStatusItem` and `removeMicMenuBarItem` release their targets, and the button target is held strongly by the module.

---

# D: display_platform

I found no unconditional trap in these seven files. The most likely way they kill the app is `RigTranslateKeyCode` (TIS) being called from the event-tap thread, and that crash is not confirmed (item 1). Nothing here is a `Dictionary(uniqueKeysWithValues:)` collision like the -1 pid one. I read all seven files in full and checked the callers I cite.

## Findings, most severe first

**1. TIS keyboard-layout calls run on the event-tap thread (crash, high, likely)**
- `PlatformCBridge.m:190-222` (`RigTranslateKeyCode`) calls `TISCopyCurrentASCIICapableKeyboardLayoutInputSource`, `TISGetInputSourceProperty` and `LMGetKbdType`.
- Its callers include `WindowSwitcherModule.swift:360-363`, `translateSearchChar`. That is a `nonisolated static` helper reached from the tap handler.
- `EventTapEngine.swift:61-133` runs the tap on a dedicated `Thread`, not the main thread.
- Trigger: the user types in the window switcher search. From macOS 14 on, TIS calls off the main queue are known to abort with `dispatch_assert_queue_fail`. I have not reproduced this.
- The other caller, `RigConfig.swift:229`, is probably UI code on main. I did not check its thread.
- Fix: build the keycode-to-character table on main and rebuild it on `kTISNotifySelectedKeyboardInputSourceChanged`. The tap then only reads the cache.

**2. Clamshell "disablesleep" survives crashes and quits (other, high, confirmed)**
- `RigSystemHelper/main.swift:12-33` runs `pmset -a disablesleep 1`. That setting is persistent system state.
- `KeepAwakeModule.swift:221` restores it only in a graceful `stop()`.
- `getClamshellSleepDisabled` has no caller anywhere (grep). On launch, `syncClamshellOverride` (`KeepAwakeModule.swift:514-519`) sees `clamshellApplied == false` and `shouldDisable == false`, so it never clears the flag.
- Trigger: the app crashes, which is happening repeatedly, while the clamshell option is active. The Mac then never sleeps, even with the lid closed in a bag, until the user clears it by hand.
- Fix: on module start, call `getClamshellSleepDisabled` and clear it if Rig did not intend it. Better, have the helper detect the client connection dropping (invalidation handler) and reset it.

**3. Software-gamma dimming gets stuck and is never undone (silent-stop/other, medium, confirmed)**
- `DisplayControlModule.swift:726-735` applies gamma only when a DDC write fails (`applySoftwareGamma`, 808-813).
- A later successful DDC write never resets gamma to 1.0. Turning `softwareFallback` off doesn't reset it either.
- The restore (`CGDisplayRestoreColorSyncSettings`, line 436) runs only in `stop()`.
- Trigger: one transient DDC failure, such as the display waking, sets gamma to 0.3. Later brightness changes via DDC to 100% leave the screen dim until Rig quits.
- Fix: on DDC success or when the fallback is toggled off, call `CGDisplayRestoreColorSyncSettings()` or set a formula of 1.0 for that display.

**4. One failed XPC refresh downgrades every display to non-DDC (silent-stop, medium, likely)**
- `DisplayControlModule.swift:513-531`: if `decoded` is nil or empty, `populateFallbackExternalDisplays` replaces `externalDisplays` with `supportsDDC: false` entries.
- This triggers on a worker crash or interruption error, or on the `DCPAVServiceProxy` not being present yet right after a wake or hot-plug.
- `syncRoutingSnapshot` then clears the DDC set, so volume keys pass through and brightness uses gamma. Nothing retries until the next screen-parameters notification or the settings view opens.
- Fix: keep the previous descriptors on error, and retry after about 1-2 s a few times.

**5. No timeout, coalescing or bound on worker XPC calls (hang/silent-stop, medium, likely)**
- `RigDDCReadVCP` (`PlatformCBridge.m:859-906`) does up to 3 attempts with 45 ms and 15-20 ms sleeps. Each display needs 4 reads, so a refresh can take about 1 s per display.
- `IOAVServiceReadI2C` can block indefinitely on a sleeping or odd monitor. The worker queue is serial (`RigDisplayWorker/main.swift:6`), so one stuck call blocks all later DDC calls.
- On the app side, `DisplayXPCClient` (`DisplayControlModule.swift:90-192`) has no timeout. `state.isRefreshing` stays true forever, and brightness/volume writes silently never apply.
- Every `didChangeScreenParameters` notification (line 372-381) fires a new full DDC enumeration with no debounce, so a reconfiguration storm queues many of them.
- Fix: debounce refresh by about 500 ms, add a watchdog (cancel and invalidate the connection after 5 s), and have the worker skip refresh while a previous one is in flight.

**6. Helper XPC verification uses the PID, not the audit token (security, medium, confirmed)**
- `PlatformCBridge.m:1147-1152` uses `connection.processIdentifier` with `kSecGuestAttributePid`. The header section even calls it "Audit Token".
- This is a known PID-reuse and exec race. A local process can connect, then exec the signed Rig binary or race the PID, and pass the check.
- The helper runs as root, but the exposed surface is only `pmset disablesleep` and `pmset -g`, so impact is low.
- Fix: use the connection's audit token with `kSecGuestAttributeAudit`, or call `NSXPCConnection.setCodeSigningRequirement(_:)` (macOS 13+). Also use `kSecCSStrictValidate`.
- `RigDisplayWorker` accepts any connection (`main.swift:117`). That is acceptable because it is an app-bundled XPC service.

**7. Uncaught KVC exceptions in `RigCreateVirtualDisplay` (crash, medium, possible)**
- `PlatformCBridge.m:1096-1137` uses `setValue:forKey:` and `valueForKey:` on the private `CGVirtualDisplay*` classes with no `@try/@catch`.
- If macOS 27.x renames or removes any key (`serialNum`, `queue`, `hiDPI`, `modes`, `displayID`), it raises `NSUnknownKeyException`. That is an uncaught ObjC exception and kills the app.
- The class and selector existence checks cover only some of the calls.
- Fix: wrap the function in `@try/@catch`, as `RigMenuBarVisibilityActivate` already does.
- Related: if `applySettings` fails, the function still returns a handle. `createVirtualDisplay` (line 945-976) then adds an entry with `cgDisplayID == 0`. All virtual displays also share vendor 0x5678, product 0x1234 and serial 1, which can collide in display arrangement.

**8. `CAMetalLayer.nextDrawable()` on the main thread (hang, low, possible)**
- `DisplayControlModule.swift:303-306` is reached from `reconcileEDROverlays` on every screen-parameters change and every EDR toggle.
- If no drawable is free, it can block for up to about 1 s on main. The layer only has 3 drawables and presents once per update.
- Fix: render with `allowsNextDrawableTimeout = false` and a guard, or skip re-rendering if the boost is unchanged.

**9. `PrivilegedHelperManager` connection handling (silent-stop/leak, low)**
- `PrivilegedHelperManager.swift:128-148` and `DisplayControlModule.swift:176-181` both do the same thing. The interruption and invalidation handlers set `connection = nil` without invalidating the old connection. Each worker or helper crash leaves a resumed, orphaned `NSXPCConnection`.
- Both handlers clear whatever connection is current. An old connection's late invalidation can drop a newer, healthy one, which then leaks.
- Fix: in the handler, clear only if the cached connection is identical to the one that fired. On interruption, keep the connection, because XPC reconnects on its own.
- In `ping`, `setClamshellSleepDisabled` and `getClamshellSleepDisabled`, the continuation resumes from either the error handler or the reply. That relies on the two being mutually exclusive, and a double resume would trap. A helper that stalls inside `pmset` also stalls the awaiting task forever.

**10. Worker overflow traps (crash in the worker only, low, possible)**
- `RigDisplayWorker/main.swift:82` and `:93` do `UInt16(round(...* Double(effectiveMax)))`, where `effectiveMax` comes from the client.
- It traps if `maxValue > 65535`. The app currently derives it from a `UInt16` max, so it is not reachable today. The worker restarts if it dies.
- Fix: clamp `effectiveMax` to 1...65535.

**11. Small C issues (low)**
- `PlatformCBridge.m:800`: `IOIteratorNext` runs before the `found < maxCount` test. With more than 8 external proxies, one `io_service_t` leaks per call.
- `RigCopyAVServiceAtIndex` (756-788) re-resolves the "Nth External `DCPAVServiceProxy`" on every read and write. Iteration order is not guaranteed stable across calls, and the index is stale after a hot-plug. A write can land on the wrong monitor.
- A single monitor can expose two proxies on some docks and hubs.
- `RigMenuBarVisibilityActivate` exposes no invalidation callback. If MenuBarAgent restarts, the assertion dies silently and the menu bar visibility feature stops until the user toggles it.

## Checked and SAFE
- Dictionary or Set construction from unique keys: none with collision risk. `MediaKeyRoutingSnapshot.update` (`DisplayControlModule.swift:208-215`) uses subscript assignment. `bestByKey` and `edrOverlays` use subscripts.
- Force unwraps, `try!`, `as!` and `fatalError`: none in these files. All casts are `as?`.
- Array indexing: `fallbackExternalIDs.indices.contains` guards line 519. The `0..<Int(count)` loops are bounded by `maxCount`. The C buffers are sized by the caller (8 DDC entries, 1024 process samples).
- Numeric conversions: the `Int(Double)` and `UInt32(...)` uses are clamped or bounded. Custom virtual-display sizes are clamped to 640...7680 and 480...4320.
- Media-key handler (`DisplayControlModule.swift:616`): the closure type is `@Sendable` (`EventTapEngine.swift:13`), so it is not MainActor-isolated. It hops to main with `Task { @MainActor }`. Safe from the Swift 6 isolation check.
- Notification observers use `queue: .main`, are removed in `stop()`, and `[weak self]` avoids retain cycles. Debounce `Task`s are cancelled in `stop()`.
- `MainActor.assumeIsolated` in `MenuBarManagerModule.swift:~401` is reached via `dispatch_async(main)` from `finish`, so it is safe.
- `PrivilegedHelperManager` is `@MainActor`, and its handlers hop back with `Task { @MainActor }`.
- ObjC CF management in `PlatformCBridge.m`: every `Create` and `Copy` has a matching release.
  - NULL-checked: `IORegistryEntryCreateCFProperty`, `IORegistryEntryCreateCFProperties`, `CGEventCreateData`, TIS source.
  - Released on all paths: SecCode and SecRequirement, `IOObjectRelease` paths including early return in `RigExtractDisplayMetadata`, and the `avService` CFRelease.
  - Gaps: only the iterator leak at line 800.
- Buffers: `RigReadBE32` bounds are checked by `offset+4<=len` and `payloadOffset+payloadBytes<=len`. `strlcpy` is used. The `RigSMCKeyData` layout works out to 80 bytes, and the `RigMatchCGDisplayID` buffer (16) matches its count. `memcpy` into `name[IFNAMSIZ]` is guarded by `sdl_nlen < IFNAMSIZ`. The DDC reply buffer is 12 bytes and the reads go up to index 10.
- Main-thread blocking: DDC and I2C never run on main. They run in the worker. The helper `waitUntilExit` runs on a private queue, and `pmset -g` output is far below the 64 KB pipe size, so no pipe deadlock.
- Media-key tap: `CGEvent.tapEnable` is re-armed on timeout and user-input disable (`EventTapEngine.swift:141-152`). That was outside my files, but I confirmed it.
- No `CGDisplayRegisterReconfigurationCallback` is used. Screen changes come through the main-queue notification, so there is no off-main callback to cause an isolation trap.
- Unbounded growth: `pendingDDCWrites` entries are removed after firing and cancelled on stop. `edrBoostByDisplay` stays tiny. The worker caches are bounded by display index.

---

# S: capture

# Audit: ScreenCapture module (4 files, read in full)

I found no confirmed Swift trap in these files. The closest are two probable crashes in the AVAssetWriter and `SCStream` code, listed first.

## Findings (most severe first)

**1. AVAssetWriter finished while in `.failed` state raises an ObjC exception and kills the app**
- File: `ScreenRecordingEngine.swift:644-653` (`StreamRecorderCore.finish`). The same state is mishandled at `:583` and `:619-620`.
- Category: crash. Severity: high. Confidence: likely.
- Trigger: the MP4 writer goes `.failed` mid-recording. Examples are a full disk, an external or network save folder disappearing, or an encoder failure after a display or resolution change. The frame handler at `:583` quietly returns on `.failed`, so the recording looks fine until Stop.
- At Stop, `finish()` only checks `frameCount > 0, sessionStarted`. It then calls `videoInput.markAsFinished()`, `audioInput.markAsFinished()` and `writer.finishWriting`. AVFoundation throws NSInternalInconsistencyException ("Cannot call method when status is 3") for these calls on a failed writer. I'm recalling that behavior from AVFoundation and haven't run it here.
- It runs on a GCD queue, so nothing catches it.
- Fix: in `finish()`, if `writer.status != .writing`, call `cancelWriting()`, remove the file, and resume the continuation throwing `writer.error`. Apply the same check before `markAsFinished`.

**2. Starting a recording twice runs two streams and leaks the first**
- File: `ScreenRecordingEngine.swift:98` with `ScreenCaptureModule.swift:482-533`.
- Category: leak/other. Severity: medium. Confidence: likely.
- The only guard is `!state.isRecording`, but `isRecording` flips to true only after `await SCShareableContent` and `await startCapture()` (line 196). The record hotkey or button isn't blocked in that window.
- Trigger: the user presses the record hotkey again while the first start is still awaiting, then drags a second area. A second `startRecording` overwrites `activeStream`, `recorderCore`, `borderPanel`, `pillPanel` and `onFinished`.
- The first stream and its AVAssetWriter then keep writing a file nobody can stop.
- Related: the Stop and Cancel buttons are ignored during startup, because their guards also need `isRecording`.
- Fix: add an `isStarting` flag set at entry and cleared in `defer`, and honor it in the module's toggle.

**3. GIF recording buffers every frame in memory until Stop**
- File: `ScreenRecordingEngine.swift:604-614`.
- Category: leak (memory). Severity: medium. Confidence: likely.
- Each kept frame is a full `CGImage` created by `ciContext.createCGImage`, added to a `CGImageDestination` that isn't finalized until `finish()`. At a 1080-pixel longest edge and up to 20 fps, that is roughly 3 MB per frame, about 30–60 MB/s.
- Nothing limits the duration, so a GIF recording left running can grow to many GB and get the process killed.
- Fix: cap the duration (for example 60 s), or stop the recording when the frame count or byte total passes a limit.

**4. Large synchronous image encoding on the main thread**
- Files: `ScreenCaptureModule.swift:569-585` (`copyImageToClipboard`) and `:535-567` (`presentCapturedImage`); `CaptureOverlays.swift:1044` and `:1133-1145` (`writeTempPNG`).
- Category: hang. Severity: medium. Confidence: likely.
- Every capture runs on `@MainActor`. It does a PNG encode for the clipboard, an uncompressed `tiffRepresentation`, and then another full PNG encode to a temp file for the quick-access card. `saveImageToDisk` adds a further PNG encode and file write.
- A scrolling capture can be up to 16384 px tall. At 5120 px wide the TIFF alone is about 335 MB. That causes multi-second main-thread stalls and a memory spike of around 1 GB.
- Fix: encode off the main actor (`Task.detached`). Skip the TIFF representation for images larger than about 8k px. Reuse a single PNG encode.

**5. Quick-access temp PNGs are never deleted**
- File: `CaptureOverlays.swift:1134-1144`. `dragTempFileURL` is stored but never removed, and `dismiss()` doesn't touch it. A grep for `RigQuickAccess` finds no cleanup anywhere.
- Category: leak (disk). Severity: low. Confidence: confirmed.
- Every screenshot writes a full PNG to `$TMPDIR/RigQuickAccess/`. The OS purges the temp directory eventually, but a long-lived menu bar app accumulates files.
- Fix: delete the file in `dismiss()`, or sweep the directory on `start()`.

**6. Failed start leaves a started AVAssetWriter and a partial file**
- File: `ScreenRecordingEngine.swift:172-206`.
- Category: leak. Severity: low. Confidence: likely.
- If `stream.startCapture()` or `addStreamOutput` throws (for example the user denies the permission), the already-created `StreamRecorderCore` is dropped. Its writer has had `startWriting()` called and is never cancelled.
- A 0-byte or partial `.mp4` is left in the save folder.
- Fix: in the `catch` block, call `core?.cancel()` and remove the output URL.

**7. Cursor stack imbalance when no overlay panel is created**
- Files: `CaptureOverlays.swift:198`, `:483` and `:834` (push), against `:221`, `:533` and `:858` (conditional pop).
- Category: other. Severity: low. Confidence: possible.
- `NSCursor.crosshair.push()` always runs, but the pop only happens if `panels` is non-empty.
- Trigger: no `NSScreen`, or a color picker where no snapshot key matches any screen's display ID. The crosshair then sticks.
- Fix: push only after at least one panel exists.

**8. Late cleanup from a cancelled scrolling task can tear down a newer session**
- File: `ScreenCaptureModule.swift:262-266`, `:318-333`.
- Category: other. Severity: low. Confidence: possible.
- `cancelScrollingCapture()` runs `cleanupScrollingUI()`. The old task's `defer` then runs it again later. If a new scrolling capture starts in between, the old task's cleanup removes the new key monitor and pill and clears `isScrollingCaptureActive`.
- Fix: guard the cleanup with a generation token.

**9. Scrolling capture can stay "active" if `SCScreenshotManager` never returns**
- File: `ScreenCaptureModule.swift:279`.
- Category: silent-stop. Severity: low. Confidence: possible.
- The capture calls have no timeout. A stuck call leaves `isScrollingCaptureActive` true. The next scroll hotkey then only sets the stop flag.
- Fix: add a timeout, or let the hotkey force `cancelScrollingCapture()` when a stop was already requested.

## Checked and found safe

- **Pixel and frame size math:**
  - `Int(...rounded())` conversions at `ScreenRecordingEngine.swift:138-146`: inputs are finite, clamped by `max(16, …)`, and the results are masked with `& ~1`.
  - `CMTimeScale(targetFPS)` is clamped to 15–60 (MP4) or 5–20 (GIF).
  - `captureRegion`, `captureDisplay` and `captureAllDisplaySnapshots`: all use `max(1, Int(...))`.
  - Zero-size or negative selections: area selection requires at least 6×6 pt. Recording clamps to at least 16 px. An out-of-bounds `sourceRect` makes ScreenCaptureKit throw, which is caught.
- **Window ID casts:** `CGWindowID(border.windowNumber)` (`ScreenRecordingEngine.swift:114`) and `CGWindowID(pill.windowNumber)` (`ScreenCaptureModule.swift:249`) would trap on -1. Both panels use `defer: false` and `orderFrontRegardless()` first, so they get positive numbers. Low residual risk.
- **Integer conversions:** the `Int32(max(80, min(1200,…)))` scroll step and `pixels / Int32(steps)` are bounded. `UInt32(kVK_…)` casts are constants.
- **Collection indexing:**
  - `ScrollingStitcher`: every `startY..<endY` and `margin..<h-margin` range is guarded (`h > 24`, `height > margin*2`). The `lo...hi` range is provably `lo <= hi`. The `rowSamples` and `rowHashes` indices stay inside `min(prev.height, curr.height)`. `cropping(to:)` stays inside the frame.
  - Color picker: `pixelCoords` clamps to `0..<imgWidth` and `0..<imgHeight`, and `sampleColor` bounds-checks the offset. `hslString` only divides when `delta > 0.0001`.
  - `parseHex` guards `removeFirst`.
  - `AnnotationDocument.undo` and `redo` use `popLast`.
- **Dictionary keys:** no `Dictionary(uniqueKeysWithValues:)` in these files. `[CGDirectDisplayID: CGImage]` is built by plain assignment.
- **Force unwraps, `try!`, `as!`, `fatalError`:** none outside `required init?(coder:)` stubs, which are never called.
- **AVAssetWriter state machine:** `startSession` is guarded by `sessionStarted`. Appends are guarded by `isClosed` on `writerQueue`. Audio is only appended after the session starts. Everything goes through one serial `writerQueue`.
- **Queues and deadlocks:** `writerQueue.sync` is called from `videoQueue` and `audioQueue` only. `finish` and `cancel` use `.async`, so there is no deadlock.
- **Pixel buffer lifetime:** the sync call keeps the `CVPixelBuffer` valid. `CGImage`s are copies.
- **Swift 6 isolation:** `HotkeyRegistry.bindCarbonAction` takes `@MainActor` handlers. The `SCStream` delegate and output closures are non-isolated and hop with `Task { @MainActor }`. The `Timer` closure hops the same way. `NSEvent` monitors only touch `@MainActor` state from the main thread.
- **Vision OCR:** runs in `Task.detached`, uses `try`, and handles empty results. There is no completion-handler isolation issue.
- **`CGPath(roundedRect:)` with a corner radius larger than half the rect** (the annotation rectangle tool, `CaptureAnnotationWindow.swift:386`): I compiled and ran a tiny probe in the scratchpad (not the app) with a 300×0.5 rect and radius 8. It did not trap.
- **Overlays on multiple displays:** `AreaSelection`, `ColorPicker` and `PixelRuler` create one panel per `NSScreen` and compute global rects from `screen.frame`. Re-entrant `finish` is safe because the completion is nilled first.
- **Observers and timers:** key monitors and the elapsed `Timer` are removed or invalidated in every finish and cleanup path.
- **Window controllers:** `annotationWindows` and `pinnedWindows` are removed on close. `stop()` iterates a copy of the array.
- **Dismiss timer:** `Int(seconds * 1000)` is safe for the fixed picker values of at most 30.

---

# M: menubar_tweaks_uninst

I found no confirmed process-killing trap in these five files. The worst problems are data-loss risks (an unexpected app quit, wrong files trashed) and main-thread hangs. I read all five files in full and traced the PlatformCBridge ObjC code and the EventTap handler types they depend on. I did not edit, build or run anything. File names below are relative to `Packages/RigKit/Sources/Modules/`.

## Findings, most severe first

**1. Quit-on-last-window quits an app after any failed AX query or while another Space still has windows (other, high, likely)**
- `MacOSTweaks/MacOSTweaksModule.swift:809-816`, with the terminate at `:803-805`.
- `standardWindowCount` returns 0 when `AXUIElementCopyAttributeValue(kAXWindowsAttribute)` fails. It has a 0.2 s timeout, so a busy or beachballing app fails it. 0 is then treated as "no windows" and `app.terminate()` runs.
- `kAXWindowsAttribute` also generally omits windows on other Spaces and in fullscreen Spaces. If the user closes the window visible on this Space while another window lives on another Space, the count is 0 and the app is quit.
- The trigger is the opt-in "Quit apps when last window closes" list plus any destroyed-element notification.
- Fix: return `nil` on AX error and skip the quit; only quit on a successful query that returns an empty list, and re-check via `CGWindowList` or `NSRunningApplication` first.

**2. `emptyTrash()` deletes synchronously on the main thread (hang, medium, confirmed)**
- `MacOSTweaks/MacOSTweaksModule.swift:1105-1123`.
- It calls `fm.removeItem` for every item in `~/.Trash` from the `@MainActor` button action. A multi-GB or 100k-file Trash freezes the whole app for seconds to minutes.
- It also skips Finder's Trash semantics, and silently swallows per-item errors.
- Without Full Disk Access the directory listing fails and the HUD wrongly says "Trash Empty".
- Fix: run it in `Task.detached`, and report an unreadable Trash as an error.

**3. `ejectExternalDisks()` unmounts synchronously on the main thread (hang, medium, confirmed)**
- `MacOSTweaks/MacOSTweaksModule.swift:1088-1094`.
- `unmountAndEjectDevice` blocks on busy, slow or sleeping disks, and runs once per volume on main.
- The filter `volumeIsInternal == false` (`:1078`) also matches mounted DMGs, network shares and Time Machine volumes, so "Eject" can unmount those too.
- Fix: run it off-main (`unmountAndEjectDevice` is also available as an async API) and restrict it to physically removable volumes.

**4. Leftover matching trashes a sibling app's data (data loss, medium, confirmed)**
- `AppUninstaller/AppUninstallerModule.swift:381-393`.
- `hasPrefix("\(bid).")`, `"-"` and `"_"` match any entry that merely starts with the bundle ID. Group Containers use `contains(".\(bid).")`.
- Example: removing `com.jetbrains.intellij` matches `com.jetbrains.intellij.ce.plist`, which belongs to Community Edition. Removing Chrome matches the Canary entries.
- Both the Smart Delete dialog and the main window pre-check every item (`:879`, `:717`).
- Fix: match only the exact ID, `.plist`, `.savedState` and group-container patterns, and exclude IDs that belong to another installed app.

**5. Smart Delete fires for any `.app` that appears in the Trash (data loss, medium, confirmed)**
- `AppUninstaller/AppUninstallerModule.swift:589-621, 184-259, 951-956`.
- It never checks whether the same bundle ID is still installed. Trashing a duplicate, an old copy in Downloads, or an updater's replaced copy offers to trash the live app's Application Support, preferences and containers.
- The panel takes key focus (`becomeKey: true`), every row is pre-checked, and "Move to Trash" carries `.defaultAction`. A stray Return while the user types elsewhere trashes everything.
- Fix: skip the dialog if `NSWorkspace.urlForApplication(withBundleIdentifier:)` still resolves to a different path. Do not pre-check the items, and drop the default-action key.

**6. Orphan scan treats apps outside a flat scan as removed (data loss, medium, likely)**
- `AppUninstaller/AppUninstallerModule.swift:266-288, 293-329`.
- The installed-ID set comes from non-recursive listings of six folders. Apps in subfolders (`/Applications/Setapp/`, vendor folders, `/Applications/Utilities/Foo/`), on other volumes, or in Downloads are not counted.
- Their `Library/Containers`, Application Support and Preferences entries are offered as "leftovers". Containers hold real user data.
- The items are unchecked by default, but the ones the user selects go to the Trash.
- Fix: enumerate recursively, also use `LSCopyApplicationURLsForBundleIdentifier`, and warn that Containers may hold data.

**7. AX observer setup runs synchronously on main with no timeout (hang, medium, confirmed)**
- `MacOSTweaks/MacOSTweaksModule.swift:740-746`, called from `:716-730` on every config reload and from `:708` when a listed app launches.
- `AXObserverAddNotification` is a synchronous cross-process message to the target app, and `appEl` has no `AXUIElementSetMessagingTimeout`. The default is 6 s per call, two calls per app, so a hung listed app can stall the main thread for about 12 s.
- The return codes are ignored. For a just-launched app, the AX server is often not ready, the add fails, and the observer stays attached with no notifications. The feature then silently never works for that app until the next reconcile.
- Fix: set a short timeout on `appEl`, and retry on `.cannotComplete` or `.notificationUnsupported` with a delay.

**8. Finder tweaks do the wrong thing when the 35 ms AX probe times out (other, medium, possible)**
- `MacOSTweaks/MacOSTweaksModule.swift:615, 678-701`.
- `isAppEditingText` returns false on any AX failure or timeout. Return then becomes ⌘O (open the selection) and ⌫ becomes ⌘⌫ (move the selection to Trash) while the user is renaming a file or typing in Finder's search field.
- It runs on the tap thread, so it is not a hang.
- Fix: on AX error, pass the key through.

**9. Trash watcher silently never starts without access, and is never re-armed (silent-stop, medium, likely)**
- `AppUninstaller/AppUninstallerModule.swift:537-539, 532-556`.
- `open(~/.Trash, O_EVTONLY)` fails without Full Disk Access (it is an optional permission), and the function just returns.
- It only re-runs when `smartDeleteEnabled` changes. Granting FDA later does not re-arm it, and the module's state never shows a problem.
- Fix: re-arm in `reloadConfig`, or when `fullDiskAccessGranted` flips, and surface the failure.

**10. Desktop-icon overlay rebuilds with synchronous wallpaper decoding on every Space change (hang, low-medium, confirmed)**
- `MacOSTweaks/MacOSTweaksModule.swift:403-412, 860-898`.
- On every `activeSpaceDidChange` and screen change it destroys all cover windows and rebuilds them. Each rebuild runs `NSImage(contentsOf:)` and `cgImage` on the main thread for a possibly large HEIC or 6K wallpaper.
- The windows already use `.canJoinAllSpaces`, so the Space rebuild is unnecessary. Rapid Space swiping causes repeated main-thread decode stalls and memory churn.
- Fix: drop the Space observer, and cache the decoded image per screen.

**11. Every collapse does a full AX scan of every running app (hang, low-medium, confirmed)**
- `MenuBarManager/MenuBarManagerModule.swift:364-375`, and `MenuBarManager/MenuBarAccess.swift:153-170`.
- Auto-collapse (default every 10 s) plus hover and scroll reveal trigger `applyAppVisibility`. That scans all apps serially at 0.25 s per call, and each hung app costs 0.25-0.5 s.
- It runs in `Task.detached`, so the main thread is fine. It does pin a cooperative-pool thread, and the collapse is delayed by the scan time (the state shows collapsed before anything is hidden).
- Fix: cache the scan, and scan concurrently with a global deadline.

**12. `press` can act on the wrong status item (other, low, likely)**
- `MenuBarManager/MenuBarAccess.swift:208-231`.
- If the title no longer matches and no title match is found, `resolve` returns the same-index element anyway, so the press lands on a different item.
- Fix: return `nil` when the title is non-empty and unmatched.

**13. Traps and rough edges (low, possible)**
- `MenuBarManager/MenuBarManagerModule.swift:814`: `Int(doubleValue ?? 10)` traps if `autoCollapseSeconds` in the config file is hand-edited to NaN, infinity or a number above Int.max. The settings view evaluates it on render.
- `MenuBarManager/CaptureActivityMonitor.swift:95-103`: every audio or camera device event re-lists and re-listens through synchronous HAL calls on the main thread. This can stall if coreaudiod is slow.
- `MenuBarManager/MenuBarManagerModule.swift:150-155`: the module is never stopped before a second `start()`, which would overwrite `captureMonitor` and leave its listeners and `live[token]` entry behind.
- `MenuBarManager/MenuBarManagerModule.swift:396-408`: the visibility assertion is not re-armed if MenuBarAgent restarts. The icons would silently reappear while the state still says collapsed, and I found no invalidation handler.
- `MacOSTweaks/MacOSTweaksModule.swift:687`: `unsafeDowncast` of the AX focused element is unchecked.

## Checked and found SAFE

- **`Dictionary(uniqueKeysWithValues:)`:** not used in any of the five files. `runningApps` filters `pid > 0` (`MenuBarAccess.swift:142`).
- **Force unwraps, `try!`, `fatalError`:** only two `as!`, at `MenuBarAccess.swift:254, 294`. Both are guarded by `CFGetTypeID` checks.
- **Numeric conversions:** all `UInt32(kVK_*)` are small positive constants. `Int(CGWindowLevelForKey(...))` is fine. `UInt64(totalFileAllocatedSize ?? ...)` is non-negative. `Int64(UInt64)` for byte counts cannot overflow in practice.
- **Index and range safety:** `resolve` checks `index < level.count`. The search-bar selection is clamped (`MenuBarManagerModule.swift:653, 969, 1049`). `0..<256` is a valid range. There are no `removeFirst`/`removeLast` calls.
- **MainActor assumed isolation off-main:**
  - `RigMenuBarVisibilityActivate`'s completion is always dispatched to the main queue (`PlatformCBridge.m:1027-1029`), so `MainActor.assumeIsolated` at `MenuBarManagerModule.swift:400` is safe.
  - `CaptureActivityMonitor.post` hops to main before `assumeIsolated`. The CoreAudio and CoreMediaIO listeners are non-capturing C procs that call a `nonisolated` function.
  - The event-tap handlers are `@Sendable` closures (`EventTapEngine.swift:11-13`) that call `nonisolated` methods. The tap thread only touches the lock-protected `tapState`.
  - The AX observer callback is a global closure that hops through `Task { @MainActor }`, and its run-loop source is on the main run loop.
  - NSWorkspace and NotificationCenter observers use `queue: .main`. The NSEvent monitors and the Dispatch trash source on `.main` also run on main.
- **Unmanaged:** `takeUnretainedValue` on `passUnretained(entry)` is safe because the entry is retained in `axObservers` until detach, and detach runs on main, the same thread as callbacks.
- **Shell commands:** there is no `Process()`, `waitUntilExit`, `defaults`, `killall` or `NSAppleScript` in any of the five files. Hiding desktop icons uses an overlay window instead.
- **AX timeouts:** menu-bar scanning sets `AXUIElementSetMessagingTimeout` on the app element, the extras bar and each child. The Finder and window-count probes also set timeouts.
- **Uninstaller path safety:**
  - Deletion uses `trashItem` (recoverable), not `removeItem`.
  - Candidates come only from fixed `~/Library` subfolders, the `com.apple.*` and Rig prefixes are protected, and the scan skips hidden files.
  - The user confirms every deletion.
  - `trashItem` on a symlink trashes the link, not its target.
  - Dropped apps must end in `.app`, and SIP-protected paths fail harmlessly.
- **Event tap re-enable:** `EventTapEngine` handles `tapDisabledByTimeout` and `tapDisabledByUserInput` (`:141`). That file is outside my scope, so I did not audit its behavior.
- **Timers and tasks:** `autoCollapseTimer` is `[weak self]` and invalidated. The hover, scan, hold, esc-unlock and clean-lock-safety tasks are cancelled in `stop()`. The Clean Lock has a 120 s safety auto-unlock.
- **Leaks:** no unbounded caches or history. `desktopCoverWindows` and the AX entries are removed on stop. Observers and monitors are removed in `stop()`. The `CaptureActivityMonitor` token scheme avoids dangling `clientData` pointers.

---

# K: core

# Core and UI audit: runtime traps, hangs, silent stops and crash-isolation review

I read all 24 files in full, plus `PlatformCBridge.m` for the C functions they call. Nothing was edited or run. There is no trap like the `uniqueKeysWithValues` one in these files. The worst problems are in crash isolation and in features that silently die.

## Findings, most severe first

**1. Event-tap lane dies permanently after five timeouts, and nothing revives it**
- Location: `EventTapEngine.swift:141-150`, `ModuleHost.swift:63-68`
- Category: silent-stop. Severity: high. Confidence: confirmed.
- Trigger:
  - The keyboard lane is shared by cmdQGuard, finderTweaks, the window switcher, hyperkey and cleanLock. Any slow handler (AX call, main-thread hop, lock contention, a stalled process) makes macOS send `tapDisabledByTimeout`.
  - Each time, `handle` re-enables the tap. After 5 in a row it calls `stop()` and `onFailure`. The streak only resets when a normal event arrives.
  - After that, the lane stays dead for every module. `onTapFailure` only sets `lastTapWarning`, which is shown on the Permissions pane. Module state stays `.running` and handlers stay registered. `startIfNeeded` runs only when a handler is registered again.
- Related: there is no per-handler time budget or watchdog, so one slow module delays typing system-wide at the head of the HID tap.
- Fix: have the lane retry with back-off, and have `onTapFailure` trigger a host restart of the modules that use the tap. Add a handler-duration watchdog that disables only the offender.

**2. Accessibility revoke wipes every tap handler, including modules that never need Accessibility**
- Location: `ModuleHost.swift:213-218`, `EventTapEngine.swift:285`, `ModuleHost.swift:189-191`
- Category: silent-stop. Severity: high. Confidence: likely.
- Trigger:
  - `MacOSTweaksModule` (handlers at lines 290-308 and 937-941) and `DisplayControlModule` (line 616) declare `requiredPermissions = []` but use `eventTap`.
  - When Accessibility is revoked, the host calls `stopAll()`, which clears every handler.
  - `reconcileAll` then finds those modules still `.running` and returns early at line 189. The handlers are never reinstalled, even after re-grant.
  - A tap that fails to create because of missing permission has the same hole. `isActive` is reset, but no one retries. A later permission grant triggers `reconcileAll`, which skips running modules.
- Fix: on a permission change, call `stop()` then `start()` on every module that uses the tap. Alternatively, add a `needsRestartOnPermissionChange` flag, or keep handlers registered and only restart lanes.

**3. Circuit breaker blames every module, never sees late crashes, and counts clean exits as crashes**
- Location: `CircuitBreaker.swift:24-35`, `ModuleHost.swift:193-204`, `ModuleHost.swift:78-93`
- Category: other (crash-isolation design). Severity: high. Confidence: confirmed.
- What it does:
  - `recordStartAttempt` writes a per-module counter file in `sentinels/` before `start()`.
  - `markStable` deletes the file 5 seconds after a successful start.
  - At the next launch, a counter of 2 or more trips the module.
- Gaps:
  - **Runtime crashes after 5 seconds are never detected.** The file is deleted by then, so no state records the crash.
  - **A crash within 5 seconds of launch counts against every enabled module.** All of them have a fresh counter at that moment, so two such crashes disable every module, not just the culprit. The AudioControl 3-second timer crash is exactly this case.
  - **Clean exits count as crashes.** `shutdown()` and quitting within 5 seconds leave a counter at 1. The same happens when a module is disabled, or loses a permission, within 5 seconds, because the stability task is cancelled and the file stays.
  - **False trips are possible.** Two of those events leave a healthy module showing "Stopped after crashing repeatedly".
  - **There is no dirty-shutdown marker** such as a "running" file removed on clean quit. Nothing detects an unclean exit, so no one learns which module was active.
- Fix: write one `running.pid` marker on launch and delete it in `shutdown`. On the next launch, if the marker exists, blame the modules recorded as started or active, using a per-module "last activity" or "started at" record. Clear counters on clean stop. Persist the marker for the module's whole lifetime, not 5 seconds.

**4. The app never relaunches after a crash**
- Location: `ModuleHost.swift:116-125`, `App/Info.plist`
- Category: silent-stop. Severity: high. Confidence: confirmed.
- Details:
  - Launch at login uses `SMAppService.mainApp.register()`. That only starts the app at login.
  - There is no KeepAlive agent and no crash handler. A crash leaves the menu bar item gone until the user relaunches by hand.
  - This is why crashes read as "the app turned off". The circuit breaker only does something on a manual relaunch.
- Fix: add a small LaunchAgent with `KeepAlive { SuccessfulExit = false }` plus a throttle, or a watchdog helper. This is not a substitute for fixing the crashes.

**5. `RigTranslateKeyCode` calls TIS off the main thread**
- Location: `WindowSwitcherModule.swift:358-366` (called from the tap handler thread), `PlatformCBridge.m:190-222`
- Category: crash. Severity: high. Confidence: likely.
- Trigger:
  - With the switcher overlay open, the user types a letter. The key handler runs on the tap thread and reaches `translateSearchChar`, which calls `TISCopyCurrentASCIICapableKeyboardLayoutInputSource` and `TISGetInputSourceProperty`.
  - Since macOS 14 these TIS calls assert main-queue (`dispatch_assert_queue_fail`).
  - The callers in my files (`KeyCodeTable.label` via SwiftUI) are on main and fine.
- Fix: cache the layout data on main and refresh it on `kTISNotifySelectedKeyboardInputSourceChanged`. Use only `UCKeyTranslate` on the tap thread.

**6. Keycap recording can leave all hotkeys suspended**
- Location: `KeycapRecorder.swift:34`, `KeycapRecorder.swift:46-49`, `ModuleHost.swift:127-134`
- Category: silent-stop. Severity: medium. Confidence: possible.
- Trigger:
  - Recording suspends the Carbon hotkeys and the event tap, and installs a local key monitor.
  - If the Settings window is closed or ordered out while recording, `onDisappear` may not fire. The window is reused (`isReleasedWhenClosed = false`) and its content is not removed.
  - If it does not fire, every shortcut stays off until the user starts and stops recording again. The monitor also stays installed.
  - Clicking a second recorder while one is active makes the first one's stop resume the hotkeys while the second still shows "recording".
- Fix: use a window `willClose` observer, or a host-owned recording state with a timeout.

**7. A throwing `start()` leaves resources behind, and `.error` is never retried**
- Location: `ModuleHost.swift:205-210`
- Category: leak / silent-stop. Severity: medium. Confidence: likely.
- Details:
  - The catch block unbinds hotkeys and removes handlers, but never calls `mod.stop()`.
  - Any timer, observer or task created before the throw keeps running, and "Try Again" starts a second set.
  - The state stays `.error` until the user retries or a permission changes.
- Fix: call `await mod.stop()` in the catch, and add a bounded automatic retry.

**8. A hanging `start()` or `stop()` stalls everything**
- Location: `ModuleHost.swift:136-140`, `ModuleHost.swift:195`, `ModuleHost.swift:78-93`, `RigApp.swift:44-53`
- Category: hang. Severity: medium. Confidence: possible.
- Trigger:
  - `reconcileAll` starts modules one at a time with no timeout.
  - One suspended continuation (XPC, a permission prompt) blocks every later module.
  - That module's `activeReconciles` entry stays set, so toggles do nothing.
  - On quit, `applicationShouldTerminate` returns `.terminateLater` and awaits each `stop()`. A hung `stop()` means the app never exits, and a Sparkle update cannot relaunch.
- Fix: wrap start and stop in a timeout (about 10 seconds) and start modules concurrently or independently.

**9. Config load failure silently resets everything and overwrites the file**
- Location: `ConfigStore.swift:24`, `ConfigStore.swift:277-284`
- Category: other. Severity: medium. Confidence: confirmed.
- Details:
  - Any decode error returns `nil`, so the app falls back to an empty `RigConfig()`.
  - Onboarding appears again. The next save overwrites the user's file with the defaults.
  - The writes themselves are atomic (`.atomic`), so a crash cannot corrupt `config.json`. The 150 ms debounce window can lose the last change.
- Fix: back up the bad file to `config.json.corrupt-<date>` before falling back, and decode per field.

**10. Config switches and external edits are not reconciled**
- Location: `ConfigStore.swift:58-75`, `ConfigStore.swift:253-262`, `SettingsView.swift:31`, `SettingsView.swift:76`
- Category: silent-stop. Severity: low-medium. Confidence: confirmed.
- Details:
  - Choosing a new config folder, using the default location, or an external edit of a synced custom-folder file calls `onConfigChanged(nil)`.
  - That only reloads running modules and rebinds hotkeys.
  - The `enabledModules` changes are not applied until relaunch. Only Import calls `reconcileAll`.
- Fix: call `reconcileAll` after reloading config from disk.

**11. `JSONValue.intValue` traps on huge or non-finite numbers**
- Location: `RigConfig.swift:55`, `DisplayControlModule.swift:451`
- Category: crash. Severity: low-medium. Confidence: confirmed.
- Trigger:
  - A hand-edited or imported config with something like `"brightnessStep": 1e30` makes `Int(n)` trap.
  - It happens in `DisplayControl.start`, so the circuit breaker catches it after two launches.
- Fix: use `Int(exactly:)` or clamp.
- Related latent issue: `.number(NaN)` makes the whole config encode fail, so every save silently fails. Nothing in the code today produces NaN.

**12. Config and sentinel disk IO runs on the main thread**
- Location: `ConfigStore.swift:202-215` (`writeToDisk`), `CircuitBreaker.swift:18-29`, `ConfigStore.swift:277-284`
- Category: hang. Severity: low-medium. Confidence: possible.
- Trigger:
  - With a custom config folder on a network or cloud-synced volume that is offline, launch or every save blocks the UI.
  - `isTripped` and `recordStartAttempt` also do file IO on main for each module.
  - The sentinels live inside the custom folder, so crash counters sync between Macs.
- Fix: move the sentinels to a local, fixed path and do writes off-main.

**13. Smaller items**
- `HUDController.swift:37-44` (low): the fade-out completion calls `orderOut` even if a new HUD was shown mid-fade, so the new HUD vanishes early.
- `SettingsView.swift:128-129, 354-359` (low): active permission polling (1.5 s, runs `SMAppService`, IOHID and file checks) may keep running after the Settings window is closed. The window is hidden, not torn down, so `onDisappear` may never fire.
- `ModuleHost.swift:116-125` (low): `setLaunchAtLogin` swallows the register error, so the config says "on" even if registration failed.
- `PermissionCenter.swift:211-236` (low): `relaunchApplication` terminates the app even if `openApplication` failed.
- `CarbonHotkeyEngine.swift:28-40` (low): a failed `RegisterEventHotKey` (conflict) returns `nil` and the shortcut is silently dead. A failed re-registration in `resume()` leaves `ref = nil` permanently, with no UI signal.
- `ModuleHost.swift:58-62` (low): every pin or hotkey change reloads config for all running modules and re-registers every Carbon hotkey. This is churn, not a bug.

## Checked and safe

- **Dictionary(uniqueKeysWithValues:), try!, as!, fatalError, force unwraps:** none in my files. `context`, `pointerLane` and `keyboardLane` are implicitly unwrapped but always set in `init`.
- **Collections:** no `removeFirst`/`removeLast`, no unchecked subscripts, no `a..<b` ranges. `movePinnedControlCenterModule` uses SwiftUI's `move(fromOffsets:)`, which is safe.
- **Numeric conversions:**
  - `UInt32(event.getIntegerValueField(.keyboardEventKeycode))` is non-negative.
  - `UInt16(kVK_*)` and `UInt32(cmdKey)` are constants.
  - `Int(duration * 1000)` in `HUDController` only ever gets constant durations.
  - `SystemHotkeyReader` uses NSNumber `uint32Value`/`uint64Value`, which truncate and never trap, and `Int(idStr)` is optional.
- **Mask shifts:** `1 << rawValue` in the event masks cannot overflow.
- **Carbon engine:**
  - Hotkey IDs come from a wrapping counter and a dictionary keyed by unique ID.
  - The C callback runs on the main thread and hops through `Task { @MainActor }`.
  - Register and unregister are balanced, including suspend and resume.
- **Event tap thread safety:**
  - Handler arrays are copied under `handlersLock`.
  - The generation counter handles start/stop races.
  - A stop between `CFRunLoopAddSource` and `CFRunLoopRun` ends with an immediate return, not a hang.
  - Disable-by-timeout and disable-by-user-input are both handled (re-enable up to 4 times).
  - `Unmanaged.passUnretained(self)` is safe because lanes live as long as the engine.
- **Media-key parser:** every TLV read is bounds-checked and `CFRelease(data)` is balanced.
- **Actor isolation:**
  - `PermissionCenter` observers use `queue: .main` and hop via `Task`.
  - `EventTapEngine.onTapFailure`, `ConfigStore` save work items and the directory watcher all hop to the main actor.
  - The `NSEvent` global monitor hops via `Task`. The local monitors run on main.
  - No `MainActor.assumeIsolated` in my files.
- **Retain cycles:** the closures I checked use `[weak self]`. The `ModuleContext.host` reference is weak. The tap handler closures hold only a weak `self`.
- **Config write atomicity:** `Data.write(options: .atomic)` is used for the config, and `String.write(atomically:)` for the sentinels.
- **SettingsWindowController:** pane indices are guarded by the enum.
- **StatusBarController, ControlCenterView:** no traps. `FloatingPanelController` clamps with `max`/`min` and reads NSScreen safely. `ControlCenterView` calls `makeControls` on every render (design note, not a bug).
- **SparkleUpdater:** only starts when the feed URL and public key are in the plist.
