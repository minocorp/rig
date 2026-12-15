# 로컬 증거 — 2026-12-15

환경: macOS 27.3, Xcode 27.3 SDK, Apple Silicon 노트북, 외장 모니터 없음, 계정 1개(기존 권한 유지 상태). "동작한다"는 결과는 이 환경에서만 성립합니다. 26.x, Intel, 데스크톱 맥, 외장 모니터, 새로 설치한 계정의 권한 흐름은 대표하지 못합니다.

| # | 확인 | 방법 | 결과 |
|---|---|---|---|
| 1 | 사설 심볼 | dlopen/dlsym C 프로그램 | `_AXUIElementGetWindow`, `IOAVServiceCreateWithService/ReadI2C/WriteI2C`, `DisplayServicesGet/SetBrightness`, `AudioHardwareCreateProcessTap` 모두 RESOLVES |
| 2 | CGVirtualDisplay | NSClassFromString | CGVirtualDisplay, Descriptor, Settings, Mode 모두 present |
| 3 | 메뉴바 창 소유 | CGWindowListCopyWindowInfo(.optionAll) | status level(25) 창: `MenuBarAgent` 2056×39 1개 + Rig 패널. 앱별 status item 창 없음. `MenuBarAgent.app`은 /System/Library/CoreServices에 있음 |
| 4 | 마우스 설정 | MouseExtension.appex Localizable.loctable | "Pointer acceleration", "Scrolling Speed", "Natural scrolling" |
| 5 | 스크롤 방향 키 | MouseExtension과 TrackpadExtension 바이너리 strings | 둘 다 `com.apple.swipescrolldirection`을 씀(공유) |
| 6 | 키보드 | KeyboardSettings strings | "Automatically switch to a document’s input source", "Use the Caps Lock key to switch to and from last used Latin input source", "Modifier Keys", "Text Replacements…" |
| 7 | 메뉴바 설정 | ControlCenterSettings strings | "Allow in the Menu Bar", "Automatically hide and show the menu bar", "Show menu bar background", "System and app controls can be configured to appear in both Control Center and the menu bar.", "When Space Allows", Live Activities in Menu Bar |
| 8 | 데스크톱·타일링 | DesktopSettings strings | "Drag windows to left or right edge of screen to tile", "Hold ⌥ key while dragging windows to tile", "Tiled windows have margins", "Drag windows to menu bar to fill screen", Show Items "On Desktop" |
| 9 | 창 메뉴 | AppKit MenuCommands.loctable | "Move & Resize", "Fill", "Center", "Return to Previous Size", "Quarters", "Left/Right/Top/Bottom & Quarters", "Tile Window to Left/Right of Screen". third/sixth 관련 문자열 없음 |
| 10 | 배터리 | PowerPreferences BatteryUI.loctable | "Your Mac will charge to %@ limit", "Set Limit to %@", "Prevent your Mac from automatically sleeping when the display is off", Low Power / High Power |
| 11 | Spotlight | SpotlightPreferenceExtension strings | "Clipboard history is available in Spotlight", "Clear Clipboard History", "Results from Clipboard" |
| 12 | 사운드 | Sound.appex strings | 출력·입력 장치, 볼륨, 밸런스, 알림 장치만 있음. 앱별 항목 없음 |
| 13 | 디스플레이 | DisplaysExt strings | "More Space", "Show all resolutions", "HDR", "Dynamic resolution", "Brightness Control" |
| 14 | Finder | LocalizableMerged.strings | "Copy as Pathname", "Move Item Here" |
| 15 | 개인정보 보호 | SecurityPrivacyExtension strings | "System & App Protection Override", "Control Your Entire Mac and All Apps", "Always / Ask First / Not Allowed", "App activity will always appear in the menu bar", "Paste from Other Apps", "Input Monitoring". TCC `kTCCServiceAccessibilityPerTarget` |
| 16 | 딥링크 앵커 | SecurityPrivacyExtension 바이너리 strings | Privacy_Accessibility, Privacy_AccessibilityApps, Privacy_Pasteboard, Privacy_ScreenCapture, Privacy_AudioCapture, Privacy_AllFiles, Privacy_AppContainer 있음. Privacy_ListenEvent는 찾지 못함 |
| 17 | SDK AX | AXUIElement.h | `kAXTrustedCheckOptionTargetBundleIdentifier`, `kAXTrustedCheckTargetAllApplications` API_AVAILABLE(macos(27.3)). AXIsProcessTrusted 의미 변경 문서 |
| 18 | SDK 상태 아이템 | NSStatusItem.h, NSStatusItemExpandedInterfaceSession.h | `expandedInterfaceDelegate`, `expandedInterfaceSession` (macos 27.0) |
| 19 | SDK ScreenCaptureKit | SCClipBufferingOutput.h, SCRecordingEditor.h, SCStream.h | 클립 버퍼링(최대 15초 내보내기), 시스템 녹화 편집기, `isCapturing`, `microphoneEnabled` (27.0) |
| 20 | SDK 기타 | NSApplication.h, NSScreen.h, NSWindow.h | `.disableScreenCornerInteractions`(27.0), `touchCapabilities`(27.0), `disablesDirectTouchSystemGestures`(27.3) |
| 21 | SDK CGWindowListCreateImage | CGWindow.h | SCREEN_CAPTURE_OBSOLETE(10.5,14.0,15.0). Rig 코드는 사용하지 않음 |
| 22 | 시스템 앱 | ls /System/Applications | Apps.app(com.apple.apps.launcher)과 Clock.app 있음, Launchpad 없음 |
| 23 | Carbon 핫키 | RegisterEventHotKey 테스트 | ⌥Tab, ⌃⌥K 모두 status 0(등록 성공). 실제 발동은 미확인 |
| 24 | pmset | pmset -g | 실행 중인 시스템 값만 확인. disablesleep은 sudo가 필요해 확인하지 못함 |
| 25 | 구분자 숨김 트릭 (3회 시도, **V1–V18로 대체됨**) | 테스트 앱: 상태 아이템 + 구분자 length=10000 + screencapture | **결론 못 냄.** 1차: 구분자 왼쪽에 있던 건 시스템 Live Activity 알약뿐이었고, 늘어난 구분자 자신만 사라짐. 2차(아이템 4개): 메뉴바가 꽉 차서 테스트 아이템이 모두 네이티브 « 오버플로 안으로 들어감(27.3 오버플로 존재 확인). AppKit 프레임 값도 신뢰할 수 없음(겹친 좌표). 3차: 화면이 검게 찍힘. Rig는 같은 10_000 값을 씀(MenuBarManagerModule.swift:111, :278). 스크린샷은 사용자의 메뉴바 앱이 찍혀 있어 저장소에 두지 않음 |
| 26 | DisplayServices 읽기 | DisplayServicesGetBrightness(CGMainDisplayID) | ret=0, brightness=1.000, 내장 디스플레이, 온라인 디스플레이 1개(외장 없음, DDC 실측 불가) |
| 27 | Pasteboard 정책 | NSPasteboard.general.accessBehavior (터미널에서 실행한 CLI) | 2 = alwaysAllow (터미널 앱 기준이므로 Rig 값은 아님) |
| 28 | Rig 클립보드 폴링 | ~/Library/Application Support/Rig/clipboard/history.json의 mtime만 확인(내용은 읽지 않음) | 2026-12-15 17:25 갱신. 27.3에서 실행 중인 Rig가 클립보드를 기록하고 있음 |
| 29 | Writing Tools | ls /System/Library/ExtensionKit/Extensions | WritingToolsAppIntentsExtension.appex 있음 |
| 31 | 네이티브 포인터 가속 키 | strings MouseExtension | `HIDUseLinearScalingMouseAcceleration` (Rig가 쓰는 `com.apple.mouse.linear`와 다른 키) |
| 32 | 27.3 « 오버플로의 주인 | Rig 설정·코드와 실행 중인 프로세스 확인 | Rig 설정에서 menuBar 모듈 꺼짐(config.json mtime 15:04, 변경 없음). Rig 토글 아이콘은 단일 chevron.left/right. 서드파티 메뉴바 관리자 프로세스 없음 → «는 시스템 것으로 추정 |
| 33 | 기본값 저장 여부 | ConfigStore.decodeModuleConfig 코드 | 모듈 설정이 없으면 기본값을 반환하고 파일에 쓰지 않음. 기본값을 바꾸면 기존 사용자에게도 적용됨 |
| 34 | 27 숨기기 API 존재 (**실행 결과는 V4–V8**) | dlopen MenuBarClientCore + NSClassFromString + instancesRespondToSelector (실행 안 함) | `MBAssessmentModeConfiguration`, `MBAssessmentModeAssertion`, `initWithAllowedSystemItems:allowedBundleIdentifiers:`, `activateWithConfiguration:completionHandler:`, `invalidate` 모두 있음 |
| 35 | "Allow in the Menu Bar" 저장 위치 | ~/Library/Group Containers/group.com.apple.controlcenter/.../group.com.apple.controlcenter.plist 구조만 읽음 | `trackedApplications`(bplist): 항목마다 bundle, location, menuItemLocations, isAllowed. 테스트 앱 mbtest4가 이 목록에 추가됨(부작용, 수정하지 않음) |
| 30 | 배포 바이너리 아키텍처 | lipo -archs /Applications/Rig.app/... | Rig, RigMonitorWorker 모두 x86_64 arm64 (universal). cask: depends_on macos ">= :tahoe", 아키텍처 제한 없음 |


