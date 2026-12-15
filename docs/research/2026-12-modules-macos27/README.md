# Rig 모듈 × macOS 26/27 점검 (2026-12-15, 사용자 범위 반영판)

Rig는 Homebrew cask와 Sparkle로 공개 배포되는 제품입니다. 그래서 판정 기준을 점검한 맥 한 대가 아니라 **Rig를 설치할 수 있는 모든 사용자**에 둡니다.

- **설치 가능 범위**
  - cask 조건은 `depends_on macos: ">= :tahoe"`와 `depends_on arch: :arm64`입니다.
  - **Intel은 지원하지 않습니다(§6, 결정됨).** 이 보고서의 지원 대상은 Apple Silicon + macOS 26.0 이상입니다.
- **점검 환경이 대표하지 못하는 것**
  - 점검한 맥은 macOS 27.3, Apple Silicon 노트북, 외장 모니터 없음, 계정 1개입니다. 또 기존 권한을 이미 받은 상태입니다.
  - 그래서 26.x 동작, 데스크톱 맥, 외장 모니터와 DDC, M1–M4의 SMC 키, 새로 설치한 사용자의 권한 흐름은 이 맥으로 확인할 수 없습니다.
  - "깨졌다"는 로컬 결과는 같은 OS의 다른 사용자에게도 대체로 그대로 적용됩니다. 반면 "된다"는 로컬 결과는 이 환경에서만 확인된 것입니다.
- **네이티브 기능 판단 기준**: 최소 지원 OS가 26.0이므로, 27에만 있는 네이티브 기능은 무엇을 빼거나 끄는 이유가 되지 못합니다. 26 사용자에게는 그 기능이 없기 때문입니다. 아래 "네이티브 기능 도입 버전" 표를 기준으로 판단했습니다.
- **제거 기준**
  - 사용 통계가 없으므로 동작하는 기능은 빼지 않습니다.
  - 제거하는 경우는 두 가지뿐입니다.
    - 현재 OS에서 깨졌고 고칠 길이 없을 때
    - 단축키까지 포함해 네이티브가 같은 작업을 완전히 대신할 때
  - 제거할 때는 그 기능을 켜 둔 사용자를 위한 마이그레이션이 반드시 필요합니다.
- **증거 표기**
  - [로컬]: 27.3 맥에서 직접 확인
  - [문서]: Apple 문서
  - [외부·재확인]: 원문을 다시 받아 인용을 확인함
  - [외부]: 리서치 에이전트 보고, 다시 확인하지 않음
  - [판단]: 제 판단

## 2.2.0 반영 현황 (2026-12-15)

