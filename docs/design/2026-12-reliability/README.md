# Rig 안정성 재설계 (2026-12-19)

- **상태**: 설계안, 구현 전. 에이전트가 구현하므로 범위는 나누지 않는다. 다만 의존 순서는 있다(§14).
- **근거**: [audit.md](audit.md)는 7개 영역을 전수 점검한 결과다. 발견 ID는 W, C, A, D, S, M, K, X로 붙였다. 2.0.0–2.2.0 크래시 리포트 11건도 근거로 썼다.
- **증거 표기**: research 문서와 같다. [로컬]은 이 맥(macOS 27.3)에서 직접 확인한 것, [VM]은 Tart VM(27.2, 26.6)에서 확인한 것, [문서]는 Apple 문서, [판단]은 설계 판단이다.

## 0. 요약

### 직접 원인

`AudioControlModule.swift:1263`이 원인이다.

- 3초 타이머가 `Dictionary(uniqueKeysWithValues:)`로 pid 사전을 만든다. pid가 -1인 앱이 둘이면 trap이 나서 앱이 종료된다.
- 크래시 11건이 모두 이 지점이다. 2.0.0부터 2.2.0까지 전부 같고, 중복 키 레지스터 값도 모두 -1이었다 [로컬].

### 점검에서 드러난 실패 부류

직접 원인은 증상일 뿐이다. 점검해 보니 같은 실패가 다섯 부류로 반복된다.

1. **trap 하나가 앱 전체를 죽인다.** 모든 모듈이 한 프로세스에서 돈다. 같은 패턴이 W1에 하나 더 있다.
2. **죽은 뒤 아무도 살리지 않는다.**
   - 재실행이 없다(K4).
   - 서킷브레이커는 런타임 크래시를 보지 못한다(K3).
   - dSYM과 로그가 없어 원인 추적도 안 된다(X1, X2).
3. **기능이 조용히 멈춘다.**
   - 이벤트 탭이 영구 정지된다(K1).
   - 권한을 다시 줘도 복구되지 않는다(K2).
   - 실패를 그냥 넘긴다(C5, A3, D4).
4. **크래시가 시스템에 흔적을 남긴다.** `pmset disablesleep`(C7, D2), `hidutil` 매핑(C1, C4), 포인터 설정(C9)이 그렇다.
5. **근거 없이 파괴적 동작을 한다.**
   - AX 조회 실패를 "창 0개"로 보고 앱을 종료한다(M1).
   - 번들 ID 접두사 매칭으로 다른 앱 데이터를 지우려 한다(M4).

여기에 메인 스레드 블로킹이 모든 영역에 걸쳐 있다(A1, C3, S4, M2, M7).

### 설계 원칙: crash-only

크래시를 0으로 만들 수는 없다. 그래서 순서를 이렇게 둔다.

1. 죽어도 수 초 안에 원래 상태로 돌아온다.
2. 무엇이 죽였는지 알아내 그 모듈만 격리한다.
3. 죽어도 시스템에 흔적을 남기지 않는다.
4. 그 위에서 trap과 블로킹을 구조적으로 줄인다.

### 구성 요소

| 절 | 구성 요소 | 해결하는 부류 |
|---|---|---|
| §2 | RigSupervisor: 재실행, 크래시 원장, 귀속, 격리, 영구 효과 되돌림 | 2, 4 |
| §3 | ModuleRuntime: 모듈의 모든 실행 진입점과 OS 자원을 런타임이 소유 | 1, 3, 블로킹 |
| §4 | InputRouter: 영구 정지가 없는 이벤트 탭 | 3 |
| §5 | SystemEffects: 영구 시스템 변경의 저널 | 4 |
| §6 | OS 경계 클라이언트: AXClient, XPCClient, RunningApps, KeyboardLayoutCache | 1, 3, 5, 블로킹 |
| §7 | 설정과 저장소 | 3 |
| §8 | 파괴적 동작 정책 | 5 |
| §9 | 자원 예산 | 블로킹, 메모리 |
| §10 | 관측성과 릴리스 | 2 |
| §11 | 가드레일: lint, 테스트, Crash Lab | 전부 |

## 1. 프로세스 구성

```
              launchd (사용자 세션, Aqua)
                │  RunAtLoad + MachService on-demand
                ▼
        RigSupervisor (LaunchAgent, Foundation + NSWorkspace)
          │  XPC: hello / goodbye / state         ▲  kqueue NOTE_EXIT
          │  NSWorkspace.openApplication           │
          ▼                                         │
  Rig.app (UI + ModuleHost + 모듈 12개) ────────────┘
     │ XPCClient              │ XPCClient              │ XPCClient (감사 토큰 검증)
     ▼                        ▼                        ▼
 RigMonitorWorker        RigDisplayWorker        RigSystemHelper (root daemon)
```

- 새로 생기는 프로세스는 RigSupervisor 하나다.
- 기존 워커 2개와 헬퍼는 유지한다. 연결 계층(§6.2)과 헬퍼의 상태 관리(§5.3)만 바꾼다.
- 모듈을 별도 프로세스로 쪼개지 않는다(결정 §15-1).

## 2. RigSupervisor

### 2.1 등록과 수명

- **등록**: `Contents/Library/LaunchAgents/ai.minocorp.rig.supervisor.plist`을 `SMAppService.agent(plistName:)`로 등록한다. 실행 파일은 `Contents/MacOS/RigSupervisor`(BundleProgram)다.
- **plist**: `RunAtLoad=true`, `KeepAlive=false`, `MachServices={ai.minocorp.rig.supervisor=true}`, `LimitLoadToSessionType=Aqua`, `ProcessType=Background`.
- **로그인 시**: 정책 파일 `runtime/supervisor-policy.json`의 `launchAtLogin`을 본다. 참이면 앱을 띄우고, 거짓이면 바로 종료한다. 이후에는 앱이 연결할 때 on-demand로 다시 뜬다.
- **상주 범위**: 앱이 살아 있는 동안만 상주한다. 앱이 정상 종료하면 정리하고 같이 종료한다. 단, 원장을 쓰지 못해 메모리에만 들고 있으면 쓸 수 있을 때까지 남아 60초마다 다시 쓴다. 종료하면 다음 실행이 옛 파일을 읽어 안전 모드와 재실행 중단 횟수를 잃는다 [VM].
- **로그인 항목 일원화**: 로그인 시 실행은 `SMAppService.mainApp` 대신 supervisor가 맡는다. 메커니즘을 하나로 줄인다.
- **버전 일치**: 앱이 `hello`에 빌드 번호를 보낸다. supervisor의 빌드와 다르면 supervisor가 `exit(0)`한다. 다음 연결 때 새 바이너리로 뜬다(Sparkle 업데이트 이후 상황).
- **supervisor가 없을 때**: 등록되지 않았거나 사용자가 로그인 항목에서 끈 경우다.
  - `SMAppService` 상태가 `notFound`나 `notRegistered`면 둘 다 "자동 복구 꺼짐"으로 본다. 처음 `register()` 전 상태는 `notFound`다 [VM].
  - 버전 불일치로 supervisor를 내린 게 아닌데 XPC interruption이 오면, 사용자가 로그인 항목에서 끈 것으로 본다. `unregister()`는 실행 중인 supervisor를 즉시 종료한다 [VM]. 크래시로 세지 않는다.
  - 앱은 정상 동작한다.
  - 설정 화면에 "자동 복구 꺼짐"과 켜기 버튼을 보여 준다. 안내 문구는 "로그인 항목 및 확장 프로그램"을 가리킨다.
  - 원장은 앱이 직접 읽으므로 격리는 계속 적용된다.
- **등록 UX** [VM]: ad-hoc 서명으로도 `register()` 직후 `enabled`가 되고 사용자 승인은 필요 없다. 약 10초 뒤 "App Background Activity" 알림이 한 번 뜬다. 재부팅 후 `RunAtLoad`로 뜬 supervisor가 앱을 띄우는 것도 확인했다.

### 2.2 종료 판별과 재실행 정책