## 가상 머신 검증 (Tart, 2026-12-15)

호스트에서 만든 테스트 앱(`-target arm64-apple-macos26.0`, ad-hoc 서명)을 일회용 VM에 넣어 실행했습니다. 이미지는 `ghcr.io/cirruslabs/macos-*-base:latest`입니다. 사용자 이름은 admin이고, SIP는 꺼져 있고, 자동화용 설정이 들어 있습니다. 권한은 VM의 TCC.db에 직접 넣었습니다. 테스트 앱 AAA와 BBB는 제목만 있는 상태 아이템 하나씩입니다.

| # | OS | 확인 | 결과 |
|---|---|---|---|
| V1 | 27.2 (26B123) | 상태 아이템 창 | CGWindowList의 상태 레벨(25) 창은 0개입니다. MenuBarAgent의 1024×30 창 하나만 레벨 24에 있습니다. 앱 안에서 본 `button.window.windowNumber`는 4294967296(창 없음)이고, `frame`은 실제 위치와 1pt 안쪽으로 맞습니다 |
| V2 | 27.2 | 앱별 `kAXExtrasMenuBarAttribute` | AAA와 BBB 모두 `AXMenuBarItem`/`AXMenuExtra`로 위치와 크기가 나옵니다(AAA x=739 w=49). Spotlight는 `com.apple.campo`("Siri") 프로세스에서 나옵니다. MenuBarAgent는 위치만 있는 `AXHostingView` 그룹 2개(제어 센터와 시계 영역)를 돌려줍니다 |
| V3 | 27.2 | 그 요소에 `AXPress` | 메뉴가 실제로 열립니다(스크린샷 확인). 반환값은 `-25204`(kAXErrorCannotComplete)입니다. 메뉴 추적이 끝날 때까지 응답하지 않기 때문입니다. Rig의 `performAXPress`는 이 경우를 실패로 처리합니다(`MenuBarManagerModule.swift:629-630`) |
| V4 | 27.2 | `MBAssessmentModeAssertion`, 허용 목록 [AAA] | 활성화 오류는 nil입니다. AAA만 남고 BBB, Spotlight, 제어 센터, 시계가 모두 사라집니다. `invalidate`를 하면 모두 돌아옵니다 |
| V5 | 27.2 | 실행 중 `kill -9` | 3초 안에 모든 아이템이 돌아옵니다. 프로세스가 비정상 종료돼도 숨김이 남지 않습니다 |
| V6 | 27.2 | `allowedSystemItems` 번호 | 2는 시계, 8은 제어 센터입니다(1, 3–7, 9, 10은 VM에 대응하는 항목이 없음). 0–200을 한꺼번에 넘겨도 오류가 없고 시스템 아이템이 모두 남습니다 |
| V7 | 27.2 | 실행 위치 | `~/AP.app`(Applications 밖)에서도 동작했습니다. Hidden Bar 문서의 "/Applications 필요" 조건은 이 테스트에서는 재현되지 않았습니다 |
| V8 | 27.2 | 손쉬운 사용 권한 없이 | TCC에서 Accessibility 항목을 지운 뒤에도 V4와 같이 동작합니다. 숨기기 자체에는 권한이 필요 없습니다. 아이템 목록을 읽을 때만 필요합니다 |
| V9 | 26.6.2 (25G83) | 상태 아이템 창 소유자 | AAA, BBB, Spotlight, 시계, 그리고 Rig 자신의 아이템 3개(main, toggle, divider)까지 **모든 상태 아이템 창의 `kCGWindowOwnerPID`가 Control Center(395)**입니다. 창 이름은 서드파티가 `Item-0`이고, Rig는 `autosaveName`입니다. 앱 안에서 본 `windowNumber`는 27과 같이 4294967296이라, Rig가 자기 창을 번호로 빼는 코드(`MenuBarManagerModule.swift:447-453`)가 동작하지 않습니다 |
| V10 | 26.6.2 | 앱별 `kAXExtrasMenuBarAttribute` | 각 앱이 자기 아이템을 돌려줍니다(AAA x=633 w=49, 창 x=634 w=47). Control Center의 extras에는 시계와 제어 센터 외에 크기 0인 항목이 6개 있습니다. Rig의 현재 클릭 경로는 소유 PID(Control Center)의 extras에서 x 거리로 고르므로 다른 아이템을 누르게 됩니다(`:606-660`) |
| V11 | 26.6.2 | Rig Debug 빌드 접기(토글에 AXPress) | **숨기기가 동작합니다.** AAA와 BBB가 x=-4396, -4350으로 밀려나 화면에서 사라집니다. 구분자 창은 폭 5016(10000을 요청했으나 줄어듦)으로 화면 밖에 있습니다. 토글, Rig 아이콘, Spotlight, 제어 센터, 시계는 그대로입니다. 다시 누르면 원래대로 돌아옵니다 |
| V12 | 26.6.2 | 숨겨진 아이템에 AXPress | -25204가 반환되고 화면에는 메뉴가 보이지 않습니다. 숨긴 아이템을 누르려면 먼저 펼쳐야 합니다 |
| V13 | 26.6.2 | 보이는 아이템에 AXPress | 메뉴가 열립니다(스크린샷 확인). 반환값은 27과 같이 -25204입니다 |
| V14 | 26.6.2 | `MenuBarClientCore` | 프레임워크가 없습니다(dlopen 실패). 27 방식은 26에서 쓸 수 없습니다 |