| 항목 | 상태 | 근거 |
|---|---|---|
| P0-0 MenuBarManager 26·27 수정 | 반영 (PR #5) | V15–V33, 릴리스 시험 빌드 V36·V38 |
| P0-1 27.3 "모든 앱" 권한 확인 | 반영 (PR #6). 일부 앱만 허용한 상태의 안내 화면과 27.3의 첫 권한 요청 창은 VM에서 재현하지 못함 | V39–V41, V43, V44 |
| 27.3 "다른 앱을 제어 중" 표시기 안내 | 반영. 접힌 동안 이 표시도 숨는다는 문구를 앱 표시 설정 아래에 붙임 | V28, V38 |
| P1-7 `snapOnDrag`, `finderCopyPathEnabled` 기본값 off | 반영. 기존 설정 파일은 schemaVersion 3으로 올리면서 이전 값 true를 적어 둠 | V35, V42, `ConfigMigrationTests` |
| P1-7 `interceptBrightnessKeys` | 보류. 외장 모니터 밝기 키가 DisplayControl의 주 기능이고, 27.3에서 이 탭 때문에 표시기가 뜨는지 확인하지 못함(외장 모니터 없음) | — |
| Intel 지원 안 함 (§6) | 반영. arm64 전용 빌드, 릴리스 전에 `lipo`와 appcast `hardwareRequirements`를 검사 | §6 |
| P1-2 클립보드 권한 | 할 일 없음. 27.3 VM에서 새로 설치한 Rig가 요청 없이 기록함 | V37 |
| P1-3 `expandedInterfaceDelegate` | 보류. 27 SDK에만 있어 CI·릴리스(SDK 26.5)로 빌드할 수 없음. 지금 방식이 27.2·27.3 VM에서 동작함 | V32, V38 |
| P1-4 "Allow in the Menu Bar" 감지 | 보류. 재현 없이 넣지 않음 | — |
| P1-5 이벤트 탭 상태 | 보류. 탭은 이미 `tapDisabledByTimeout`·`tapDisabledByUserInput`에서 다시 켜짐(`EventTapEngine.swift:141`). "이벤트가 오지 않는" 사례는 재현하지 못함 | — |
| P1-6 화면 기록 요청 횟수 | 보류. Rig에서 측정한 적 없음 | — |
| InputControl CJK 전환 | 보류. 서드파티 입력기 없이는 재현할 수 없음 | — |
| `linearPointer` 제거 | 보류. 마이그레이션 설계는 §5 | — |
| Control Center 컨트롤, Drop Shelf | 다음 작업 | §8 |

## 0. 이전 판(같은 날) 대비 바뀐 판정

| 항목 | 이전 | 지금 | 이유 |
|---|---|---|---|
| MenuBarManager | 제거 | **26·27 모두 유지하고 둘 다 수정** | 26에는 숨겼다 꺼내는 네이티브 기능이 없습니다(그래서 Ice와 Hidden Bar가 있음). 27의 «는 자리가 모자랄 때만 생깁니다. VM에서 26은 목록·클릭이, 27은 목록·숨기기가 고장임을 확인하고 고쳤습니다(P0-0). 27 쪽 검증 범위는 P0-0의 "남은 확인"에 적었습니다. |
| MacOSTweaks | 3개 제거 | **유지 + 기본값 조정** | 데스크톱 숨기기는 단축키 하나로 오버레이를 켜고 끄는 기능이라 네이티브 설정 체크박스와 다릅니다. 경로 복사는 ⇧⌘C를 ⌥⌘C로 바꿔 주는 단축키 리맵입니다. 다른 앱 가리기는 유지 비용이 거의 없습니다. 모두 동작하므로 빼지 않습니다. |
| InputControl `linearPointer` | 제거 | **제거하되 마이그레이션 필수** | 이 기능은 네이티브 토글과 다른 전역 키를 씁니다(Rig: `com.apple.mouse.linear` + scaling -1, 네이티브: `HIDUseLinearScalingMouseAcceleration` [로컬]). 그냥 빼면 사용자의 포인터 설정이 바뀐 채 남고, 되돌릴 UI도 없어집니다. |
| Intel | 다루지 않음 | **지원 안 함 (결정됨)** | SMC와 DDC 코드는 Apple Silicon 전용이고, Intel에서 실행해 본 적도 Intel CI도 없습니다. Intel 맥에는 Sparkle이 업데이트를 제공하지 않습니다(§6). |
| P0-1 영향 범위 | 전체 | **27.3에서 새로 권한을 주는 사용자** | TidBITS에 따르면 기존 권한은 그대로 유지됩니다. |
| Clipboard P1-2 | 이 맥에서 동작하므로 P1 | **할 일 없음** | 27.3 VM에 새로 설치한 Rig가 권한 요청 없이 다른 프로세스의 복사를 기록했습니다(V37). |

## 1. 결론

| 모듈 | 판정 | 영향받는 사용자 | 핵심 근거 |
|---|---|---|---|
| MenuBarManager | **유지 + 26·27 각각 수정 (2.2.0 반영)** | 26: 목록·클릭이 틀림 [VM]. 27: 목록·숨기기 모두 안 됨 [VM] | 26에는 네이티브 대체가 없습니다. 27은 메뉴바가 창 하나로 바뀌어 목록이 0개이고 [로컬], 길이 방식 숨기기도 막혔습니다 [외부·재확인]. Hidden Bar(MIT)의 27 방식을 참고해 다시 만듭니다(P0-0). |
| MacOSTweaks | 유지 + 기본값 조정 (2.2.0 반영) | 신규 사용자, 그리고 이 설정을 바꾼 적 없는 기존 사용자 | 경로 복사 리맵이 기본으로 켜져 있어 Finder의 ⇧⌘C(컴퓨터로 이동)를 덮어씁니다. 기본값을 off로 바꿉니다. |
| InputControl | 유지 + 수정 | CJK 입력기 사용자, 27 사용자 | 앱별 입력 소스 전환이 실패합니다 [외부·재확인]. `linearPointer`는 네이티브 "Pointer acceleration"과 기능이 겹치므로(쓰는 키는 다름) 마이그레이션 후 제거합니다. |
| ScreenCapture | 유지, 고유 기능에 집중 | — | 시스템 오디오 녹음은 27에서만 네이티브입니다 [문서·재확인]. 26 사용자에게는 Rig 녹화가 여전히 필요합니다. |
| WindowManager | 유지 + 기본값 조정 (2.2.0 반영) | 신규 사용자, 그리고 이 설정을 바꾼 적 없는 기존 사용자 | `snapOnDrag` 기본값 true가 15+의 네이티브 드래그 타일링과 겹칩니다. |
| WindowSwitcher | 유지 + 수정 | 썸네일을 쓰는 사용자 | 스크린샷마다 TCC 요청이 3번씩 갑니다 [외부·재확인, AltTab #6025]. |
| Clipboard | 유지 + 자동 붙여넣기 권한 확인 (2.2.0 반영) | 27.3 사용자 | "Paste from Other Apps" 패널이 있지만 새로 설치한 Rig도 요청 없이 기록합니다 [VM V37]. 자동 붙여넣기는 붙여넣을 앱에 대한 권한을 확인합니다(P0-1). |
| AudioControl | 유지 | 26.0 사용자 주의 | 네이티브에 없는 기능입니다. Tahoe 탭 버그 때문에 26.1+를 권장한다는 보고가 있습니다 [외부]. |
| DisplayControl | 유지 (기본값 조정 보류) | 외장 모니터 사용자, M4/M5, 27.3 | DDC는 네이티브에 없습니다. HiDPI 3360×1890 제한이 있습니다 [외부·재확인]. `interceptBrightnessKeys` 기본값이 true라 27.3에서 표시기가 뜹니다. |
| KeepAwake | 유지 + 컨트롤로 재포장 | 노트북(덮개 닫기) | 네이티브는 "전원 연결 시 잠자기 방지"뿐입니다 [로컬]. |
| SystemMonitor | 유지 | M1–M4, M6 | SMC 키가 칩마다 다르고, 이 맥 외의 칩은 미측정입니다. |
| AppUninstaller | 유지 + 보강 | — | 잔여 파일 정리는 네이티브에 없습니다. |

**새로 추가할 것** (변경 없음)
- Control Center 컨트롤과 App Intents 통합 계층
- Drop Shelf 모듈

## 2. 네이티브 기능 도입 버전 (26.0 기준으로 판단)

| 네이티브 기능 | 들어온 버전 | 26.0 사용자에게 있나 | Rig 판단 |
|---|---|---|---|
| 메뉴바 숨겼다 꺼내기 | 없음 (27의 «는 자리가 모자랄 때만) | 없음 | MenuBarManager 유지·수정 |
| "Allow in the Menu Bar" (아이콘 끄기) | 26 | 있음 | 숨기기와 다른 기능 |
| 시스템 오디오 녹음 | 27 | 없음 | Rig 녹화 유지 |
| 충전 제한 | 26.4 | 업데이트하면 있음 | 추가하지 않음 |
| 클립보드 기록 | 26.0 (보존 기간 설정은 26.1) | 있음 | Rig는 핀·필터·제외 앱으로 차별화 |
| 포인터 가속 끄기 | 26 이전부터 | 있음 [26 문서] | `linearPointer` 마이그레이션 후 제거 |
| 데스크톱 항목 숨기기 | 26 이전부터 | 있음 [26 문서], 단축키 없음 | Rig 단축키 유지 |
| 창 타일링 (반·4분할) | 15 | 있음 | ⅓·⅙ 등 Rig 고유 기능 유지 |
| HDR + 스케일 해상도 | 27 | 없음 | HiDPI 선택기 유지 |
| 메뉴바 Live Activities | 27.3 | 없음 | 제외 이유로 쓰지 않음 |
| 상태 아이템 `expandedInterfaceDelegate` | 27 | 없음 | 26은 기존 방식 유지 |

## 3. 사용자 구간별로 달라지는 것

| 구간 | 무엇이 다른가 | Rig에 필요한 것 |
|---|---|---|
| **macOS 26.x** | 시스템 오디오 녹음 없음, 오버플로 « 없음, 권한 이름은 "Accessibility". 충전 제한은 26.4+ [문서·재확인]. 상태 아이템은 Control Center 소유 창 [VM 26.6.2] | 녹화 기능과 메뉴바 관리는 이 구간에서 네이티브 대체가 없음. MenuBarManager는 목록·클릭을 각 앱의 AX로 바꿈 |
| **macOS 27.0–27.2** | 메뉴바가 창 하나로 렌더링 [외부, 27.3에서는 로컬]. 권한 이름은 "Device Control and Data Access" [외부] | MenuBarManager 27용 엔진(AX 목록 + 시험 모드 API 숨기기, VM 27.2 검증), 권한 이름 분기 |
| **macOS 27.3+** | 손쉬운 사용이 "System & App Protection Override"와 "Accessibility"로 분리되고 앱별로 허용. 제어 중에는 메뉴바에 투명성 표시기가 뜸. 기존 권한은 유지 [외부·재확인]. "Paste from Other Apps" 패널 [로컬] | P0-1 (2.2.0 반영). P1-2는 할 일 없음(V37) |
| **Intel** | 지원하지 않음 | §6 |
| **데스크톱 맥** (배터리·내장 디스플레이 없음) | KeepAwake의 배터리·덮개 옵션은 해당 없음. 내장 디스플레이 밝기 없음 | 해당 없는 옵션 숨기기 [판단] |
| **외장 모니터 사용자** | M1과 보급형 M2 mini의 HDMI, DisplayLink에서는 DDC 불가(소프트웨어 디밍만 가능) [외부]. M4/M5는 4K HiDPI 제한 [외부·재확인] | 소프트웨어 대체 경로 유지, 가상 디스플레이 기능 유지 |
| **CJK 입력기 사용자** (한·중·일) | `TISSelectInputSource`를 백그라운드에서 호출하면 메뉴바만 바뀌고 입력은 라틴 그대로 [외부·재확인, macism PR #35] | 포커스된 앱의 TSM 포트로 요청 |
| **Magic Mouse·트랙패드 사용자** | 스크롤 방향은 마우스와 트랙패드가 키 하나를 공유 [로컬]. Tahoe에서 Magic 기기 포인터 해상도 변경 차단 보고 [외부] | 휠 마우스 기능은 기기별로 적용 |
| **새로 설치 vs 업데이트** | 27.3에서 기존 권한은 유지되고 새 요청만 새 흐름을 탐 [외부·재확인]. 이 맥은 업데이트 쪽 | 새 계정이나 `tccutil reset` 상태에서 온보딩 테스트 |

## 4. 먼저 고칠 것

### P0-0. MenuBarManager — 26과 27 모두 고침 (VM 검증, 워크트리에 구현함)
macOS 26에는 메뉴바 아이콘을 숨겼다가 다시 꺼내는 기능이 없습니다. "Allow in the Menu Bar"는 아이콘을 아예 끄는 스위치일 뿐입니다. 그래서 Ice, Hidden Bar, Bartender, Thaw 같은 앱이 따로 있습니다. 27의 «는 자리가 모자랄 때만 생기고 무엇을 넣을지 고를 수 없습니다 [외부, `raw/system.md`]. 그래서 27에서도 Bartender 7, Thaw 3, Hidden Bar, Dimble이 계속 나옵니다. **Rig의 이 모듈은 두 OS 모두에서 필요합니다.**

**측정 결과** [VM, `local-evidence.md` V1–V14. 26.6.2와 27.2 가상 머신에서 Rig 2.1.0 코드의 Debug 빌드와 테스트 앱으로 확인]

| | macOS 26.6.2 | macOS 27.2 |
|---|---|---|
| 숨기기 (구분자 길이 늘리기) | **동작함** (V11). 왼쪽 아이콘이 x=-4396으로 밀려납니다 | **동작 안 함**. 늘린 구분자가 메뉴바에서 빠집니다(Hidden Bar 문서, 로컬 관찰) |
| 목록·검색 | **틀림** (V9). Rig 자신을 포함해 모든 상태 아이템 창의 주인이 Control Center입니다. 그래서 모든 항목이 "Control Center"로 나오고, Rig 자기 아이템도 빠지지 않습니다 | **0개** (V1). 상태 아이템 창이 없습니다 |
| 클릭 | **틀림** (V10). Control Center의 아이템 8개 중 x 거리로 골라 다른 아이템을 누릅니다 | 목록이 비어 있어 누를 대상이 없습니다 |
| 각 앱의 `kAXExtrasMenuBarAttribute` | 위치·크기와 AXPress가 정확합니다(V10, V13) | 똑같이 정확합니다(V2, V3) |
| `MenuBarClientCore` 시험 모드 API | 없음 (V14) | **동작함** (V4–V8). 허용한 앱만 남습니다. 해제하거나 프로세스가 죽으면 돌아옵니다. API를 부르는 쪽에는 권한이 필요 없습니다. 다만 **허용 목록은 /Applications 안의 앱에만 적용됩니다**. Rig가 `~/Downloads`에서 실행되면 허용했는데도 Rig 자신의 아이콘이 숨겨집니다(V22) |
| 접힌 상태의 부작용 | 해당 없음 | Hidden Bar는 접힌 동안 시계를 눌러도 알림 센터가 열리지 않는다고 보고합니다(#410). VM은 알림 센터 패널을 그리지 않아 이것을 확인하지 못했습니다(V21). MenuBarAgent가 다시 떠도 숨김은 유지됩니다(V19). 제어 센터는 열립니다(V20) |

**구현** (PR #5로 머지)
- **목록·검색·클릭 (26·27 공통)**: CGWindowList 대신 실행 중인 각 앱의 `kAXExtrasMenuBarAttribute`를 읽습니다(`MenuBarAccess.swift`). 앱마다 AX 응답 제한 시간을 0.25초로 두어 멈춘 앱이 있어도 목록이 막히지 않습니다. 누르기 결과가 `kAXErrorCannotComplete`여도 메뉴는 열리므로 성공으로 봅니다(V3, V13). 숨겨진 아이템은 먼저 펼친 뒤 누릅니다(V12).
- **숨기기 방식 선택** (`MenuBarHidingMethod`)
  - 26: 지금의 구분자 길이 방식을 그대로 씁니다.
  - 27+: 구분자를 늘리지 않습니다. 접을 때 구분자 오른쪽에 아이콘이 있는 앱만 허용 목록에 넣고 시험 모드 API를 켭니다. 시스템 아이템(시계, 제어 센터 등)은 번호 0–255를 모두 허용해 항상 보입니다.
    - 펼칠 때와 모듈을 끌 때는 해제합니다.
    - 허용 목록은 설정에 `visibleApps`로 저장합니다. Rig보다 늦게 실행된 앱도 원래 자리를 유지합니다.
  - 27+에서 이 프레임워크가 없으면 숨기기를 막고 이유를 보여 줍니다. 검색과 클릭은 그대로 됩니다.
  - 27+에서 Rig가 /Applications 밖에 있으면 숨기지 않고 "Move Rig to Applications"를 안내합니다. 그대로 숨기면 Rig 자신의 아이콘까지 사라져 펼칠 방법이 단축키뿐이기 때문입니다(V22).
- **27에서 접힌 동안의 동작**
  - 시계를 클릭하면 아이콘을 펼칩니다. 다음 클릭은 평소처럼 알림 센터를 엽니다. 검색 목록의 Clock 행도 접힌 상태면 먼저 펼칩니다. 근거는 Hidden Bar의 보고이고, 펼치는 동작만 VM에서 확인했습니다(V21, V33).
  - 마이크나 카메라 사용이 시작되면 한 번 펼치고, 사용자가 다시 접을 때까지 펼친 채로 둡니다. 끄는 설정은 없습니다. Hidden Bar는 시험 모드가 "녹음 중인 앱 이름 캡슐"도 숨긴다고 보고합니다(#432, #437). VM에서는 그 캡슐이 나타나지 않아 이 주장은 확인하지 못했습니다. 감지와 펼치기는 확인했습니다(V24). 권한 없이 CoreAudio와 CoreMediaIO 상태만 읽습니다.
  - 검색 목록에 시계와 제어 센터도 나옵니다. 이 둘은 시스템 아이템이라 항상 보임으로 둡니다(V25).
- **권한**
  - 27.3+에서는 `kAXTrustedCheckTargetAllApplications`로 "모든 앱" 권한을 확인합니다. 이 상수는 27.3 SDK에만 있고 CI·릴리스는 SDK 26.5로 빌드하므로, `PlatformCBridge`에서 `dlsym`으로 찾습니다(V26).
  - 목록이 비어 있는 이유를 검색 창과 설정에서 보여 줍니다.
  - 화면 기록 권한은 더 이상 필요 없어서 이 모듈의 선택 권한에서 뺐습니다.
- **기타**
  - 이전 Rig가 27에서 늘렸다가 빠진 구분자가 다시 보이도록, 시작할 때 `isVisible = true`로 둡니다.
  - 27 방식은 앱 단위입니다. 한 앱의 아이콘이 구분자 양쪽에 있으면 그 앱은 보입니다. 설정의 안내 문구에도 적었습니다.
  - [추정, 확인 안 함] V22와 같은 이유로, /Applications 밖에서 실행되는 다른 앱은 구분자 오른쪽에 있어도 macOS가 숨길 것입니다. 그런데 Rig 목록에는 보임으로 나옵니다. Hidden Bar도 iStat Menus 7(#521)에서 같은 현상을 보고했습니다.
- **검증**
  - `swift build`, `swift test`(새 `ModulesTests` 8개), Rig.app `xcodebuild`, CI의 UI 규칙 검사를 통과했습니다.
  - 26.6.2와 27.2 VM에서 Debug 빌드로 확인했습니다(V15–V25). 접기·펼치기, 검색 목록의 실제 앱 이름, "Hidden" 표시, 숨긴 아이템을 클릭하면 펼친 뒤 메뉴가 열리는 것, 시계 클릭과 녹음 시작 시 펼치기, /Applications 밖 실행 안내까지 봤습니다.
  - 최종 빌드는 새 26.6.2와 27.2 VM에서 다시 확인했습니다(V31–V33). 실제 숨김, 목록, 숨긴 행·제어 센터 행·시계 행 클릭을 봤습니다.
  - CI(Xcode 26.6)와 릴리스 시험 빌드도 통과했습니다. 서명·공증한 시험 빌드로 26.6.2와 27.3 VM에서 다시 확인했습니다(V34–V38).
- **27.3** (27.2 VM을 업데이트해 확인, V27–V30)
  - 시험 모드 API는 27.3에서도 허용하지 않은 앱을 숨깁니다(V28). Rig는 27.3에서 "모든 앱" 확인, 목록, 접기·펼치기 전환까지 동작했습니다. 다만 이 배치에서는 구분자 왼쪽에 앱이 없어서, Rig를 통해 실제로 숨는 것은 27.3에서 보지 못했습니다(V29). 릴리스 시험 빌드로 다시 확인했습니다(V38).
  - 접힌 동안에는 27.3에 새로 생긴 "다른 앱을 제어 중" 표시도 숨겨집니다. 시스템 아이템 번호로 남길 수 없습니다. 마이크 캡슐과 같은 종류의 제약이라 2.2.0에서 앱 표시 설정 아래 안내 문구에 적었습니다(27.3 이상에서만 보임). Rig 자신도 목록을 읽을 때 이 표시에 잡힙니다. 이는 손쉬운 사용 API를 쓰는 모든 앱에 해당합니다.
- **남은 확인**
  - 27.3에서 "모든 앱" 대신 앱별로만 허용했을 때의 안내 흐름은 확인하지 못했습니다. TCC.db를 직접 고쳐서는 그 상태가 재현되지 않았고(V30, V41), VM은 권한 요청 창을 아예 띄우지 않습니다(V39). 실제 맥에서 System Settings로 바꿔 봐야 합니다.
  - 노치가 있는 화면, 아이콘이 가득 차 « 안으로 들어간 경우, 여러 모니터는 확인하지 못했습니다.
  - 실제 사용자가 키보드로 검색 창에 입력하는 흐름도 보지 못했습니다. VM에서는 합성 키 입력이 검색 창에 들어가지 않아 클릭으로만 확인했습니다. 이 부분은 이번에 바꾸지 않았습니다.

### P0-1. 27.3 손쉬운 사용 권한 분리 — 새로 권한을 주는 사용자에게 오판
- **근거**
  - [로컬·SDK] 27.3 `AXUIElement.h` 문서: "`AXIsProcessTrusted` returns TRUE if … trusted for all applications, **or if the user may have allowed it to access at least one application**." 허용되지 않은 대상에 대한 요청은 `kAXErrorAPIDisabled`로 실패합니다.
  - [로컬] 개인정보 보호에 앱별 "Always / Ask First / Not Allowed" 선택과 "Control Your Entire Mac and All Apps" 스위치가 생겼습니다. TCC 서비스 `kTCCServiceAccessibilityPerTarget`도 새로 있습니다.
  - [외부·재확인] TidBITS: "these changes affect only new permission requests … all app permissions previously granted by users will remain in effect"
  - [외부·재확인] MacRumors: "There will be a transparency indicator when a requesting app is controlling another app … displayed in the Mac menu bar." Apple은 제한된 접근을 "gracefully handle" 하라고 요구합니다.
- **영향 범위**: 27.3 이후에 Rig를 처음 설치한 사용자, 재설치·권한 초기화를 한 사용자, 그리고 앱별 허용이나 Ask First를 고른 사용자입니다. 이전에 전체 권한을 준 업데이트 사용자는 영향이 없습니다.
- **Rig 코드**
  - `PermissionCenter.swift:60`의 `AXIsProcessTrusted()`
  - `:62`는 Input Monitoring 상태를 `… || ax`로 계산해 함께 오판합니다.
  - `ClipboardModule.swift:944`도 같은 체크를 씁니다. MenuBarManager는 P0-0에서 "모든 앱" 체크로 바꿨습니다.
- **조치**
  - 27.3 이상에서 전역으로 동작하는 모듈은 `kAXTrustedCheckTargetAllApplications`로 체크합니다.
  - 자동 붙여넣기는 최전면 앱 번들 ID로, Finder 조작은 Finder 번들 ID로 체크합니다.
  - 권한 이름을 버전별로 표기합니다(26 / 27.0–27.2 / 27.3+).
  - 메뉴바 표시기가 뜬다는 점을 권한 요청 시점에 설명합니다.
  - 테스트는 새 계정에서 합니다. 이 맥은 기존 권한이 유지된 상태라 문제가 재현되지 않습니다.
- **상태 (2.2.0 반영, PR #6)**
  - `PermissionCenter`는 27.3+에서 "모든 앱" 권한으로 판단합니다(`RigAXIsTrustedForAllApplications`). 27.3 상수는 `dlsym`으로 찾으므로 SDK 26.5 빌드에서도 동작합니다(V39). 27.2 이하는 `AXIsProcessTrusted` 그대로입니다.
  - 일부 앱만 허용된 상태(`AXIsProcessTrusted`는 참, "모든 앱"은 거짓)는 따로 구분합니다. 설정의 권한 화면에 "모든 앱을 허용하라"는 안내와 System Settings 버튼을 보여 주고, 모듈 안내도 "Needs Accessibility access to all apps"로 바뀝니다. 이 상태에서는 "업데이트 뒤 권한이 깨졌다" 안내를 띄우지 않습니다.
  - 권한 요청은 27.3+에서 "모든 앱" 대상으로 보냅니다. 버튼은 27.3에서 이름이 바뀐 "System & App Protection Override" 목록을 엽니다. VM이 요청 창을 막아서, 27.3에서 처음 권한을 주는 흐름은 실제로 보지 못했습니다(V39).
  - 클립보드 자동 붙여넣기는 붙여넣을 앱의 번들 ID로 확인합니다. 26에서 실제로 붙는 것(V43), 27.3에서 전체 권한이면 어느 대상이든 통과하는 것(V44)을 확인했습니다.
  - Input Monitoring을 `… || ax`로 계산하는 부분은 그대로 둡니다. 이제 `ax`가 "모든 앱" 기준이라 오판하지 않습니다.
  - 하지 않은 것: 권한 이름의 버전별 표기(버튼이 맞는 화면을 바로 열기 때문), 요청 시점의 표시기 설명.

### P1-2. 클립보드 접근 권한 ("Paste from Other Apps", 27.3)
- **근거**
  - [로컬] `Privacy_Pasteboard` 패널: "Allow the applications below to access pasteboard contents from other applications at any time."
  - [SDK] `NSPasteboard.accessBehavior`(15.4+)
  - [외부] 기본 강제 여부는 불확실합니다(27.2 b2에서 프리뷰 토글 무효화).
  - [로컬] 이 맥에서는 Rig의 클립보드 기록이 갱신되고 있습니다. 다만 이 계정 하나의 결과입니다.
- **조치**
  - `accessBehavior`를 읽고, 값이 ask나 alwaysDeny이면 안내와 딥링크를 띄웁니다.
  - 새로 설치한 27.3 계정에서 기록이 쌓이는지 확인합니다.
- **상태**: 할 일 없음. 27.3 VM에 새로 설치한 Rig가 권한 요청 없이 `pbcopy`로 복사한 글을 기록했습니다(V37). Apple이 기본값을 바꾸면 다시 봅니다.

### P1-3. 상태 아이템 `expandedInterfaceDelegate` (27.0, SDK 문서)
- `StatusBarController.swift:29-31`의 target/action 토글을 27 이상에서는 delegate 방식으로 바꿉니다. 26은 기존 방식을 유지합니다.
- **상태**: 보류. 27 SDK에만 있는 API라 CI·릴리스(Xcode 26.6, SDK 26.5)로 빌드되지 않습니다. 지금 방식은 27.2·27.3 VM에서 동작했습니다. CI를 Xcode 27로 옮길 때 다시 봅니다.

### P1-4. 26+ "Allow in the Menu Bar"
- 사용자가 Rig 아이콘을 꺼 둔 상태를 감지하고 설정으로 안내합니다. Stats #3120과 #3535가 같은 사례입니다 [외부].

### P1-5. 이벤트 탭 상태 확인
- 27에서는 탭 생성이 성공해도 이벤트가 오지 않을 수 있습니다 [외부].
- `CGPreflightListenEventAccess()`를 확인하고 실제 이벤트 수신도 확인합니다.
- **상태**: 보류. 탭은 이미 `tapDisabledByTimeout`·`tapDisabledByUserInput`을 받으면 다시 켜집니다(`EventTapEngine.swift:141`). 이벤트가 오지 않는 경우는 재현하지 못했습니다.

### P1-6. 화면 기록 권한 재확인
- AltTab #6025(26.6.2)에서 스크린샷 446장에 TCC 요청 1350건이 측정됐습니다. Apple DTS 답변은 "clearly a bug"이고 FB24757092로 접수됐습니다 [외부·재확인].
- 캡처 세션을 하나로 공유하고, 썸네일은 캐시하고 빈도를 제한합니다.

### P1-7. 기본값 조정 — 신규 사용자와 기존 사용자 모두에게 적용됨

Rig는 기본값을 설정 파일에 저장하지 않습니다(`ConfigStore.decodeModuleConfig`는 모듈 설정이 없으면 기본값을 반환하고, 각 키는 `decodeIfPresent ?? 기본값`). 모듈 설정을 한 번도 바꾸지 않은 기존 사용자는 Sparkle 업데이트 후 새 기본값으로 바뀝니다. 신규 사용자에게만 적용하려면 §7처럼 기존 설정의 이전 기본값을 고정해야 합니다.

| 설정 | 현재 기본값 | 제안 | 이유 |
|---|---|---|---|
| WindowManager `snapOnDrag` (`:171`) | true | false | 15+ 네이티브 "Drag windows to left or right edge of screen to tile"과 이중 스냅 |
| MacOSTweaks `finderCopyPathEnabled` | true | false | Finder 기본 ⇧⌘C를 덮어씀 [문서·재확인: support.apple.com/102650 "Shift-Command-C: Open the Computer window"]. 네이티브 ⌥⌘C "Copy as Pathname"이 있음 [로컬 27.3, 26 문서 미확인] |
| DisplayControl `interceptBrightnessKeys` | true | 27.3+에서 false | 27.3 키보드 감시 표시기. BetterDisplay도 기본값을 "Limited Access"로 바꿈 [외부] |

**상태 (2.2.0)**
- `snapOnDrag`와 `finderCopyPathEnabled`는 기본값을 false로 바꿨습니다.
  - `RigConfig.currentSchemaVersion`을 3으로 올렸습니다. `ConfigStore.migrateIfNeeded`는 schemaVersion 3 미만인 기존 설정 파일에 두 키가 없으면 true를 적습니다. 그래서 기존 사용자는 동작이 바뀌지 않고, 새로 설치한 사용자만 off로 시작합니다.
  - `CoreKitTests/ConfigMigrationTests` 6개로 확인했습니다. 26.6.2와 27.3 VM에서도 2.1.0 형식 설정이 schemaVersion 3과 두 키 true로 저장되는 것을 봤습니다(V35).
- `interceptBrightnessKeys`는 보류합니다. 외장 모니터 밝기 키가 DisplayControl의 주 기능입니다. 또 27.3에서 이 탭 때문에 표시기가 뜨는지 확인하지 못했습니다(외장 모니터 없음).

## 5. 모듈별 상세

### MenuBarManager — 26·27 모두 유지, 둘 다 수정함
- P0-0을 따릅니다.
- **네이티브 기능**
  - 26: "Allow in the Menu Bar"(아이콘을 아예 끄는 스위치)뿐입니다.
  - 27: 자리가 모자랄 때만 생기는 «가 추가됐습니다. 무엇을 넣을지는 고를 수 없습니다 [외부].
  - 두 버전 모두 숨겼다 다시 꺼내기, 검색, 단축키는 없습니다.
- **경쟁 앱 현황 (2026-12)**
  - Hidden Bar 1.13: 26은 길이 방식, 27은 시험 모드 API. MIT
  - Thaw: 2는 26, 3은 27. GPL-3.0. 27 숨기기는 비공개 부품
  - Bartender 7: 27
  - SaneBar: 27 지원을 포기하고 "On macOS 27, SaneBar can no longer hide icons"라는 안내만 띄웁니다
  - Ice: 27 미지원 [외부·재확인]
- **판정**: 유지. 26은 목록·클릭을 각 앱의 AX에서 읽도록 고쳤고, 27은 목록과 숨기기 엔진을 새로 만들었습니다(P0-0, VM 검증).
### MacOSTweaks — 유지 + 기본값 조정
- **데스크톱 아이콘 숨기기**
  - 구현은 바탕화면 위에 불투명 창을 덮는 방식입니다(`MacOSTweaksModule.swift:860` 이후). ⌃⌥⌘D 단축키로 켜고 끕니다.
  - 네이티브 "Show Items: On Desktop"은 26 문서에 있지만 [문서·재확인] 설정 체크박스일 뿐 단축키가 없습니다.
  - 발표나 화면 공유를 하는 사용자에게는 이 단축키가 의미가 있으므로 유지합니다.
- **경로 복사**: Finder에서 ⇧⌘C를 ⌥⌘C로 바꿔 주는 리맵입니다(`:609`, `:650`). 유지하되 신규 기본값을 off로 바꿉니다(P1-7).
- **다른 앱 가리기**(⌃⌥H): 네이티브 ⌥⌘H와 거의 같지만 유지 비용이 작아서 유지합니다.
- **고유 기능 (네이티브에 없음)**: ⌘Q 보호, Finder ⌘X 잘라내기(네이티브는 ⌥⌘V "Move Item Here"만 있음 [로컬]), 마지막 창을 닫으면 종료, 키보드 청소 잠금, 외장 디스크 모두 추출.

### InputControl — 유지 + 수정
- **`linearPointer` — 마이그레이션 후 제거**
  - 네이티브 "Pointer acceleration"이 26 문서에 있습니다 [문서·재확인]. 
  - 네이티브 토글은 `HIDUseLinearScalingMouseAcceleration`을 씁니다 [로컬: MouseExtension 바이너리 문자열]. Rig는 다른 키인 `com.apple.mouse.linear`를 쓰고, 추가로 마우스 scaling을 -1로 바꾸면서 원래 값을 저장해 둡니다(`PlatformCBridge.m:259`, `InputControlModule.swift:397-420`). 두 설정이 겹쳐 적용될 수 있습니다.
  - 그냥 제거하면 사용자 설정이 바뀐 채 남습니다.
  - 마이그레이션: 켜 둔 사용자는 업데이트할 때 저장된 scaling을 복원하고 `com.apple.mouse.linear`를 지웁니다(기존 `restoreLinearPointerIfNeeded` 경로). 그다음 "시스템 설정 > 마우스 > 고급 > 포인터 가속"으로 안내하는 메시지를 한 번 띄우고 설정 화면을 열어 줍니다. 이때 가속 꺼짐 상태가 잠시 풀린다는 점을 안내에 적습니다.
- **CJK 입력 소스 — 우선 수정**
  - `InputControlModule.swift:866` `TISSelectInputSource`가 문제입니다.
  - [외부·재확인] macism PR #35는 원인을 이렇게 설명합니다. 백그라운드 TIS 호출이 시스템 전역에서 소스를 먼저 바꾼 뒤 포커스 앱에 메시지 7을 보내고, 그 결과 IME가 activate 직후 deactivate됩니다.
  - 해결은 포커스된 앱의 TSM 포트로 요청을 보내는 방식입니다. 한·중·일 사용자 전체가 대상입니다.
- **고유 기능**: 마우스만 스크롤 방향 반전(트랙패드와 키 공유 [로컬]), 부드러운 스크롤, 사이드·가운데 버튼, Hyper 키, 앱별 입력 소스.
- **스크롤 속도 배율**: 네이티브 "Scrolling Speed"가 있습니다 [로컬]. 부드러운 스크롤의 하위 옵션으로만 둡니다.

### ScreenCapture — 유지, 고유 기능에 집중
- **네이티브**
  - ⇧⌘5 캡처, 마크업, 녹화
  - 26: Record Selected Window
  - 27: 시스템 오디오 녹음 [문서·재확인: "in macOS 27 Golden Gate or later, choose Include System Audio"]
  - 27: Visual Intelligence
- 26 사용자에게는 Rig의 시스템 오디오 녹음이 계속 필요합니다.
- **고유**: 스크롤 캡처, OCR을 바로 클립보드로, 핀, 픽셀 자, GIF, 빠른 오버레이.
- **27 전용 API**: `SCClipBufferingOutput`(최대 15초 버퍼), `SCRecordingEditor` [로컬 SDK]. 26 사용자와 갈리므로 버전 분기가 필요합니다.

### WindowManager — 유지 + 기본값 조정
- **네이티브**: 반·4분할, Fill, Center, Return to Previous Size, 드래그 타일링, margins on/off [로컬 27.3][문서]. 26·27에서 추가된 것은 없습니다 [외부].
- **고유**: ⅓·⅔·⅙, 거의 최대화, 단축키 반복 순환, 디스플레이 이동, 간격 값, 앱 제외, 레이아웃.
- **조정**
  - `snapOnDrag` 기본값을 off로 바꿉니다(P1-7).
  - 디스플레이 변경과 깨우기 때 프레임을 다시 조회합니다(Rectangle #1674, 외장 모니터 사용자) [외부].

### WindowSwitcher — 유지 + 수정
- 네이티브에 창 단위 전환기는 없습니다.
- P1-6을 적용합니다.
- 화면 기록 권한이 없는 사용자도 쓸 수 있도록 아이콘 모드를 둡니다.

### Clipboard — 유지 + 보강
- **네이티브**: Spotlight 클립보드 기록(26), 26.1+ 보존 30분/8시간/7일 [외부]. 핀·필터·제외 앱은 없습니다.
- P0-1(자동 붙여넣기)과 P1-2를 적용합니다.

### AudioControl — 유지
- 앱별 볼륨·EQ·출력, 마이크 음소거 단축키, BT 마이크 잠금 모두 네이티브에 없습니다 [외부].
- **26.0 사용자**: Tahoe 탭의 샘플레이트 버그로 SoundSource는 26.1+를 강하게 권장했습니다 [외부]. Rig의 앱별 믹서를 26.0에서 막을지, 최소 OS를 26.1로 올릴지 검토합니다 [판단].
- **BT·외장 장치 사용자**: 27에서 버퍼 크기 요청을 무시하는 BT 기기 때문에 크래시가 났습니다(SoundSource 6.1.4) [외부]. 테스트 매트릭스에 추가합니다.
- **보강**: BT 마이크 잠금을 우선순위 목록으로 확장합니다(AirBuddy 3 방식).

### DisplayControl — 유지 + 기본값 조정
- **[로컬]**: 사설 심볼과 `CGVirtualDisplay` 클래스가 27.3에 있습니다. 내장 디스플레이 밝기 읽기도 성공했습니다. DDC는 외장 모니터가 없어 측정하지 못했습니다.
- **외장 모니터 구간**: 포트에 따라 DDC가 안 될 수 있으므로 소프트웨어 디밍 대체 경로는 필수입니다 [외부]. M4/M5 사용자에게는 HiDPI 제한 우회용 가상 디스플레이가 중요합니다 [외부·재확인].
- **27.3**: `interceptBrightnessKeys` 기본값을 off로 바꿉니다(P1-7).
- **27**: HDR과 스케일 해상도를 함께 쓸 수 있습니다 [외부]. 이건 27에만 해당합니다. 26 사용자에게는 HiDPI 선택기가 여전히 필요하므로 우선순위를 그대로 둡니다.

### KeepAwake — 유지 + 컨트롤로 재포장
- **네이티브**: "Prevent your Mac from automatically sleeping when the display is off"(전원 연결 시) [로컬], `caffeinate`.
- **덮개 닫기**(`pmset disablesleep`)는 노트북 사용자에게만 해당합니다. 27에서는 실측되지 않았습니다 [외부]. 명시적으로 켰을 때만 동작하게 하고, 끌 때는 항상 원래 값으로 돌립니다.
- **데스크톱 맥**: 배터리 관련 옵션을 숨깁니다 [판단].
- **조치**: ControlWidget과 App Intent를 추가합니다.

### SystemMonitor — 유지
- 네이티브에 없습니다.
- SMC 키는 칩마다 다릅니다. Stats도 M6 온도 문제를 고쳤습니다 [외부]. 이 맥 외의 칩은 측정하지 못했습니다.

### AppUninstaller — 유지 + 보강
- 잔여 파일 정리는 네이티브에 없고, Launchpad는 26에서 제거됐습니다 [외부].
- **보강**
  - 삭제할 때 `tccutil reset All <bundleID>`를 실행합니다.
  - Group Containers 프롬프트를 처리합니다.
  - 27.3의 전체 디스크 접근 "특정 폴더만 허용"에 대응합니다 [외부·재확인: MacRumors "or folders (for Full Disk Access)"].

## 6. Intel — 지원하지 않음 (결정됨, 2026-12-15)

**결정**: Intel은 지원하지 않습니다. 2.2.0부터 Apple Silicon 전용(arm64)으로 빌드합니다. 이전 빌드가 universal이었던 것은 Intel 지원을 뜻하지 않습니다. Intel에서 실행하거나 시험한 적이 없습니다. 릴리스 노트와 웹사이트에서도 이전 버전을 Intel용으로 안내하지 않습니다.

**배경**
- 지금까지는 universal로 배포했고(`lipo`: x86_64 arm64) cask에도 아키텍처 제한이 없었습니다.
- 그런데 SMC는 "Apple Silicon Read-Only", DDC는 "Apple Silicon DDC/CI(IOAVService)" 경로로만 구현되어 있습니다(`PlatformCBridge.m:272`, `:673`).
- Intel에서 실행해 본 적이 없고, CI도 `macos-26` 러너 하나뿐입니다.
- macOS 26은 Intel의 마지막 버전입니다. Apple은 "All Intel-based software will no longer be compatible with macOS 28.0"이라고 밝혔습니다 [외부, `raw/baseline.md`].

**이미 설치한 Intel 사용자 — 추가 작업 없이 막힘 [외부·재확인, Sparkle 소스]**
- Sparkle 2.9부터 `<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>`가 붙은 항목은 Intel 맥에 업데이트로 제공되지 않습니다. CHANGELOG 2.9.0: "Add sparkle:hardwareRequirements for enforcing an Apple silicon (arm64) requirement (#2797)"
- 배포된 1.0.0, 2.0.0, 2.1.0은 모두 Sparkle 2.10.1을 포함합니다(각 태그의 `Package.resolved`, 설치된 앱의 프레임워크 버전으로 확인). 따라서 기존 Intel 설치본은 이 태그를 이해합니다.
- release.yml이 쓰는 `generate_appcast`(2.10.1)는 이 태그를 자동으로 붙입니다. `ArchiveItem.swift`를 보면, 메인 실행 파일에 x86_64 슬라이스가 없고 `LSMinimumSystemVersion`이 27.0 미만이면 `hardwareRequirements = arm64`를 넣습니다. Rig는 26.0이므로 해당합니다.
- 업데이트를 직접 확인한 Intel 사용자에게는 Sparkle 기본 알림이 "시스템과 호환되지 않음"을 표시하고, 항목의 `<link>`로 안내합니다 [문서·재확인].
- Homebrew cask는 `auto_updates true`라 brew가 자동으로 올리지 않습니다. `depends_on arch: :arm64`를 추가하면 Intel에서 새로 설치하는 것도 막힙니다 [문서·재확인: Cask Cookbook].

**변경할 곳**

| 위치 | 변경 |
|---|---|
| `project.yml` `settings.base` | `ARCHS: arm64`. xcodegen이 없어 `Rig.xcodeproj`의 프로젝트 설정 두 곳에도 같은 값을 넣음. 앱, XPC 워커, 헬퍼에 모두 적용됨 (반영) |
| `Packaging/rig.rb` | `depends_on arch: :arm64`. 2.2.0 버전을 올리는 PR에서 반영. 별도 탭 저장소는 없음 |
| release.yml | 반영. `appcast.xml`을 만든 뒤 앱·XPC 워커·헬퍼의 `lipo -archs`가 정확히 `arm64`인지, 이번 버전 항목이 하나이고 `hardwareRequirements`에 arm64가 있는지 검사함. 실패하면 게시하지 않음. `dry_run` 입력으로 게시 없이 서명·공증한 DMG와 appcast를 아티팩트로 받을 수 있음 |
| 릴리스 노트, 웹사이트 | "Apple silicon 필요, Intel 지원 안 함". 이전 버전은 안내하지 않음 (반영) |
| 코드 | 정리할 Intel 전용 분기가 없음(`x86_64`, `arch(` 검색 결과 0건) |

**시험 릴리스로 확인 (dry run, 같은 날)**
- `release.yml`을 `dry_run`으로 v2.2.0 이름으로 돌렸습니다. 공증이 통과했고, 검사 단계가 "appcast.xml item 2.2.0: hardwareRequirements=arm64"를 출력했습니다.
- 받은 appcast에는 2.1.0, 2.0.0, 1.0.0 항목이 그대로 남아 있습니다. 그래서 Intel 맥에서는 Sparkle이 2.2.0을 제공하지 않습니다.
- 검사 스크립트를 일부러 틀린 appcast(태그 없음, 버전 없음)로도 돌려 실패하는 것을 확인했습니다.

**게시 (같은 날)**
- `v2.2.0` 태그로 빌드 6을 게시했습니다. 게시된 DMG와 appcast가 위와 같은 조건을 만족합니다(V46).
- 26.6.2 VM에서 공개된 2.1.0이 Sparkle로 2.2.0을 받아 설치하고 다시 실행하는 것을 확인했습니다(V47). Intel 맥에서 2.2.0을 건너뛰는 것은 Intel 맥이 없어 직접 보지 못했습니다. 근거는 Sparkle 소스와 appcast의 태그입니다.

## 7. 모듈·기능을 빼거나 끌 때 필요한 것
- `ConfigStore.migrateIfNeeded`에서 정리할 항목. 2.2.0이 schemaVersion 3을 기본값 고정에 썼으므로 다음 정리는 3→4입니다.
  - `enabledModules`
  - 해당 `hotkeys`
  - `pinnedControlCenterModules`
  - 모듈 설정
- 시스템 설정을 건드린 기능(`linearPointer`, `pmset disablesleep`)은 원래 값을 복원하거나 네이티브 설정으로 이관합니다.
- 기본값을 바꿀 때는 기존 `config.json`이 있는 사용자의 모듈 설정에 이전 기본값을 명시적으로 기록합니다. 그래야 새 기본값이 신규 설치에만 적용됩니다(P1-7). 2.2.0에서 `snapOnDrag`, `finderCopyPathEnabled`에 적용했습니다.
- 단축키나 동작이 바뀌는 경우(경로 복사 기본값 등)는 릴리스 노트에 적습니다. Sparkle 자동 업데이트로 모든 사용자에게 적용되기 때문입니다.

## 8. 새로 추가할 것 (변경 없음, 사용자 범위 확인)
- **Control Center 컨트롤 + App Intents**
  - [로컬] "System and app controls can be configured to appear in both Control Center and the menu bar."
  - [외부] WWDC25 278
  - 26+ 사용자 전체가 쓸 수 있습니다.
- **Drop Shelf**: 권한이 필요 없어서 모든 구간에서 똑같이 동작합니다 [판단].
- **검토 후 제외** (`raw/missing.md`는 이 중 여러 개를 "추가"로 권했지만, 아래 이유로 제외합니다)

| 후보 | 제외 이유 |
|---|---|
| 배터리 충전 제한 (AlDente) | 26.4+ 네이티브 [문서·재확인: "When using macOS Tahoe 26.4 or later, you can also set a charge limit"]. 26.0–26.3 사용자는 같은 메이저 안에서 무료로 업데이트 가능 |
| Launchpad 대체 | Apps 앱(`com.apple.apps.launcher`)이 있음 [로컬]. 큰 UI 작업에 비해 Rig와 잘 맞지 않음 [판단] |
| 창 항상 위에 고정 | 공개 API가 없음. ScreenCaptureKit 미러링 해킹은 Accessibility와 Screen Recording 두 권한이 필요함 [외부] |
| 키보드로 클릭 (Homerow류) | Accessibility에 전적으로 의존해 27.3 앱별 권한과 충돌함. OS 업데이트마다 깨짐(Homerow도 27용 패치) [외부] |
| 텍스트 확장 | 네이티브 Text Replacements가 있음 [로컬] |
| 노치 유틸 | Rig의 범위(시스템 유틸리티)에서 벗어남 [판단]. 27.3의 메뉴바 Live Activities는 26 사용자에게 없으므로 제외 이유로 쓰지 않음 |
| 커서 찾기, 카메라·마이크 표시기, 런처 | 네이티브(흔들어서 커서 확대, 프라이버시 점, Spotlight 액션) [외부] |
| 온디바이스 AI 텍스트 변환 | 네이티브 Writing Tools와 겹침 [로컬]. Apple Intelligence가 켜져 있어야 해서 쓸 수 있는 사용자가 제한됨 [판단] |
| 메뉴바 달력, BT 배터리, 유휴 앱 자동 종료, 프레젠테이션 모드 | 수요 근거가 약해서 보류 |

## 9. 검증 상태
- **원문을 다시 받아 확인한 외부 출처**
  - macism PR #35, AltTab #6025 (GitHub API)
  - support.apple.com/102618, /102338
  - Apple Mac 사용 설명서 26판: Mouse(Pointer acceleration), Desktop & Dock(Show Items)
  - MacRumors 2026-11-16, TidBITS 2026-12-08
  - smcleod.net 2026-03-29
  - Dozer 부활 글 2026-10-06
  - Hidden Bar(MIT) v1.13.4 소스와 문서: `HBNativeVisibilityShim.m`, `MenuBarEngineFactory.swift`, `NativeVisibilityEngine.swift`, `MenuBarClock.swift`, `CaptureActivityMonitor.swift`, `docs/ARCHITECTURE.md`, 릴리스 노트 1.11.2–1.13.4
  - Thaw 문서(`docs/ARCHITECTURE.md`, `PERMISSIONS.md`, `VERSIONS.md`, `FREQUENT_ISSUES.md`)와 legacy/thaw-2 `SourcePIDCache.swift` 주석 (GPL-3.0, 설명만 참고)
  - SaneBar CHANGELOG 2.1.91
- **가상 머신에서 직접 확인한 것** (Tart, 26.6.2와 27.2 기본 이미지, 27.2에서 올린 27.3, `local-evidence.md` V1–V33)
  - 26의 상태 아이템 창 소유자, 길이 방식 숨기기, AX 목록·누르기
  - 27의 시험 모드 API 실행, 강제 종료 시 해제, 시스템 아이템 번호, MenuBarAgent 재시작, /Applications 밖 실행, 시계 클릭, 녹음 감지
  - 수정한 Rig Debug 빌드의 접기·펼치기, 검색, 숨긴 아이템 클릭, 시계 클릭과 녹음 시작 시 펼치기
  - 서명·공증한 2.2.0 시험 빌드(V34–V45): 아키텍처와 공증, 손으로 만든 설정과 공개된 2.1.0이 만든 설정의 마이그레이션, 26.6.2와 27.3의 접기·목록, 27.3 표시기 숨김, 27.3 클립보드, 26 자동 붙여넣기, 27.3 권한 확인 경로
- 나머지 외부 인용은 `raw/`의 에이전트 보고입니다.
- **아직 확인하지 못한 것**
  - 27.3에서 앱별로만 허용한 손쉬운 사용 권한과 권한 요청 창(VM에서 재현하지 못함, V30, V39, V41)
  - 메뉴바 모듈 외의 26 동작(VM으로 할 수 있지만 이번에는 메뉴바만 확인)
  - 노치, 꽉 찬 메뉴바(« 오버플로), 여러 모니터에서의 메뉴바 목록
  - DDC
  - M1–M4·M6의 SMC 키
  - 새 계정에서 27.3 권한 흐름(클립보드는 V37로 확인)
  - `pmset disablesleep`
  - `Privacy_ListenEvent` 딥링크
  - XDR 오버레이
  - 26판 "Copy as Pathname" 문서

## 10. 원본 자료
- `local-evidence.md`: 로컬 확인 목록
- `raw/*.md`: 에이전트 리서치 7개(출처 URL 전체)