앱은 연결하자마자 `hello(pid, build)`를 보낸다. 정상 종료 직전에는 `goodbye(reason)`을 보내며, reason은 `.userQuit | .update | .logout | .relaunchForPermission` 중 하나다.

supervisor는 kqueue `EVFILT_PROC NOTE_EXIT`를 종료 트리거로 쓴다. XPC invalidation은 크래시 후 1–4ms에, NOTE_EXIT보다 약 15ms 먼저 오지만 신호로만 쓴다 [VM]. 크래시 판별은 pid가 같은 `.ips`가 나타나는 즉시 끝낸다. 보통 0.2–0.4초, 부팅 후 첫 크래시는 최대 9.7초 걸렸으므로 최대 30초까지 기다린다 [VM].

| 종료 | 판별 | 재실행 | 영구 효과 되돌림 | 원장 |
|---|---|---|---|---|
| 정상 종료 | goodbye를 받음 | 안 함. update와 relaunch는 Sparkle이나 앱이 직접 띄운다 | 앱이 stop에서 이미 처리 | 기록 안 함 |
| 크래시 | goodbye 없음, 30초 안에 pid가 같은 `Rig-*.ips`가 생김 (생기는 즉시 판정) | 함. 2s → 10s → 60s 백오프 | 즉시 | 크래시 기록과 귀속 |
| 메모리 강제 종료 | goodbye 없음, `JetsamEvent`에 pid가 있음(읽을 수 있을 때) | 함 | 즉시 | 기록 |
| 사용자 강제 종료 (`kill -9`, 활동 모니터) | goodbye 없음, 리포트도 없음 | 안 함 | 즉시 | unclean만 기록 |

- **재실행 중단**: 10분 안에 비정상 종료가 5회면 재실행을 멈춘다. 다음에 사용자가 직접 실행하면 안전 모드로 뜬다.
- **재실행 방법**: `NSWorkspace.openApplication(at:configuration:)`에 `activates=false`, 인자 `--recovered <crashID>`를 넘긴다. LaunchAgent로 뜬 도구에서 호출해도 앱은 accessory로 뜨고, 부모는 launchd(ppid 1)이며 responsible 프로세스는 앱 자신이다. 인자도 전달된다 [VM].

### 2.3 크래시 귀속

목표는 크래시 리포트만으로 "어느 모듈이 죽였나"를 결정적으로 판단하는 것이다. 런타임 비용은 0이어야 한다. 실행 가능 여부는 §16 스파이크 2에서 먼저 확인한다.

**빌드 시: 주소 구간 맵 만들기**

1. `Modules` 타깃을 모듈별 SwiftPM 타깃으로 나눈다(§12.0).
2. Release 링크에서 `LD_GENERATE_MAP_FILE=YES`로 링크 맵을 만든다.
3. 빌드 단계 스크립트 `scripts/gen-crash-attribution.py`가 심볼을 오브젝트 파일로, 오브젝트 파일을 타깃으로 묶는다.
4. 결과를 `Contents/Resources/CrashAttribution.json`에 쓴다. 내용은 이미지 UUID와 타깃별 주소 구간뿐이고, 심볼 이름은 넣지 않는다.

**크래시 시: supervisor가 `.ips`를 판정**

1. `usedImages`에서 Rig 이미지 UUID가 맵의 UUID와 같은지 확인한다. 다르면 2단계를 건너뛴다.
2. 프레임을 위에서부터 본다. ObjC 예외면 `lastExceptionBacktrace`를 먼저, 아니면 faulting thread를 본다.
   - Rig 이미지 안의 `imageOffset`이 처음으로 모듈 타깃 구간에 들어가는 프레임을 찾는다. 그 모듈이 범인이다(confidence high).
   - Rig 프레임이 전부 CoreKit, CoreUI, App에 있으면 `core`로 판정한다.
3. Rig 프레임이 없으면 스레드의 `queue` 또는 `name` 라벨을 본다. `ai.minocorp.rig.<moduleID>.` 접두사가 있으면 그 모듈이다(medium). 모듈 큐는 이 규칙으로 이름을 짓는다(§3).
4. 그 밖은 `unknown`이다.

이번 11건이라면 프레임 `0xb73b0`, 그 호출자 `0xa8da8`(`refreshActiveAudioApps`)를 거쳐 모두 `audioControl`로 귀속됐을 것이다. 이 경로는 디스어셈블로 확인했다 [로컬].

### 2.4 격리와 안전 모드 (CircuitBreaker 대체)

**원장**

- `runtime/crash-ledger.json`에 최근 50건을 둔다.
- 항목 필드: `{id, time, build, module, confidence, exceptionType, signal, queue, uptimeSec}`.
- 원본 `.ips`는 `runtime/diagnostics/`에 최근 20개를 복사해 둔다.

**규칙**

- **격리**: 같은 빌드에서 같은 모듈이 24시간 안에 2회 죽이면 그 모듈을 격리한다. 그 빌드인 동안은 자동으로 시작하지 않는다.
- **격리 해제**: 업데이트로 빌드가 바뀌면 격리를 푼다. 고쳐졌을 수 있기 때문이다. 다시 2회 죽이면 다시 격리한다.
- **안전 모드**: `core`나 `unknown`이 10분 안에 3회면 다음 실행을 안전 모드로 한다. 모듈을 자동 시작하지 않고, 배너에서 "모듈 하나씩 켜기"를 제공한다.
- **세지 않는 것**: 정상 종료, 권한 부족, start 실패는 크래시로 세지 않는다.

**앱 쪽 반영과 UI**

- 앱은 `hello`의 응답으로 `{quarantined, safeMode, lastRecovery}`를 받아 ModuleHost에 반영한다.
- 메뉴 막대 아이콘에 경고 점을 찍고, Control Center 맨 위에 배너를 띄운다. 예: "AudioControl이 Rig를 2번 종료시켜 꺼 두었습니다 · 다시 켜기 · 자세히".
- 시스템 알림 권한은 새로 요청하지 않는다.
- 기존 `CircuitBreaker`와 `sentinels/` 디렉터리는 삭제한다.

### 2.5 supervisor 자체의 규칙

- Foundation과 `NSWorkspace`만 쓴다.
- §11의 trap 금지 규칙을 가장 엄격하게 적용한다. `.ips` 파싱이 어떻게 실패하든 결과는 `unknown`이어야 한다.
- 파서, 귀속, 정책은 순수 함수로 두고 단위 테스트한다.

## 3. ModuleRuntime

### 문제

지금은 모듈이 Timer, observer, Task, DispatchQueue, NSXPCConnection, AX, Process를 각자 만들고 각자 정리한다. 그래서 모듈마다 같은 문제가 되풀이된다.

- 누수(K7)
- 재무장 실패(C8, A7, M9)
- 메인 블로킹(A1, M7)
- 크래시와 행의 귀속 불가

### 원칙

- 모듈은 OS 자원을 직접 만들지 않는다. `ModuleRuntime`이 만들고, 기록하고, 감싸고, 정리한다.
- start할 때마다 새 runtime(세대)이 생긴다.
- stop, 실패, 격리 중 하나가 일어나면 runtime이 닫히고, 그 세대의 콜백은 모두 무효가 된다.

### 3.1 계약 (스케치)

