# 보안: 보증, 신뢰 경계, 감사 안내

## Security policy

**Supported versions.** Security fixes go into the latest release only.

| Version | Supported |
|---|---|
| 0.9.x | yes |
| < 0.9 | no |

**Reporting a vulnerability.** Do not open a public issue. Use GitHub's
private vulnerability reporting ("Security" tab → "Report a vulnerability"),
with the smallest Ink program that shows the problem, the command you ran,
the target (`c`, `wasm` or `js`) and the platform. A confirmed problem gets a
fix, a regression test and a line in the [changelog](CHANGELOG.md).

The rest of this document (in Korean) lists what Ink guarantees, where each
guarantee is enforced, what has been verified and where a human audit should
start.

이 문서는 Ink가 무엇을 보증하는지, 그 보증이 코드의 어디에서 강제되는지, 지금까지 무엇으로 검증했는지,
그리고 **사람이 하는 보안 감사**를 어디부터 시작하면 되는지를 정리합니다.
지금까지의 검증은 퍼저, 새니타이저, AI 적대적 리뷰 여덟 차례가 전부이며, 사람의 독립 감사는 아직 없습니다.

## 1. 보증

| # | 보증 | 깨지면 |
|---|---|---|
| G1 | **메모리 안전**: 받아들여진 프로그램은 범위 밖 읽기·쓰기, 해제 후 사용, 타입 혼동을 일으키지 않는다 | 임의 코드 실행 |
| G2 | **이펙트**: `uses io/fs/time/env/rand/net/proc/dev/ffi` 을 선언하지 않은 함수(와 그 함수가 호출하는 모든 것, 함수 값 포함)는 그 일을 할 수 없다 예외는 프로그램의 시작점뿐이다: `main` 과 매개변수 없는 `test_...` 함수는 `uses` 를 쓰지 않아도 호출하는 것의 이펙트를 갖는다(0.5.0 이후). 그 밖의 함수는 모두 선언해야 하므로, `uses` 가 없는 서명은 여전히 "바깥을 건드리지 않음"을 뜻한다. 다른 코드가 호출하거나 값으로 넘기는 `test_...` 함수는, 그 사용이 정의보다 앞에 있으면 선언을 요구받고 뒤에 있으면 이미 추론된 전체 목록이 호출자에게 적용된다(어느 쪽이든 호출자는 완전한 목록을 본다). | 순수해 보이는 의존 코드가 파일·네트워크에 접근 |
| G3 | **런타임 오류는 깨끗한 트랩**: 오버플로, 0 나누기, 범위 밖 인덱스, 잘못된 unwrap, 깊은 재귀는 정의된 오류로 멈춘다(네이티브: 종료 코드 3) | 정의되지 않은 동작 |
| G4 | **파일 샌드박스**(네이티브): 파일 접근은 현재 디렉터리 아래의 일반 파일로 제한된다(링크로 밖을 가리키는 파일, 하드 링크가 둘 이상인 파일은 거부) | 임의 파일 읽기·쓰기 |
| G5 | **허용 목록**(네이티브, **0.4.0부터 선택 사항**): 환경 변수 `INK_ALLOW_NET`·`INK_ALLOW_LISTEN`·`INK_ALLOW_PROC`·`INK_ALLOW_DEV`·`INK_ALLOW_FFI` 를 **주었을 때만** 그 목록으로 제한된다(빈 값 = 전부 거부). 변수가 없으면 네트워크·프로그램 실행·장치·C 함수 호출이 제한 없이 허용된다. 신뢰하지 않는 Ink 프로그램을 돌릴 때는 반드시 이 변수들을 지정해야 한다(`uses ffi` 는 메모리 안전 보장 밖이기도 하다) | 데이터 유출, 내부망 접근, 의도하지 않은 서비스 노출 |
| G6 | **호스트 권한**(WebAssembly): 모듈은 실행하는 쪽이 허락한 권한만 쓰고, 모든 호스트 호출이 권한과 포인터 범위를 다시 검사한다 | 권한 상승 |
| G7 | **컴파일러 강건성**: 어떤 입력도 컴파일러를 죽이거나 멈추게 하지 못한다(진단을 낸다) | 빌드 서비스·편집기 서비스 거부 |
| G8 | **백엔드 일치**: C·WebAssembly·JavaScript 백엔드는 같은 출력과 같은 트랩을 낸다 | 한 환경에서만 드러나는 결함 |