이미지 다이제스트: tahoe-base `sha256:f747a1980f56…`, golden-gate-base `sha256:75b5f048b350…`. 두 VM 모두 기본 이미지에 26.6.2와 27.2가 들어 있어 26.0이나 27.3과는 다를 수 있습니다. 27.3의 앱별 손쉬운 사용 권한은 VM에서 확인하지 못했습니다.

**수정한 Rig로 다시 확인 (같은 날, 같은 이미지)**. Debug 빌드, 설정은 `enabledModules: ["menuBar"]`, 자동 접기 끔. Rig를 먼저 실행하고 AAA, BBB를 실행해 구분자 왼쪽에 놓았습니다. 단축키는 테스트 앱이 CGEvent로 보냈고(⌃⌥B 접기, ⌃⌥⇧B 검색), 목록 클릭은 마우스 이벤트로 했습니다.

| # | OS | 확인 | 결과 |
|---|---|---|---|
| V15 | 26.6.2 | 접기·펼치기 | 고치기 전과 같이 AAA와 BBB가 사라지고 돌아옵니다 |
| V16 | 26.6.2 | 접힌 상태의 검색 목록 | ProbeItemB(BBB, Hidden), ProbeItemA(AAA, Hidden), Spotlight, Control Center, Control Center(Clock). 실제 앱 이름이 나오고 Rig 자기 아이템은 없습니다. 숨긴 ProbeItemB를 클릭하면 아이콘이 펼쳐지고 BBB 메뉴가 열립니다 |
| V17 | 27.2 | 접기·펼치기 | 접으면 AAA와 BBB만 사라지고 Rig 아이콘, Spotlight, 제어 센터, 시계는 남습니다. 설정에 `visibleApps: ["ai.minocorp.rig", "com.apple.campo"]`가 저장됩니다. 펼치면 모두 돌아옵니다 |
| V18 | 27.2 | 접힌 상태의 검색 목록 | ProbeItemB(Hidden), ProbeItemA(Hidden), Siri(Spotlight). 숨긴 ProbeItemB를 클릭하면 아이콘이 펼쳐지고 BBB 메뉴가 열립니다. 시계와 제어 센터는 MenuBarAgent 영역이라 27 목록에는 나오지 않습니다 |