```swift
public struct ModuleDescriptor: Sendable {
    public let id: String
    public let name: String
    public let symbolName: String
    public let requiredPermissions: Set<SystemPermission>
    public let optionalPermissions: Set<SystemPermission>
    public let inputLanes: Set<InputLane>          // 사용하는 탭 레인 (§4)
    public let effects: Set<SystemEffectKind>      // 소유할 수 있는 영구 효과 (§5)
}

@MainActor
public protocol UtilityModule: AnyObject {
    static var descriptor: ModuleDescriptor { get }
    func start(_ rt: ModuleRuntime) async throws
    func willStop(_ rt: ModuleRuntime) async          // 선택. 자원 회수는 runtime이 보장
    func configDidChange(_ rt: ModuleRuntime) async
    func makeSettingsView(_ ctx: ModuleSettingsContext) -> AnyView   // 실행 여부와 무관
    func makeControls(_ ctx: ModuleSettingsContext) -> [ControlCenterItem]
}

@MainActor
public final class ModuleRuntime {
    public let id: String
    public let log: Logger                          // §10.1
    public let config: ModuleConfigStore            // 타입 있는 설정, sanitized() 적용 (§7)
    public let input: InputRegistrar                // §4
    public let hotkeys: HotkeyRegistrar
    public let effects: EffectRegistrar             // §5
    public let ax: AXClient                         // §6.1, 모듈 전용 큐
    public let services: ServiceClients             // §6.2 워커와 헬퍼
    public var health: ModuleHealth                 // .ok / .degraded(reason)

    public func every(_ interval: Duration, _ label: StaticString,
                      pauseWhileAsleep: Bool = true,
                      _ body: @escaping @MainActor () -> Void)
    public func observe(_ source: NotificationSource, _ name: Notification.Name,
                        _ label: StaticString,
                        _ body: @escaping @MainActor (Notification) -> Void)
    public func watch(_ url: URL, _ label: StaticString,
                      _ body: @escaping @MainActor () -> Void)
    public func task(_ label: StaticString,
                     _ body: @escaping @MainActor () async -> Void)
    public func blocking<T: Sendable>(_ label: StaticString,
                                      timeout: Duration = .seconds(2),
                                      coalesce: Bool = false,
                                      _ body: @escaping @Sendable () throws -> T) async throws -> T
    public func run(_ tool: URL, _ args: [String], timeout: Duration) async throws -> ToolResult
}
```

### 3.2 실행 규칙

- **메인 액터**: UI 상태와 짧은 동기 로직만 둔다. 다음은 메인에서 금지한다.
  - 프로세스 간 동기 호출: AX, CoreAudio HAL의 장치·탭 조작, 동기 XPC
  - 파일 IO
  - 이미지 인코딩

  Debug 빌드에서는 `rt.blocking`과 AXClient 안에 `dispatchPrecondition(condition: .notOnQueue(.main))`을 둔다.
- **모듈 작업 큐**: 모듈마다 직렬 큐 `ai.minocorp.rig.<moduleID>.work`를 둔다. `rt.blocking`의 동작은 이렇다.
  - 타임아웃이 지나면 호출자는 `.timedOut`을 받고, 모듈 health는 degraded가 된다.
  - 큐 안의 작업은 취소할 수 없다. 그래서 같은 label의 대기 작업은 최대 1개로 합친다(coalesce). 밀린 작업이 끝없이 쌓이지 않게 하기 위해서다.
- **콜백 감싸기**: 모든 동기 콜백은 시작할 때 `ActivityTracker`에 (모듈, label, 시작 시각)을 쓰고 끝나면 지운다. 원자 변수 하나라 비용은 무시할 만하다. 메인 스레드 감시(§10.3)가 행을 이 정보로 모듈에 귀속한다.
- **타이머**: `rt.every`는 common 런루프 모드에서 돈다. 메뉴 추적이나 모달 중에도 멈추지 않는다(C8).
- **잠자기**: `pauseWhileAsleep`이면 런타임이 잠자기와 깨어남에 맞춰 멈추고 재개한다. 깨어남 알림을 놓쳐도, 다음 tick에서 마지막 tick 이후 흐른 시간을 보고 스스로 재개한다(C8).
- **파일 감시**: `rt.watch`는 대상이 삭제되거나, 이름이 바뀌거나, 권한(FDA)이 바뀌면 다시 무장한다(A7, M9). 파일 읽기는 작업 큐에서 한다.
- **외부 프로세스**: `rt.run`은 작업 큐에서 실행하고, 타임아웃이 지나면 terminate한다.

### 3.3 ModuleHost

- **독립 reconcile**: 모듈마다 reconcile을 따로 직렬화한다. 한 모듈의 start가 멈춰도 다른 모듈은 진행한다(K8).
- **타임아웃**: start와 stop은 각 10초다. 넘으면 runtime을 닫고 `.failed(.timeout)`로 둔다.
- **start 실패**: start가 throw하면 runtime을 닫아, 그때까지 만든 자원을 모두 회수한다(K7). 자동 재시도는 5초 → 30초 → 5분이고, 그 뒤로는 수동이다.
- **상태**: `.off`, `.starting`, `.running(Health)`, `.needsPermission(Set)`, `.failed(reason, nextRetry)`, `.quarantined(CrashSummary)`, `.safeMode`.
- **권한 변화**: 필요 권한이 바뀐 모듈만 재시작한다. 이벤트 탭은 InputRouter가 따로 복구한다(§4, K2).
- **설정 다시 읽기**: 설정 폴더를 바꾸거나 파일이 밖에서 편집돼 다시 읽을 때는 항상 전체 reconcile한다. 모듈 켜기·끄기도 즉시 반영된다(K10).
- **앱 종료**: 모든 모듈의 stop을 병렬로 돌리고, 전체 상한은 5초다. 넘으면 영구 효과만 되돌리고 종료한다. 이렇게 해야 Sparkle 재실행이 막히지 않는다(K8).
- **입력 일시 정지**: 단축키 녹음 중 정지는 `host.suspendInput(token)`으로 한다. 창이 닫히거나, 30초가 지나거나, 토큰이 해제되면 자동으로 재개한다(K6).

## 4. InputRouter (EventTapEngine 대체)

- **레인**: keyboard(keyDown, keyUp, flagsChanged), pointer(버튼, 스크롤, 드래그), media(NX_SYSDEFINED) 세 개다. 레인마다 전용 스레드를 둔다.
- **레인 상태**: `off`(핸들러 없음), `blocked(permission)`, `starting`, `running`, `recovering(nextAttempt)`. **영구 정지 상태는 없다**(K1).
- **비활성화 처리**
  - `tapDisabledByTimeout`이나 `tapDisabledByUserInput`을 받으면 즉시 다시 켠다.
  - 30초 안에 3회면 탭을 파괴하고 새로 만든다. 백오프는 0.5s → 1s → 2s → … → 30s다.
  - 60초 동안 정상이면 백오프를 초기화한다.
- **리셋 알림**
  - 재활성화, 재생성, 정지 때 그 레인의 모든 핸들러에 `laneDidReset()`을 보낸다.
  - 핸들러는 일시 상태를 지운다. 예: 스위처의 `isActive`, `hyperHeld`, `swallowedButtons`(W3, C6).
  - 핸들러 등록 API에서 이 콜백은 필수다.
- **핸들러 예산**
  - 핸들러별로 소요 시간을 잰다.
  - 50ms 초과가 60초에 3회이거나 200ms 초과가 1회면 그 핸들러만 일시 정지한다. 이벤트는 그대로 통과시킨다.
  - 모듈 health를 degraded로 바꾸고 로그를 남긴다. 레인과 다른 모듈은 영향이 없다.
  - 5분 뒤 자동으로 재개한다.
- **핸들러 규칙**
  - 잠금으로 보호된 스냅샷만 읽고 바로 반환한다. AX, XPC, 파일, TIS 호출은 금지다(§11).
  - Finder 편집 여부(M8) 같은 판단은 모듈 작업 큐에서 AX observer로 미리 계산해 스냅샷에 둔다.
  - 불확실하면 이벤트를 통과시킨다.
- **권한**
  - 손쉬운 사용 권한이 회수되면 레인만 `blocked`로 바꾸고 핸들러 등록은 유지한다.
  - 권한을 다시 주면 레인을 재시작한다(K2). 모듈 재시작은 필요 없다.
- **키 문자 변환**: `KeyboardLayoutCache`(§6.4)를 쓴다(W2, D1).
- **Carbon 단축키**: 등록 실패를 상태로 노출한다. 단축키 설정 화면에 "다른 앱과 충돌"로 보여 준다(K13).

## 5. SystemEffects

### 5.1 분류