## 2. 신뢰 경계

```text
 소스 코드(신뢰하지 않음) ──▶ 컴파일러(검사기) ──▶ 생성 코드 ──▶ 런타임 / 호스트 ──▶ 운영체제
                                 ▲ G1 G2 G7              ▲ G1 G3        ▲ G4 G5 G6
```

- **WebAssembly 대상**: 생성된 모듈은 실행 엔진의 검증기가 다시 타입 검사하므로, 컴파일러에 버그가 있어도 G1은
  엔진이 지킵니다. 호스트(`playground/host.js`)는 모듈이 손으로 만든 것이라고 가정하고 모든 포인터를 검사합니다.
- **네이티브(C) 대상**: 재검증하는 층이 없습니다. G1은 **컴파일러의 검사기 + 생성 코드의 검사 + C 런타임**이
  모두 옳아야 성립합니다. 감사의 가장 중요한 범위입니다.
- **JavaScript 대상**: JavaScript 엔진의 메모리 안전성에 기댑니다. 이펙트는 호스트가 검사합니다.

## 3. 보증을 강제하는 코드

| 보증 | 위치 |
|---|---|
| G1 타입 | `compiler/check_body.ink` (식·문장 검사), `compiler/types.ink` (`assignable`, `same`), `compiler/checker.ink` (제네릭 인스턴스화) |
| G1 내장 타입 비공개 | `check_body.ink` 의 구조체 생성·필드 접근 검사(프렐류드 구조체 `Map`, `NetConn`), `__` 이름 금지 |
| G1/G3 네이티브 | `runtime/ink_runtime.c`: `ink_alloc`, `ink_gc`, `ink_mark` (GC), `INK_BOUNDS`, `ink_sidx`, `ink_add/sub/mul/div/...` (검사 연산), `INK_ENTER`, `INK_ENTER_BIG` (스택), `ink_repeat`, `ink_str_new` (크기 상한) |
| G1/G3 최적화 | `compiler/cgen.ink` 의 루프 버저닝(`gen_for_loop`, 검사를 없애는 유일한 곳), `compiler/wgen.ink` 의 범위 분석(`rng`, `hoist_invariants`) |
| G2 | `check_body.ink` 의 `need_effect`, `checker.ink` 의 `check_effects`, 함수 타입의 이펙트 비교(`types.ink`) |
| G4 | `runtime/ink_runtime.c` 의 "file sandbox" 블록, `ink_path_open`; 네이티브 백엔드(`--target=native`)는 `lib/native.ink` 의 `__nat_path_open`, `__nat_walk_parent`, `__nat_win_checked` (같은 규칙을 Ink로 구현, `NATIVE=1 tests/sandbox.sh`) |
| G5 | `runtime/ink_runtime.c` 의 "network"·"listening sockets" 블록(`ink_net_allowed_in`, `ink_net_local`, `ink_net_connect`, `ink_net_listen`) |
| G6 | `playground/host.js` (`instantiate`, `capabilitiesOf`, `inMem`) |
| G7 | 파서·검사기의 중첩 한도 256(E0101), 제네릭 크기 한도 |

## 4. 지금까지의 검증

- 테스트: `tests/run.sh` (세 백엔드, 트랩, 진단), `npm test` (JavaScript 기준 구현)
- 차분 퍼저: `tests/fuzz.js` (BigInt 기준 해석기와 산술 비교), `tests/robust.js` (변이 프로그램을 두 컴파일러로 비교),
  `tests/loopfuzz.js` (루프 버저닝 vs 기준 구현), `tests/lspfuzz.js` (언어 서버에 깨진 입력)
- 새니타이저: Linux GCC 11에서 ASan + UBSan으로 컴파일러 자신과 테스트 프로그램 전체, 네트워크 테스트
  (2026-12-03, 0.6.0: GCC 12에서 언어·도구·네트워크·FFI 테스트와 컴파일러의 자체 컴파일을 다시 실행, 보고 없음. `tests/sanitize.sh`)