VM에서는 합성 키 입력이 Rig 검색 창에 들어가지 않았습니다(Finder가 앞에 있음). 이 경로는 이번 변경과 관계없어 클릭으로 대신 확인했습니다. 스크린샷이 `tart-guest-agent`의 화면 기록 확인 창을 띄워서, 측정 전에 그 창(UserNotificationCenter)을 종료했습니다.

**추가 확인 (같은 날, 27.2 VM `agent-…-mb27c`)**. 고문 검토에서 나온 "접힌 상태가 시간이 지나도 유지되는가"와 Hidden Bar 문서의 주의 사항을 직접 확인했습니다.

| # | OS | 확인 | 결과 |
|---|---|---|---|
| V19 | 27.2 | 접힌 상태에서 `killall MenuBarAgent` | MenuBarAgent가 다시 뜬 뒤에도 AAA와 BBB는 숨겨진 채입니다. Rig가 다시 할 일은 없습니다 |
| V20 | 27.2 | 접힌 상태에서 제어 센터 클릭 | 정상으로 열립니다 |
| V21 | 27.2 | 접힌 상태에서 시계 클릭 | 반응이 없었습니다. 하지만 펼친 상태에서 클릭해도 알림 센터 패널이 보이지 않았습니다. VM이 패널을 그리지 않기 때문입니다. 그래서 "접힌 동안 시계가 무시된다"는 VM으로 확인하지 못했고, Hidden Bar의 보고(#410, 27.2.1에서 측정)에 기댑니다. AXPress로 누른 결과도 한 번은 강조되고 한 번은 안 되는 등 일정하지 않았습니다. **수정**: 제한이 걸린 동안 시계 근처(Hidden Bar가 잰 여유 6pt/24pt)를 클릭하면 Rig가 아이콘을 펼칩니다. 그다음 클릭은 평소처럼 알림 센터를 엽니다. 수정한 빌드로 시계를 클릭하면 펼쳐지는 것을 확인했습니다. 자동으로 한 번 더 누르는 동작은 넣지 않았습니다. 확인할 수 없고, 잘못하면 열린 패널을 다시 닫기 때문입니다 |
| V22 | 27.2 | Rig를 `~/Downloads`에서 실행하고 접기 | 허용 목록에 Rig가 있는데도 **Rig 자신의 토글(>)이 사라집니다**. 단축키로만 펼칠 수 있습니다. Hidden Bar가 27.2에서 잰 것과 같습니다("/Applications 안의 앱만 번들 ID로 인식"). **수정**: /Applications 밖이면 숨기지 않고 "Move Rig to Applications" HUD와 설정 안내를 보여 줍니다. 수정한 빌드로 확인했습니다 |
| V23 | 27.2 | 시험 모드 중 마이크 녹음 | 메뉴바 오른쪽 끝의 주황 점은 남습니다. Hidden Bar가 말하는 "녹음 중인 앱 이름 캡슐"은 VM에서는 펼친 상태에서도 나타나지 않아, 숨겨지는지는 확인하지 못했습니다 |
| V24 | 27.2 | 녹음 시작 감지 | 각 오디오 프로세스의 `kAudioProcessPropertyIsRunningInput` 값은 맞지만, 그 값의 변경 알림은 오지 않았습니다. 기기의 `kAudioDevicePropertyDeviceIsRunningSomewhere` 알림은 왔습니다. **수정**: 기기 알림이 오면 프로세스 값을 다시 읽습니다. 수정한 빌드로, 접힌 상태에서 녹음을 시작하면 Rig가 아이콘을 펼치는 것을 확인했습니다 |
| V25 | 27.2 | 검색 목록의 시스템 아이템 | MenuBarAgent의 그룹 안까지 읽도록 고친 뒤 Clock과 Control Center가 목록에 나옵니다. 이 항목은 앱 허용 목록에 넣지 않고 항상 "보임"으로 표시합니다 |
| V26 | 호스트 27.3 / 27.2 VM | 27.3 SDK 상수 | `kAXTrustedCheckOptionTargetBundleIdentifier`와 `kAXTrustedCheckTargetAllApplications`는 27.3 SDK에만 있습니다. CI와 릴리스는 Xcode 26.6(SDK 26.5)으로 빌드하므로(`gh run view` 로그) 그대로 두면 컴파일이 깨집니다. **수정**: `PlatformCBridge`에서 `dlsym`으로 찾습니다. 호스트(27.3)에서는 두 심볼을 찾고, 27.2에서는 없어서 `AXIsProcessTrusted`로 돌아갑니다 |

**27.3에서 확인 (같은 날)**. 27.2 기본 이미지에서 `softwareupdate`로 macOS 27.3(26C62)으로 올린 VM입니다. 기본 이미지에 27.3이 없어서 이렇게 했습니다.

| # | OS | 확인 | 결과 |
|---|---|---|---|
| V27 | 27.3 | API와 상수 | `MBAssessmentModeConfiguration`·`MBAssessmentModeAssertion`의 메서드가 27.2와 같습니다. `dlsym`으로 27.3 권한 상수 두 개를 찾습니다 |
| V28 | 27.3 | 시험 모드 API로 숨기기 | 허용하지 않은 BBB, AAA, Spotlight가 사라지고 제어 센터와 시계는 남습니다. 해제하면 돌아옵니다. **27.3에 새로 생긴 "다른 앱을 제어하는 앱" 표시(파란 캡슐과 앱 수)도 숨겨집니다**. 시스템 아이템 번호 0–255를 모두 허용해도 마찬가지입니다 |
| V29 | 27.3 | 기존 방식의 전체 권한을 받은 Rig | "모든 앱" 확인이 참입니다. 검색 목록에 ProbeItemB, ProbeItemA, Siri(Spotlight), Control Center, Clock이 나옵니다. 접기와 펼치기가 됩니다. 이번 배치에서는 구분자 왼쪽에 앱이 없어서, Rig를 통해 실제로 숨겨지는 것까지는 27.3에서 보지 못했습니다. 숨기는 동작은 V28에서 API로 확인했습니다 |
| V30 | 27.3 | 앱별 권한만 준 상태 | **재현하지 못했습니다.** TCC.db에 `kTCCServiceAccessibilityPerTarget` 행만 넣으면 모든 앱 권한처럼 동작했습니다. 기존 행을 `auth_value` 3으로 두어도 마찬가지였고, 0으로 두면 권한이 아예 없었습니다. System Settings에서 실제로 앱별로 허용한 상태를 봐야 합니다 |

**최종 빌드로 다시 확인 (같은 날, 새 VM 두 대)**. 위 수정을 모두 넣은 Debug 빌드입니다. 새 26.6.2와 27.2 VM에서 Rig를 먼저 실행하고 AAA, BBB를 실행했습니다.

| # | OS | 확인 | 결과 |
|---|---|---|---|
| V31 | 26.6.2 | 접기, 검색 목록, 행 클릭 | 접으면 AAA와 BBB가 사라집니다. 목록은 ProbeItemB(Hidden), ProbeItemA(Hidden), Spotlight, Control Center, Control Center(Clock)이고 중복이 없습니다. 숨긴 ProbeItemB 행을 누르면 펼쳐진 뒤 BBB 메뉴가 열립니다. Control Center 행은 제어 센터를 엽니다. Clock 행은 알림 센터를 엽니다("Edit Widgets"가 보임) |
| V32 | 27.2 | 접기, 검색 목록 | 접으면 AAA와 BBB만 사라지고 나머지는 남습니다. 목록은 ProbeItemB(Hidden), ProbeItemA(Hidden), Siri(Spotlight), Control Center, Clock입니다 |
| V33 | 27.2 | 행 클릭 | 숨긴 ProbeItemB 행을 누르면 펼쳐진 뒤 BBB 메뉴가 열립니다. Control Center 행은 접힌 상태와 펼친 상태 모두에서 제어 센터를 엽니다. Clock 행은 접힌 상태에서 먼저 펼칩니다. 알림 센터가 열렸는지는 VM이 패널을 그리지 않아 보지 못했습니다 |

**서명·공증한 2.2.0 시험 빌드로 확인 (같은 날)**. `release.yml`을 `dry_run`으로 돌려 받은 DMG입니다(빌드 5). 26.6.2 VM과 27.3(26C62) VM에 설치하고, 2.1.0 형식 설정 파일(schemaVersion 2, 두 모듈 설정 없음)을 미리 넣은 뒤 실행했습니다.

| # | OS | 확인 | 결과 |
|---|---|---|---|
| V34 | 26.6.2, 27.3 | 아키텍처, 서명, 공증 | 앱 실행 파일은 `arm64`만 있습니다. 버전 2.2.0 (5). `codesign --verify` 통과, `spctl`은 "Notarized Developer ID"로 허용합니다 |
| V35 | 26.6.2, 27.3 | 설정 마이그레이션 | 실행 뒤 `config.json`이 schemaVersion 3으로 저장되고 `windowManager.snapOnDrag: true`, `macosTweaks.finderCopyPathEnabled: true`가 들어갑니다. 기존 사용자의 동작은 그대로입니다 |
| V36 | 26.6.2 | 메뉴바 접기, 목록 | 접으면 AAA는 x=-4342, BBB는 x=-4388로 밀려납니다(구분자 폭 5002). 펼치면 642, 596으로 돌아옵니다. 목록은 ProbeItemB(Hidden), ProbeItemA(Hidden), Spotlight, Control Center, Control Center(Clock)입니다 |
| V37 | 27.3 | 클립보드 기록 | 새로 설치한 Rig가 권한 요청 없이 `pbcopy`로 복사한 글을 `history.json`에 기록합니다. "Paste from Other Apps" 확인 창은 뜨지 않았습니다 |
| V38 | 27.3 | 메뉴바 접기, 표시기 | 펼친 상태에서는 BBB, AAA와 27.3의 "다른 앱을 제어 중" 파란 캡슐이 보입니다. 접으면 셋 다 사라지고 Rig의 구분자·토글, Spotlight, 제어 센터, 시계는 남습니다. 설정에 붙인 표시기 안내가 맞습니다. 목록은 ProbeItemB(Hidden), ProbeItemA(Hidden), Siri(Spotlight), Control Center, Clock입니다 |
| V39 | 27.3 | 권한 요청 경로 | 권한 행을 지우고 Rig를 다시 실행하면, 시작할 때의 권한 확인이 로그에 `api=IsProcessTrustedForAllApplications`로 찍힙니다. SDK 26.5로 빌드했는데도 27.3 상수를 찾는다는 뜻입니다. 설정의 "Open System Settings…"를 누르면 System Settings가 "System & App Protection Override" 목록을 엽니다. 하지만 요청 창은 뜨지 않았고, Rig가 목록에 추가되지도 않았습니다. `universalAccessAuthWarn`은 `phase=noShow`, `recentlyDenied`, `notEntitled`를 남겼습니다. 처음 보는 번들 ID의 시험 앱 두 개(기존 API, "모든 앱" API)도 똑같았고 목록에 추가되지 않았습니다. VM이 요청을 막는 것으로 봅니다. **27.3에서 처음 권한을 주는 흐름은 아직 실제로 보지 못했습니다** |
| V40 | 27.3 | 기존 방식 권한, 권한 삭제 | 기존 행이 있으면 `decision=allowed skip=globalAllowed`이고 권한 화면은 "Allowed"입니다. 행을 지우면 Rig는 허용 안 됨으로 바뀌고 "업데이트 뒤 권한이 깨졌다" 안내를 띄웁니다. 이 설치에서 한 번 허용된 적이 있어서 나오는 정상 동작입니다 |
| V41 | 27.3 | 앱별 권한만 준 상태 | **다시 재현하지 못했습니다.** 시스템 TCC.db에 Finder 대상 `kTCCServiceAccessibilityPerTarget` 행(대상 코드 서명 포함)을 넣으면 `universalAccessAuthWarn`은 읽지만(records=1) Rig의 확인은 `result=0 access=none`입니다. 사용자 TCC.db는 sudo로도 열리지 않습니다 |

**실제 2.1.0에서 올리기와 자동 붙여넣기 (같은 날, 26.6.2 VM)**. 고문 검토에서 "손으로 만든 설정 파일만 시험했다"는 지적을 받고 다시 확인했습니다.

| # | OS | 확인 | 결과 |
|---|---|---|---|
| V42 | 26.6.2 | 공개된 2.1.0에서 2.2.0으로 | Rig 앱, 설정 폴더, defaults를 지우고 GitHub의 2.1.0 DMG를 설치했습니다. 온보딩을 기본 선택 그대로 마치면 `config.json`이 생깁니다(schemaVersion 2, `modules` 비어 있음, `enabledModules` 6개, windowManager 포함). 2.2.0 시험 빌드를 덮어 실행하면 마이그레이션은 메모리에서 적용되고, 종료할 때 schemaVersion 3과 두 키 true가 저장됩니다. 저장 전에 강제로 끝나도 다음 실행에서 다시 적용됩니다. 2.1.0은 온보딩을 마칠 때 파일을 쓰고(`flushNow`) 그전에는 모듈이 모두 꺼져 있습니다. 그래서 파일이 없는 2.1.0 사용자를 새 사용자로 취급하는 것이 맞습니다 |
| V43 | 26.6.2 | 자동 붙여넣기 | TextEdit에서 ⌃⌥V 기록 창을 열고 Return으로 고른 항목("bravo-2")이 붙습니다. ⌃⌥P 일반 텍스트 붙여넣기("charlie-3")도 됩니다. 26에는 27.3 상수가 없어서 `AXIsProcessTrusted`로 확인하는 경로입니다 |
| V44 | 호스트 27.3 | "모든 앱" 권한이 있을 때 대상별 확인 | 전체 권한을 가진 프로세스에서 요청 창 없이 확인하면, Finder, TextEdit, 설치되지 않은 번들 ID 모두 참입니다. 그래서 전체 권한 사용자는 27.3에서도 자동 붙여넣기가 막히지 않습니다 |
| V45 | 26.6.2 | 종료 시간 | 2.2.0으로 올린 직후 첫 실행을 종료할 때 한 번 64초 걸렸습니다. Rig의 정리 작업은 바로 끝났고("App termination approved"), AppKit의 "Termination commencing"에서 "Termination complete"까지가 길었습니다. 다시 해 본 2.2.0 두 번과 2.1.0 한 번은 6초 안에 끝났습니다. 다만 이때는 디스크의 설정이 이미 schemaVersion 3이어서 처음과 조건이 같지 않습니다. V47에서 Sparkle로 올린 2.2.0을 schemaVersion 2 설정 상태로 종료했을 때는 8초 안에 설정이 저장됐고, 바로 다시 실행한 Rig가 몇 초 뒤 단축키에 반응했습니다. 그래서 마이그레이션 저장이 원인일 가능성은 낮다고 봅니다[판단]. 원인은 찾지 못했습니다 |

**게시한 v2.2.0과 실제 Sparkle 업데이트 (같은 날)**. `v2.2.0` 태그로 `release.yml`이 빌드 6을 게시한 뒤 확인했습니다.

| # | OS | 확인 | 결과 |
|---|---|---|---|
| V46 | 호스트 | 게시된 파일 | DMG는 `arm64`만, 2.2.0 (6), `LSMinimumSystemVersion` 26.0, 서명 유효, "Notarized Developer ID"입니다. SHA-256은 `f053f61b…3929a77`입니다. `releases/latest/download/appcast.xml`에 2.2.0 항목(`hardwareRequirements` arm64)과 2.1.0, 2.0.0, 1.0.0 항목이 있고, 2.2.0 enclosure URL은 200을 돌려줍니다 |
| V47 | 26.6.2 | 2.1.0에서 Sparkle로 업데이트 | 공개된 2.1.0을 관리자 소유로 복사하고 2.1.0이 만든 설정을 둔 채 실행하면, Sparkle이 "Rig 2.2.0 is now available—you have 2.1.0"을 띄웁니다. Install Update, Ready to Install, Install and Relaunch를 거쳐 2.2.0 (6)이 다시 실행됩니다. 업데이트된 앱은 `arm64`이고 서명과 공증이 유효합니다. 손쉬운 사용 권한이 이어져 ⌃⌥P 붙여넣기가 되고, 메뉴바 접기·펼치기(AAA 642 ↔ -4342)도 됩니다. 종료하면 설정이 schemaVersion 3과 두 키 true로 저장됩니다. 앱을 `sudo`로 복사해 root 소유이면 Sparkle이 관리자 암호를 묻습니다. DMG에서 끌어다 놓은 일반 설치에서는 묻지 않습니다 |