| 효과 | 지속 범위 | 소유 모듈 | 되돌리는 주체 |
|---|---|---|---|
| `pmset disablesleep` | 영구. 재부팅 후에도 남음 | KeepAwake | RigSystemHelper(연결 단위) |
| `hidutil UserKeyMapping` (Caps→F18) | 로그아웃까지 | InputControl | 앱, 비정상 종료 시 supervisor |
| `com.apple.mouse.linear`, 마우스 scaling | 영구 | InputControl | 앱, 비정상 종료 시 supervisor |
| IOPM assertion, 감마, 가상 디스플레이, 메뉴 막대 표시 assertion, 오디오 프로세스 탭 | 프로세스 | 각 모듈 | OS가 자동으로 정리. 재실행 후 모듈이 다시 설정 |

- 프로세스 범위 효과는 저널에 넣지 않는다.
- 앱이 살아 있는 동안 생기는 고착(D3 감마)은 각 모듈에서 고친다.

### 5.2 저널

- **API**: `rt.effects.hold(.hidKeyMapping(.capsLockToF18))`와 `.release(...)`.
- **write-ahead**: 실제로 바꾸기 전에 `runtime/effects.json`에 `{effect, value, original, owner, build, appliedAt}`를 원자적으로 쓴다.
- **부팅 시 reconcile**: 모듈을 시작하기 전에 항목마다 실제 시스템 상태를 읽어 비교한다.
  - 소유 모듈이 켜져 있고 그 효과를 원하면 유지한다.
  - 아니면 `original`로 되돌린다.
  - 캐시된 플래그로 판단하지 않는다. C1의 UserDefaults 캐시는 삭제한다.
- **hidutil**: 현재 매핑을 읽어 Rig의 쌍만 더하거나 뺀다. 사용자의 다른 매핑은 보존한다(C4).
  - `hidutil property --get UserKeyMapping`의 출력은 JSON이 아니다. HID 서비스마다 `RegistryID  Key  Value` 줄이 있고, 값은 십진수를 쓰는 옛 plist 텍스트다. 설정한 적 없는 서비스는 `(null)`이다 [VM].
  - 그래서 키보드 서비스 줄만 고르는 관대한 파서를 쓰거나(캡처한 출력을 픽스처로 테스트), IOKit(`IOHIDEventSystemClient`)으로 직접 읽고 쓴다.
  - 재부팅하면 매핑이 모두 사라진다. 부팅 reconcile은 hidutil 효과가 없어진 상태를 정상으로 다룬다 [VM].
- **직렬화**: 모든 효과 조작은 하나의 직렬 큐에서 한다(C4의 순서 뒤바뀜).
- **포인터 설정**: Rig가 바꾼 적이 있을 때만 되돌린다(C9).
- **비정상 종료**: supervisor가 종료 직후 저널을 읽어, 사용자 권한으로 되돌릴 수 있는 효과를 즉시 되돌린다. 앱이 재실행되면 모듈이 다시 hold한다.

### 5.3 RigSystemHelper

- **연결 단위 보유**: `disablesleep`을 누가 쥐고 있는지 XPC 연결 단위로 추적한다. 보유 연결이 모두 끊기면 즉시 0으로 되돌린다. 앱 크래시도 여기에 포함된다(C7, D2).
- **재부팅 대비**: 헬퍼가 직접 켰다는 표시를 `/Library/Application Support/Rig/helper-state.json`(root 소유)에 남긴다. 헬퍼가 시작할 때 보유자가 없으면 되돌린다.
- **클라이언트 검증**: PID 대신 `NSXPCConnection.setCodeSigningRequirement`(감사 토큰 기반)로 검증한다(D6).
- **앱 쪽 연결**: XPCClient(§6.2)를 쓴다.

## 6. OS 경계 클라이언트 (CoreKit)

### 6.1 AXClient

- **실행 위치**: 모듈 전용 큐 `ai.minocorp.rig.<moduleID>.ax`에서만 실행한다.
- **타임아웃**: 만드는 모든 `AXUIElement`를 `AXRef`로 감싸고 메시징 타임아웃(기본 0.25s)을 건다. 속성 값으로 받은 자식 요소도 포함한다(W4, M7).
- **결과 타입**: 실패와 빈 결과를 구분한다. `enum AXRead<T> { case value(T), failed(AXError) }`. `standardWindows(pid)`가 실패하면 `.failed`이지 `[]`가 아니다(M1).
- **마감 시간**: 여러 앱을 순회할 때는 전체 마감 시간(예: 0.8s)을 받는다(W8, M11).
- **observer**: 추가에 실패하면 지연 재시도한다(M7).
- **직접 호출 금지**: 모듈 코드에서 `AXUIElement*`, `AXObserver*`를 직접 부르는 것은 lint로 막는다.

### 6.2 XPCClient<Proxy>

모니터·디스플레이 워커, 시스템 헬퍼, supervisor 연결에 공통으로 쓴다.

- **연결 관리**: invalidation 핸들러는 자기 연결일 때만 연결을 비운다(A5, D9). interruption이면 연결을 유지하고 다음 호출에서 1회 재시도한다.
- **호출 타임아웃**: 기본 3초다. `OnceContinuation`을 써서 응답과 오류 핸들러 중 먼저 온 쪽만 continuation을 재개한다. D9의 이중 resume trap 위험이 사라진다.
- **동시 실행 제한**: 같은 종류의 호출은 동시에 1개만 돈다. A4의 샘플 누적과 D5의 DDC 열거 폭주를 막는다.
- **실패 처리**: 연속 실패하면 백오프하고, health를 degraded로 바꾸고, 폴백 경로로 가라는 신호를 낸다.

### 6.3 RunningApps

- `RunningApps.byPID()`는 pid > 0인 앱만 담는다. 중복이면 첫 항목을 쓴다(A0, W1).
- `Dictionary(uniqueKeysWithValues:)`는 코드베이스 전체에서 금지한다.

### 6.4 KeyboardLayoutCache

- 메인 스레드에서 현재 ASCII 가능 레이아웃의 `UCKeyboardLayout` 데이터를 복사해 둔다. `kTISNotifySelectedKeyboardInputSourceChanged`를 받으면 갱신한다.
- 탭 스레드는 복사본으로 `UCKeyTranslate`만 호출한다(W2, D1).
- 참고로 27.3에서 앱 컨텍스트로 TIS를 백그라운드 스레드에서 200회 호출해도 죽지 않았다 [로컬]. 크래시 원인은 아니다. 다만 스레드 안전이 문서화되지 않은 API라서 정리한다.

### 6.5 안전한 숫자 변환

- `Int(clamping:in:nanDefault:)` 같은 헬퍼를 둔다.
- 설정에서 온 Double을 `Int()`로 바로 바꾸지 않는다(W6, A6, M13, K11).

## 7. 설정과 저장소

- **위치 분리**
  - 사용자 설정 `config.json`은 지금처럼 기본 폴더나 사용자가 지정한 폴더에 둔다.
  - 런타임 상태(원장, 저널, 진단, 정책)는 항상 로컬 `~/Library/Application Support/Rig/runtime/`에 둔다(K12). 동기화 폴더에 크래시 카운터가 섞이지 않게 하기 위해서다.
- **타입 있는 설정**
  - 모듈 설정은 구조체로 두고, 디코드한 다음 `sanitized()`로 모든 숫자를 범위 안으로 자른다.
  - 실패는 필드 단위로 흡수한다. 없는 키나 잘못된 값은 기본값이 된다.
  - `JSONValue.intValue`는 `Int(exactly:)` 기반으로 바꿔 nil을 돌려준다(K11).
- **손상된 설정**: 최상위 JSON이 깨졌으면 `config.corrupt-<시각>.json`으로 보존한다. 기본값으로 시작하고 배너를 띄운다. 원본은 덮어쓰지 않는다(K9).
- **IO**: 별도 actor에서 한다. 원자적 쓰기, 150ms 디바운스, 종료 시 flush(K12).
- **클립보드 히스토리**: 같은 패턴을 쓴다(C5).
  - 저장소 actor, 압축 JSON
  - 쓰기 실패는 health와 로그에 남긴다
  - 디코드에 실패하면 `.bak`으로 보존하고 시작한다