- AI 적대적 리뷰 8회: 결과와 수정은 README의 "안전성 검증" 절과 `tests/*/review*.ink` 회귀 테스트
- 0.5.0 기능에 대한 AI 적대적 검증 3회(2026-12): 확인된 결함 14 + 14 + 5건, 모두 수정(PR #125~#131). G2(효과)의 구멍 1건과
  G4(파일 샌드박스)의 구멍 4건(Windows 정션을 통한 목록, Linux 심볼릭 링크를 통한 목록, Linux·Windows의 "검사 뒤 경로를 다시
  찾는" 경쟁 조건)이 포함되었다. 회귀 테스트: `tests/errors/effects_generic_test.ink`, `tests/proc.sh` 의 링크·이름 바꾸기 검사 등

## 5. 알려진 한계

- 네이티브 대상의 G1은 C 런타임과 생성 코드의 정확성에 달려 있습니다(재검증 층 없음).
- 파일 경로는 적힌 표기 그대로 구분합니다(같은 파일을 다른 표기로 가져오면 두 번 읽힐 수 있음).
- 파일 샌드박스는 하드 링크가 둘 이상인 파일을 거부합니다(경로로는 구별할 수 없어서). 그런 파일을 정당하게 쓰려면 복사본을 쓰십시오.
  Windows에서는 루트 안을 가리키는 정션을 따라갈 수 있고, POSIX에서는 루트 안을 가리키더라도 심볼릭 링크를 따라가지 않습니다.
- 샌드박스에서 쓰기를 시도하다 거부되는 경우(경쟁 중), 루트 밖에 빈 파일이 잠깐 생겼다가 바로 지워질 수 있습니다(Windows).
  Node 실행기(`bin/ink.js --dir`)에서는 같은 경쟁에서 빈 파일이 루트 밖에 남을 수 있습니다(데이터는 쓰이지 않음; Node에는 열린
  핸들로 파일을 지우는 방법이 없음). Node 실행기는 루트 안을 가리키는 링크도 따라가지 않습니다.
- Windows의 `rename_file` 은 검사한 파일의 핸들로 이름을 바꾸고, 바꾼 뒤 실제 위치가 루트 밖이면 되돌리고 실패합니다.
  다만 대상 경로의 디렉터리가 검사와 이름 바꾸기 사이에 루트 밖을 가리키는 정션으로 바뀌는 경쟁에서는, 되돌리기 전에 바깥의
  같은 이름 파일이 교체되어 사라질 수 있습니다(코드 검토로 확인, 재현되지 않음). "한 번에 교체" 동작을 유지하려고 남겨 둔
  한계입니다. Linux는 디렉터리 기술자 기준으로 바꾸므로 해당하지 않습니다.
- DNS 조회에는 시간 제한이 없습니다. TLS는 없습니다.
- 지역 변수가 수만 개인 함수는 재귀가 얕아도 스택 트랩이 날 수 있습니다.
- MSVC로는 빌드해 보지 않았습니다(검증한 C 컴파일러: clang(zig cc), GCC 11).
- 실행 검증: Windows x86_64, Linux x86_64(GCC), Linux ARM64·RISC-V 64·s390x(빅엔디언, 에뮬레이션, `tests/cross.sh`).
  macOS와 FreeBSD는 교차 빌드만 확인했고 실행하지 못했습니다.
- 서버 소켓은 Windows(`SO_EXCLUSIVEADDRUSE`)와 Linux에서 다른 프로세스의 포트 가로채기가 되지 않음을 확인했습니다.
  macOS·BSD 계열에서는 `SO_REUSEADDR` 의 동작 차이 때문에 `0.0.0.0` 으로 연 포트의 특정 주소(예: 127.0.0.1)를 같은 사용자의
  다른 프로세스가 가로챌 가능성이 있으나 확인하지 못했습니다(검증 환경 없음). 그 플랫폼에서는 구체적인 주소로 여는 것을 권합니다.
- 핸들 세대 번호는 48비트입니다(2^48번 재사용해야 한 바퀴 돎).

## 6. 감사 점검 목록 (우선순위 순)

1. **C 런타임의 GC와 루트 관리**: 모든 참조가 그림자 스택(`r[]`)에 있는지, 할당 중 GC가 일어나도 살아 있는 값을
   잃지 않는지(`-DINK_GC_STRESS` 로 매 할당마다 GC 실행, `-DINK_SMALL_MAX=0` 으로 풀을 꺼서 ASan이 해제 후 사용을 잡게 함).
   AI 리뷰 1회(열한 번째)에서 64비트 대상의 빠진 루트·GC 버그는 나오지 않았고, 32비트에서 크기 계산이 넘치던 것을 고쳤습니다.
2. **루프 버저닝**: 검사를 없애는 조건(`lv_*` 함수)이 충분한지. 근거가 되는 검사기 규칙은 `cgen.ink` 주석에 적혀 있습니다.
3. **검사기의 타입 건전성**: 제네릭, 함수 값의 이펙트, 모듈 한정 이름, 메서드 호출 재작성(`call_expr`)에서 타입 혼동이 없는지.
   AI 리뷰 1회(열두 번째, 무작위 프로그램 약 45,000개)에서 타입 혼동은 나오지 않았습니다. 함수 이펙트의 하위 타입 관계는 최상위와
   `some(f)`, `ok(f)`, `[f; n]`, 배열 리터럴 안에서 적용되고, 그 밖의 중첩된 위치(예: 이미 만들어진 `[fn()]` 값을 `[fn() uses io]` 로)에서는
   정확히 같은 이펙트를 요구합니다(배열은 변경 가능하므로 공변이면 위험).
4. **파일 샌드박스**: 심볼릭 링크·정션·장치 이름·경쟁 조건(TOCTOU).
   AI 리뷰 1회(열세 번째)에서 정션 대상을 바꿔치기하는 경쟁 조건으로 루트 밖을 읽고 쓰는 것과, 하드 링크로 밖의 파일을 읽고 덮어쓰는 것을
   찾아 고쳤습니다. 이제 검사는 실제로 연 파일 자체에 대해 합니다(Windows: 연 핸들의 실제 경로·속성·링크 수, POSIX: 루트부터
   구성 요소마다 링크를 따라가지 않고 `openat`). 같은 공격 도구로 정션을 약 130만 번 바꾸는 동안 밖의 파일을 한 번도 읽지 못했습니다.
5. **네트워크**: 허용 목록 파서, 주소 분류, 논블로킹 송수신의 경계 조건, 핸들 세대 번호.
6. **WebAssembly 호스트**: 포인터·길이 검사, 권한 검사가 모든 호스트 함수에 있는지.
   AI 리뷰 1회(열네 번째)에서 호스트(`playground/host.js`)의 권한·포인터 검사는 손으로 만든 모듈에도 버텼고, Node 실행기(`bin/ink.js`)의
   `--dir` 어댑터에서 하드 링크·경쟁 조건 탈출, `--allow` 오타가 모든 권한을 주던 것, 모듈이 터미널 제어 문자를 출력할 수 있던 것을
   고쳤습니다(`tests/host_sandbox.sh`).
7. **언어 서버**: 외부 입력(JSON) 파서의 자원 한도.

## 7. 보고

취약점은 공개 이슈 대신 저장소 소유자에게 비공개로 알려 주세요(GitHub의 "Report a vulnerability" 또는 소유자에게 직접).
가능하면 재현하는 최소 Ink 프로그램과 사용한 명령, 대상(C/wasm/js)을 함께 보내 주세요.

## Threads (0.8.0)

Threads share no memory: each has its own heap and collector, and values cross
threads only as copies made by the runtime (`ink_copy_out` / `ink_copy_in`), so
Ink code cannot race on a value. The process-wide tables (files, connections,
listeners, devices, libraries, background programs) are claimed under one lock;
handles are plain ids, so closing an id in one thread while another uses it is a
logic error of the program, as with processes sharing a file descriptor. Static
objects are created marked so that no collector writes to them. The runtime was
checked with ThreadSanitizer (`TSAN=1 sh tests/threads.sh`) and with the
collector running before every allocation (`-DINK_GC_STRESS`).

A sixth adversarial round (0.8.1) attacked only threads and found 8 bugs, all
fixed: double frees when two threads closed copies of one `File` or collected
copies of one `Proc`; an effect hole through `thread_start` used as a function
value (now refused, E0302); stale `File` copies reaching a reused slot (file
and background-program ids now carry a generation); unlocked release paths of
the process tables (TSan); a thread waiting for itself (now a panic); an
overflow in a very large `chan_recv_for` limit; and interleaved reports when
several threads trap at once (one thread reports, the others stop).