## 8. 파괴적 동작 정책

> 긍정 증거가 있을 때만 파괴한다. 불확실하면 아무것도 하지 않는다.

- **마지막 창 닫으면 앱 종료**: 세 조건이 모두 맞을 때만 종료한다(M1).
  1. AX 조회가 성공했다.
  2. 표준 창이 0개다.
  3. `CGWindowListCopyWindowInfo(.optionAll)`로 봐도 다른 Space나 전체 화면에 그 pid의 일반 창이 없다.
- **언인스톨러 매칭**(M4, M6)
  - 정확한 이름 규칙만 자동으로 체크한다: `<id>`, `<id>.plist`, `<id>.savedState`, `<id>.binarycookies`, 그룹 컨테이너 `<team>.<id>`.
  - 접두사 매칭은 "추정"으로 표시하고 기본으로 체크하지 않는다.
  - 설치된 다른 앱의 번들 ID와 겹치면 제외한다. `NSWorkspace.urlsForApplications(withBundleIdentifier:)`로 확인한다.
- **Smart Delete**(M5)
  - 같은 번들 ID의 다른 설치본이 있으면 제안하지 않는다.
  - 패널은 키 포커스를 가져가지 않는다.
  - 파괴 버튼은 기본 버튼이 아니다.
- **Finder 키 리맵**(⏎→⌘O, ⌫→⌘⌫): 편집 상태를 모르면 원래 키를 통과시킨다(M8).
- **휴지통 비우기와 디스크 꺼내기**(M2, M3)
  - 작업 큐에서 실행한다.
  - 휴지통을 읽지 못하면 "비었음"이 아니라 오류로 보고한다.
  - 꺼내기는 `volumeIsEjectable`이나 `volumeIsRemovable`인 볼륨만 대상으로 한다. 디스크 이미지와 네트워크 볼륨은 빼고, 비동기 API를 쓴다.
- **붙여넣기**: ⌘V를 보내기 전에 대상 앱이 최전면인지 확인한다(C10).

## 9. 자원 예산

| 대상 | 상한 | 넘었을 때 |
|---|---|---|
| 클립보드 텍스트 항목 | 1 MiB | 기록하지 않고 로그를 남김 |
| 클립보드 이미지 | 40 MP 또는 50 MiB | 기록하지 않음 |
| 클립보드 이미지 저장 총량 (고정 항목 포함) | 1 GiB | 오래된 비고정 항목부터 제거. 고정 항목만으로 넘으면 설정 화면에 경고 |
| GIF 녹화 | 60초 | 자동 정지하고 안내 (S3) |
| Quick Access 임시 PNG | 닫을 때 삭제 | 모듈 시작 시에도 청소 (S5) |
| MRU와 창별 맵 | 존재하는 창 기준 | 주기적으로 정리 (W7) |
| 오디오 탭 생성 실패 | 앱별 백오프 3s → … → 5분 | 재시도 폭주 없음 (A1) |
| 이미지 인코딩, PNG 변환 | 메인 금지 | 작업 큐에서 실행 (C3, S4) |

## 10. 관측성과 릴리스

### 10.1 로그

- `rt.log`는 `Logger(subsystem: "ai.minocorp.rig", category: <moduleID>)`다.
- 상태 전이, 복구, OSStatus 오류를 남긴다.
- 클립보드 내용이나 창 제목 같은 사용자 데이터는 `.private`로 남긴다.

### 10.2 진단 폴더와 내보내기

- `runtime/diagnostics/`에 원장, 복사한 `.ips`, 행 이벤트, 탭 리셋과 핸들러 정지 기록을 둔다.
- 설정 > 정보 > "진단 내보내기"는 다음을 zip으로 묶는다. 사용자가 이슈에 첨부할 수 있다.
  - 위 진단 파일
  - 현재 프로세스 로그(`OSLogStore(scope: .currentProcessIdentifier)`)
  - 모듈 상태

### 10.3 메인 스레드 감시

- 백그라운드 스레드가 0.5초마다 메인 스레드에 ping을 보낸다.
- 2초 넘게 응답이 없으면 `ActivityTracker`의 현재 콜백(모듈, label)과 함께 행 이벤트를 기록한다.
- 같은 모듈에서 반복되면 그 모듈의 health를 degraded로 바꾼다.

### 10.4 릴리스 파이프라인

- **dSYM 보관**(X1)
  - `DEBUG_INFORMATION_FORMAT=dwarf-with-dsym`를 명시한다.
  - `dist/Rig.xcarchive/dSYMs`를 `Rig-<ver>-dSYMs.zip`으로 GitHub 릴리스에 올린다.
  - dry-run에서는 workflow artifact로 올린다.
- **귀속 맵 검사**: `CrashAttribution.json` 생성을 Release 빌드 단계에 넣는다. 릴리스 전 검사에 "번들 안 맵의 UUID가 실행 파일 UUID와 같다"를 추가한다.
- **심볼화 도구**: `scripts/symbolicate <ips>`는 릴리스에서 dSYM을 받아 `atos`로 심볼화하는 개발자용 스크립트다.
- **Action 고정**: 새로 쓰는 Action은 조직 규칙대로 전체 커밋 SHA와 `# <version>`으로 고정한다.

## 11. 가드레일

### 11.1 lint

- `scripts/lint-reliability.sh`, `mise run lint`로 실행하고 CI에서 필수로 돌린다.
- rg 기반이다. 예외는 해당 줄에 `// rig-allow: <규칙> <이유>`를 단다.
- **전체 금지**
  - `uniqueKeysWithValues`, `try!`, `.first!`, `.last!`
  - `as!`: `CFGetTypeID` 확인 바로 뒤에서만 허용
  - `fatalError(`: `init(coder:)`만 허용
  - `assumeIsolated`: 이유를 달아야 허용
- **모듈 코드 금지** (`Sources/Modules/**`): 아래는 모두 runtime API를 거쳐야 한다.
  - `Timer.scheduledTimer`, `addObserver(`, `DispatchQueue.global`, `Task.detached`
  - `NSXPCConnection(`, `AXUIElement`·`AXObserver` 직접 호출, `CGEvent.tapCreate`
  - `Process(`, `hidutil`, `pmset`
  - `runningApplications`, `UserDefaults.standard`
- 핸들러 규칙은 정적 검사로 다 잡을 수 없다. Debug 빌드에서 탭 핸들러 안의 AXClient·XPCClient 호출을 assert로 막아 보완한다.
- `-Ounchecked`로 trap을 없애지 않는다. 정의되지 않은 동작으로 바뀔 뿐이다.

### 11.2 단위 테스트 (CI)

- **supervisor**
  - `.ips` 파서. 합성 픽스처로 메인 스레드 trap, 백그라운드 큐 trap, ObjC 예외, UUID 불일치를 만든다.
  - 귀속 판정
  - 정책: 격리, 안전 모드, 재실행 중단, 빌드 변경 시 해제
- **ModuleRuntime**
  - 세대가 닫힌 뒤 콜백 무효
  - start가 throw하면 자원 회수
  - 타임아웃과 coalesce
- **InputRouter 상태 기계**
  - 비활성화 이벤트 시퀀스 → 재생성, 백오프, 리셋 알림
  - 핸들러 예산
- **효과 저널**: reconcile 판정표, hidutil 병합
- **XPCClient**: 가짜 연결 프로토콜로 이중 응답, 타임아웃, invalidation 순서 경합을 시험한다.
- **순수 로직**
  - `RunningApps` 중복 처리
  - 설정 `sanitized()`
  - 언인스톨러 매처(형제 번들 ID)
  - 창 0개 판정
  - 오디오 프로세스 중복 제거(A2)

### 11.3 Crash Lab

- Debug 빌드 전용 숨김 패널이다.
- §14의 E2E 시나리오를 버튼으로 일으킨다.

## 12. 모듈별 변경

### 12.0 공통

- **타깃 분리**: `Modules` 타깃을 모듈별 타깃 12개와 `ModuleRegistry`로 나눈다.
  - `Modules` 제품은 묶음으로 유지하므로 앱 쪽 연결은 그대로다.
  - 모듈끼리 참조하는 것은 이름이 같은 `ActionID` 두 개뿐이라 분리 비용이 작다 [로컬].
- **이식**: 각 모듈을 runtime API로 옮기면서 아래 추적표의 해당 항목을 함께 해결한다.

### 12.1 추적표

모든 발견이 어디서 해결되는지 적는다. 구현이 끝나면 이 표의 모든 행이 닫혀야 한다.

| ID | 발견 | 해결 |
|---|---|---|
| A0 | AudioControl:1263 pid -1 중복 키 trap (크래시 11건) | §6.3 |
| W1 | WindowSwitcher:401 같은 패턴, Option+Tab마다 실행 | §6.3 |
| W2 | TIS를 탭 스레드에서 호출 (27.3에서 크래시 재현 안 됨) | §6.4 |
| W3 | 스위처 `isActive` 고착으로 전역 키 입력을 삼킴 | §4 리셋 알림, keyDown 때 수정키 재확인 |
| W4 | WindowManager AX 자식 요소에 타임아웃 없음 | §6.1 |
| W5 | Option+Tab마다 모든 프로세스 아이콘을 메인에서 조회 | 스냅샷 앱만, 캐시 |
| W6 | `Int(config.gap)` trap | §6.5, §7 |
| W7 | MRU, `restoreFrames`가 끝없이 커짐 | §9 |
| W8 | 창 수집에 전체 마감 시간 없음 | §6.1 |
| C1 | Hyperkey가 재부팅 후 동작 안 함 (UserDefaults 캐시) | §5.2 |
| C2 | 클립보드 읽기가 nil이면 조용히 무시 | 실패 카운터를 health로. 27.3 VM에서는 권한 요청 없이 기록됨(research V37) |
| C3 | 클립보드 크기 무제한, 메인에서 PNG·JSON 인코딩 | §9, §7 |
| C4 | 크래시 후 Caps Lock 매핑 잔류, 다른 매핑까지 덮어씀, 순서 경합 | §5 |
| C5 | 히스토리 쓰기 실패 무시, 디코드 실패 시 덮어씀 | §7 |
| C6 | Hyper 상태 고착 | §4 |
| C7 | KeepAwake가 assertion 없이 "켜짐" 표시, clamshell 경합, 크래시 후 `disablesleep` 잔류 | assertion 성공 후에만 켜짐, 효과 직렬화, §5.3 |
| C8 | 폴링 타이머가 default 모드, 깨어남을 놓치면 정지 | §3.2 `rt.every` |
| C9 | 선형 포인터 설정을 설정 로드 때마다 덮어씀 | §5.2 |
| C10 | 붙여넣기 대상 앱을 확인하지 않음 | §8 |
| A1 | HAL 작업이 메인에서 돌고, 실패하면 3초마다 재시도 | §3.2 작업 큐, §9 백오프 |
| A2 | 같은 번들 ID 프로세스 중 엉뚱한 쪽을 탭 | 프로세스 단위 중복 제거, 재생 중인 쪽 우선 |
| A3 | 모든 탭 실패를 권한 문제로 표시, 무음 휴리스틱으로 앱 음소거 | 권한 관련 OSStatus만 blocked로, 무음만으로 판정 안 함 |
| A4 | 모니터 XPC 요청 누적, 워커가 멈춰도 폴백 안 함 | §6.2 |
| A5 | invalidation 핸들러가 새 연결을 지움 | §6.2 |
| A6 | 설정 화면 `Int(Double)` trap | §6.5 |
| A7 | 사용자 지표 파일 감시: 메인에서 읽기, 재무장 없음 | §3.2 `rt.watch` |
| A8 | 기타: ForEach id 중복, 타이머 재생성, `appProfiles` 정리, 프로세스 1024 상한 | 모듈 이식 때 함께 |
| D1 | W2와 같음 | §6.4 |
| D2 | C7과 같음 | §5.3 |
| D3 | 소프트웨어 감마 고착 | DDC 성공 시나 폴백을 끌 때 감마 복원 |
| D4 | XPC 갱신 한 번 실패로 모든 모니터의 DDC가 꺼짐 | 마지막 정상값 유지, 1–2초 간격 재시도 |
| D5 | 워커 호출에 타임아웃과 합치기 없음 | §6.2, 화면 변경 디바운스 500ms |
| D6 | 헬퍼가 PID로 클라이언트 검증 | §5.3 |
| D7 | 비공개 `CGVirtualDisplay` KVC 예외 | ObjC `@try` 래퍼, 실패 시 핸들 반환 안 함 |
| D8 | `nextDrawable`이 메인을 막음 | 값 변화 없으면 렌더 생략 |
| D9 | 헬퍼 연결 처리, 이중 resume 가능성 | §6.2 |
| D10 | 워커 `UInt16` overflow | 범위 고정 |
| D11 | IO 반복자 누수, N번째 프록시 인덱스 불안정, 메뉴 막대 assertion 무효화 미처리 | 누수 수정, 디스플레이 식별을 위치·시리얼 기반으로, assertion 재무장 |
| S1 | 실패한 AVAssetWriter에 finish 호출 → ObjC 예외 | status 확인 후 `cancelWriting` |
| S2 | 녹화 이중 시작 | `isStarting` |
| S3 | GIF 메모리 무제한 | §9 |
| S4 | 큰 이미지 인코딩을 메인에서 | §9 |
| S5 | 임시 PNG 미삭제 | §9 |
| S6 | 시작 실패 시 writer와 파일 잔류 | catch에서 cancel하고 파일 삭제 |
| S7 | 커서 push/pop 불균형 | 패널을 만든 뒤 push |
| S8 | 스크롤 캡처의 늦은 정리가 새 세션을 지움 | 세대 토큰 |
| S9 | 스크롤 캡처에 타임아웃 없음 | 타임아웃, 강제 취소 |
| M1 | 마지막 창 종료가 AX 실패 시 앱을 종료 | §8, §6.1 |
| M2 | 휴지통 비우기를 메인에서, 실패를 "비었음"으로 보고 | §8 |
| M3 | 꺼내기를 메인에서, 대상이 과다 | §8 |
| M4 | 언인스톨러 접두사 매칭 | §8 |
| M5 | Smart Delete 오발동, 기본 체크, 기본 버튼 | §8 |
| M6 | 고아 항목 검사가 얕은 스캔 | §8 |
| M7 | AX observer를 메인에서, 타임아웃 없음, 실패 무시 | §6.1 |
| M8 | Finder 리맵이 AX 타임아웃 때 오동작 | §8, §4 |
| M9 | 휴지통 감시 재무장 없음 | §3.2 `rt.watch` |
| M10 | Space가 바뀔 때마다 배경화면 디코드 | 디코드 캐시, Space observer 제거 |
| M11 | 접을 때마다 전체 AX 스캔 | 캐시, §6.1 마감 |
| M12 | 다른 상태 항목을 누름 | 제목이 맞지 않으면 nil |
| M13 | `Int(Double)` trap(814), CaptureActivityMonitor HAL 메인 호출, 이중 start, 표시 assertion, `unsafeDowncast` | §6.5, §3.2, §3.3, D11 |
| K1 | 이벤트 탭 영구 정지 | §4 |
| K2 | 권한 회수 때 핸들러 소실 | §4 |
| K3 | 서킷브레이커 설계 결함 | §2.4 |
| K4 | 크래시 후 재실행 없음 | §2 |
| K5 | W2와 같음 | §6.4 |
| K6 | 단축키 녹음 중 정지가 풀리지 않음 | §3.3 |
| K7 | start가 throw하면 자원 누수, 재시도 없음 | §3.3 |
| K8 | start나 stop이 멈추면 전체가 멈춤 | §3.3 |
| K9 | 설정 디코드 실패 시 원본을 덮어씀 | §7 |
| K10 | 설정 폴더 변경이나 외부 편집이 모듈 켜기·끄기에 반영 안 됨 | §3.3 |
| K11 | `JSONValue.intValue` trap | §7 |
| K12 | 설정·센티넬 IO를 메인에서, 동기화 폴더에 섞임 | §7 |
| K13 | HUD 페이드 경합, 설정 폴링, 로그인 항목 오류 무시, 재실행 실패에도 종료, Carbon 등록 실패 무음 | §4, §2.1, 나머지는 이식 때 함께 |
| X1 | 릴리스가 dSYM을 버림 (`release.yml:73`) | §10.4 |
| X2 | 로그가 사실상 없음 | §10.1 |

## 13. 마이그레이션 (기존 사용자)

- **로그인 시 실행**: 첫 실행 때 supervisor agent를 먼저 등록하고, agent가 enabled가 된 뒤에만 `SMAppService.mainApp`을 unregister한다. 정책 파일의 `launchAtLogin`은 true로 둔다.
  - agent가 꺼져 있으면(사용자가 끔, 승인 필요, 등록 실패) "로그인 시 열기"는 `SMAppService.mainApp` 항목으로 대신한다. 부팅 때와 자동 복구 상태가 바뀔 때마다 맞춘다. 사용자가 시스템 설정에서 끈 항목(`requiresApproval`)은 건드리지 않는다.
  - "로그인 시 열기" 토글은 자동 복구를 켜지 않는다. 두 설정은 따로 움직인다.
- **백그라운드 항목 알림**: 새 백그라운드 항목 알림이 한 번 뜬다. 릴리스 노트에 적는다.
- **센티넬 정리**: `sentinels/`를 삭제하고 `CircuitBreaker`를 제거한다.
- **Hyperkey**: UserDefaults 키 `rig.input.hyperkeyHIDActive`를 삭제한다. 현재 hidutil 매핑에 Rig의 Caps→F18 쌍이 정확히 있으면 InputControl 소유로 저널에 넣은 뒤 일반 reconcile을 한다.
- **`pmset disablesleep`**: 이전 버전이 남겼을 수 있다.
  - 조건: 헬퍼 상태 파일이 없고, `SleepDisabled=1`이고, KeepAwake 클램쉘이 꺼져 있다.
  - 이때 설정 화면에서 한 번 "되돌릴까요?"를 제안한다.
  - Rig가 켠 것인지 확신할 수 없으므로 자동으로 되돌리지 않는다.
- **포인터 설정**: 저장된 원래 scaling 키가 있으면 저널로 옮긴다.
- **설정 스키마**: 사용자 설정 필드는 바뀌지 않는다. 런타임 파일만 새 경로로 간다.
- **배포**: cask와 appcast는 바뀌지 않는다. 최소 OS 26.0, arm64 전용을 유지한다. `SMAppService.agent`는 macOS 13부터 있으므로 문제없다.

## 14. 구현 순서와 완료 기준

### 의존 순서

| 단계 | 내용 | 비고 |
|---|---|---|
| 1 | CoreKit 기반: §6 클라이언트, §6.5, Logger, ActivityTracker, OnceContinuation, lint 스크립트(경고 모드), 단위 테스트 | |
| 2 | ModuleRuntime, 새 `UtilityModule`, ModuleHost, §7 설정과 저장소 | |
| 3 | InputRouter | 2와 병렬 가능 |
| 4 | SystemEffects, 헬퍼 변경 | 2 이후 |
| 5 | RigSupervisor 타깃, plist, 원장·정책·파서, 귀속 맵 빌드 단계, 앱 hello/goodbye, UI(배너·진단), 마이그레이션 | 1, 4 이후 |
| 6 | Modules 타깃 분리, 모듈 12개 이식 | 모듈별 병렬 가능. 추적표 항목 포함 |
| 7 | 릴리스 파이프라인, lint를 오류 모드로 전환, CI Release 빌드 | |
| 8 | Crash Lab, 아래 E2E | 26.x는 Tart VM, 27.3은 로컬과 VM |

### E2E 합격 기준

| # | 시나리오 | 합격 기준 |
|---|---|---|
| 1 | AudioControl 타이머 콜백에서 trap | 5초 안에 재실행됨. 원장에 `audioControl`, high로 귀속. 24시간 안에 한 번 더 일어나면 재실행 후 AudioControl만 격리되고 나머지 모듈은 동작. 배너 표시 |
| 2 | 모듈 작업 큐에서 trap | 큐 라벨이나 스택으로 그 모듈에 귀속 |
| 3 | 모듈 콜백에서 ObjC 예외 | `lastExceptionBacktrace`로 귀속 |
| 4 | 귀속되지 않는 크래시 10분에 3회 | 다음 실행이 안전 모드 |
| 5 | 10분에 6회 크래시 | 5회째 뒤로 재실행 중단 |
| 6 | 메뉴에서 Quit, Sparkle 업데이트 | 재실행 없음. 업데이트 후 인스턴스는 하나 |
| 7 | `kill -9` | 재실행 없음. 영구 효과는 되돌려짐 |
| 8 | Hyperkey를 켠 상태에서 trap | 재실행 전에 hidutil 매핑에서 Rig 쌍이 빠짐. 재실행 후 다시 적용됨. 사용자의 다른 매핑은 그대로 |
| 9 | 클램쉘 KeepAwake를 켠 상태에서 trap | 2초 안에 `pmset -g`에서 `SleepDisabled`가 0 |
| 10 | 탭 핸들러가 2초씩 멈춤 | 그 핸들러만 정지되고 레인은 복구됨. 다른 모듈의 키 기능은 계속 동작. 영구 정지 없음 |
| 11 | 모듈 콜백에서 메인 5초 행 | 행 이벤트가 그 모듈로 귀속돼 기록됨 |
| 12 | 손쉬운 사용 권한 회수 후 재부여 | 앱 재시작 없이 모든 레인과 핸들러 복구 (VM에서 확인) |
| 13 | `config.json` 손상 | 백업 파일 생성, 배너 표시, 원본은 덮어쓰지 않음 |
| 14 | 디스플레이 워커가 응답 안 함 (Debug 훅) | 3초 타임아웃, 호출 누적 없음, 폴백 |

## 15. 결정과 대안

1. **모듈을 프로세스로 분리하지 않는다. crash-only로 간다.**
   - **대안 A: 모듈별 XPC 서비스**
     - 장점: 크래시와 행이 완전히 격리된다.
     - 단점:
       - 모듈 대부분이 HUD, 오버레이, 메뉴 막대 같은 UI를 가지므로 결국 앱에 남는다.
       - 이벤트 탭, AX, 화면 기록 TCC 권한이 XPC 서비스에서 앱 권한으로 인정되는지 27.3에서 확인되지 않았다.
       - 상태 동기화 비용이 크다.
     - 결론: 이미 프로세스로 뺀 DDC와 지표 워커는 유지한다. `rt.blocking` 경계가 나중에 특정 엔진(예: 오디오)만 떼어 낼 이음매 역할을 한다.
   - **대안 B: 앱 자체를 KeepAlive LaunchAgent로 실행**
     - 사용자가 강제 종료해도 다시 뜬다.
     - Finder에서 직접 연 실행은 launchd 관리 밖이다.
     - 귀속과 효과 되돌림이 없다.
2. **귀속은 링크 맵 주소 구간과 큐 라벨로 한다.**
   - mmap breadcrumb: await 경계를 넘으면 틀린다.
   - 심볼을 포함해 배포: 크기가 커지고 역공학에 노출된다.
   - MetricKit: 전달 시점과 Developer ID 배포 경로가 불확실하다. 필요하면 나중에 보조 수단으로 쓴다.
3. **supervisor는 on-demand로 띄운다.**
   - 대안: KeepAlive 상주. Rig를 쓰지 않는 동안에도 상주하게 된다.
4. **영구 효과는 실제 상태를 기준으로 reconcile한다.**
   - 대안: 플래그 캐시. C1의 원인이 바로 이것이다.
5. **이벤트 탭에 영구 정지를 두지 않는다. 정지는 핸들러 단위로 한다.**
   - 대안: 지금처럼 레인 단위 정지. 한 모듈 때문에 키보드 기능 전체가 죽는다.
6. **모듈은 OS 자원을 직접 만들지 않는다.**
   - 대안: 체크리스트와 리뷰. 이번 점검에서 같은 실수가 모듈마다 반복된 것이 반례다.
7. **시스템 알림 권한을 새로 요청하지 않는다.** 배지와 배너로 알린다.

## 16. 먼저 확인할 것 (스파이크)

구현 1단계와 함께, 설계가 기대는 가정부터 확인한다. 2026-12-19 결과를 각 항목 끝에 적었다. VM 이미지는 SIP가 꺼져 있으므로, 서명·실행 규칙은 SIP가 켜진 일반 맥에서 Developer ID 빌드로 한 번 더 확인한다(§14의 E2E).

1. **앱 실행**: LaunchAgent(BundleProgram)로 띄운 도구에서 `NSWorkspace.openApplication`으로 LSUIElement 앱을 실행할 수 있는가. 27.3과 26.x VM에서 확인한다. **통과** [VM 27.2, 26.6].
2. **링크 맵**: Xcode 27과 CI SDK 26.5에서 Release 링크 맵이 만들어지는가. WMO를 켠 상태에서 모듈별 오브젝트 파일로 구간이 나뉘는가. **통과** [로컬, Xcode 27.3]. Xcode는 SwiftPM 타깃마다 `Products/Release/<타깃>.o`를 미리 링크하므로 맵의 오브젝트 단위가 곧 타깃이다. 지금은 `Modules.o` 하나라서 타깃 분리가 전제다. CI의 SDK 26.5에서는 아직 확인하지 않았다.
3. **크래시 리포트 위치와 지연**: ReportCrash가 `.ips`를 쓰는 데 얼마나 걸리는가. 경로는 `~/Library/Logs/DiagnosticReports/Rig-*.ips`이고 나중에 `Retired/`로 옮겨진다 [로컬, 이번 11건은 Retired에 있었음]. **확인**: 보통 0.2–1초, 부팅 후 첫 크래시는 최대 9.7초 [로컬, VM]. 본문 JSON 최상위에 `pid`가 있다.
4. **agent 등록 UX**: `SMAppService.agent` 등록에 사용자 승인이 필요한가. 26과 27에서 백그라운드 항목 알림 문구는 무엇인가. **통과**: 승인 불필요, "App Background Activity" 알림 [VM]. 업데이트로 번들을 통째로 바꾼 뒤에도 on-demand 실행이 됐다.
5. **hidutil 병합**: 사용자 권한으로 매핑을 병합해 설정할 수 있는가. **통과**. 다만 `--get` 출력은 JSON이 아니다(§5.2).
6. **헬퍼 invalidation 지연**: 앱이 크래시하면 헬퍼가 invalidation을 받기까지 얼마나 걸리는가. **확인**: XPC 상대는 크래시 후 1–4ms에 invalidation을 받는다 [VM, supervisor 연결로 측정].
7. **Jetsam 리포트 접근**: supervisor가 `JetsamEvent`(root:_analyticsusers 0660)를 읽을 수 있는 조건은 무엇인가.

## 17. 구현 결과 (2026-12-20)

`feature/reliability-redesign` 브랜치에 구현했다. 2574a3d 이후 커밋 76개, 파일 152개가 바뀌었다. 푸시와 PR은 하지 않았다.

### 검증

- `swift test`: 424개 통과. 결과에 영향을 주던 타이밍 의존 테스트 2개를 고쳤다.
- Debug와 Release `xcodebuild`가 서명 없이 성공한다. Release의 `CrashAttribution.json` UUID가 실행 파일과 같고, 범위가 모듈 12개를 모두 덮는다.
- `scripts/lint-reliability.sh --strict`: 0건. CI에서 오류 모드로 바꿨다.
- 사용자 데이터 호환 [로컬]: 실제 `config.json`과 클립보드 기록 200개를 새 코드로 읽어 손실이 없음을 확인했다. 2.2.0 설정 타입의 필드와 단축키 액션 ID가 모두 그대로 읽힌다.

### E2E (§14)

27.2와 26.6 VM에서 돌렸다. VM은 SIP가 꺼져 있어 TCC 권한은 TCC.db를 고쳐 줬다.

| # | 결과 | 비고 |
|---|---|---|
| 1 | 통과 (시간 제외) | crashLab·high로 귀속, 두 번째에 격리. Debug 빌드는 `.ips`가 7–20초 걸려 5초 기준을 못 맞춘다. strip한 Release는 0.33초 |
| 2, 3 | 통과 | 3은 처음 실패. AppKit이 예외를 잡고 스스로 trap해서 `asiBacktraces`를 읽도록 고쳤다 |
| 4, 5 | 통과 | 원장을 쓸 수 없을 때 재실행 상한이 풀리던 문제 2건을 고쳤다 |
| 6 | 종료만 통과 | Sparkle 업데이트는 릴리스 키가 없어 못 돌렸다. 빌드 교체로 대신 확인 |
| 7, 8 | 통과 | 종료 후 15–113ms 안에 Rig 매핑만 되돌리고 사용자 매핑은 유지 |
| 9 | 안 돌림 | 헬퍼가 Developer ID 서명 클라이언트만 받는다 |
| 10, 11, 12 | 통과 (27.2) | 12는 권한 변경 알림을 직접 보냈다 |
| 13 | 통과 | 처음 실패. 제자리 편집을 못 보던 문제를 고쳤다 |
| 14 | 안 돌림 | 디스플레이 워커용 Debug 훅이 없다 |

### 설계와 달라진 점

- **RecoveryKit 라이브러리**: supervisor가 CoreKit을 링크하지 않도록 효과 저널, 원장, 정책 코드를 분리했다. CoreKit이 다시 내보내므로 공개 API는 같다.
- **ObjC 예외**: `NSApplicationCrashOnExceptions`를 켰다. AppKit이 예외를 삼키고 계속 도는 대신 크래시해서 귀속·복구된다.
- **kill -9**: 기록은 하지만 재실행하지 않고, 5회 상한에도 세지 않는다. 메모리 부족 종료는 재실행하되 격리와 안전 모드에는 세지 않는다.
- **안전 모드**: 새 빌드가 와도 풀리지 않는다. 사용자가 끈다. 격리는 설계대로 빌드 단위다.
- **로그인 시 열기**: agent가 꺼져 있으면 `SMAppService.mainApp`으로 대신한다(§13).
- **단축키**: 설명자 대신 모듈에 둔다(모듈 수정 범위를 줄이려고).
- **M10**: Space 관찰자를 없애지 않고, 배경화면이 다를 때만 바꾸는 가벼운 관찰자로 남겼다. Space마다 배경화면을 쓰는 사용자 때문이다.

### 남은 일

- **CI 컴파일러**: 로컬은 Xcode 27.3(Swift 6.4)뿐이라 CI의 Swift 6.2로는 아직 빌드하지 않았다. 첫 푸시의 CI가 확인한다.
- **실제 기기 확인**: Developer ID 빌드로 E2E 9번과 서명 규칙을 확인한다. DDC 모니터 ID가 잠자기와 재연결 뒤에도 같은지 본다. 오디오 탭의 권한 오류 코드를 확인한다.
- **§10.2 입력 로그**: `diagnostics/input.jsonl`을 아직 쓰지 않는다.
- **권한 회수 감지**: `tccutil reset`처럼 알림 없이 회수되면 앱이 활성화될 때까지 모른다.
- **hidutil 되돌리기**: 모든 키보드 매핑의 합집합을 전역으로 쓴다. 장치별 매핑을 쓰는 사용자는 다른 키보드로 번질 수 있다.
- **로그아웃 중 크래시**: 세션 종료 신호가 없어 약 2초 뒤 다시 열 수 있다.
