# Ink

[English](README.md) · 한국어 · [변경 기록](CHANGELOG.md) · [기여 안내](CONTRIBUTING.md) · [라이선스(MIT)](LICENSE)

**AI가 쓰고 읽기 쉽고, 어디서나 실행되며, 빠르고, 안전한 프로그래밍 언어.** (버전 0.9.0)

> 설치는 [릴리스](https://github.com/O-DG/ink_lang/releases)에서 플랫폼별 압축본(`ink-0.9.0-<대상>.tar.gz`/`.zip`)을 받아
> `SHA256SUMS` 로 확인한 뒤 압축을 풀고 그 디렉터리를 `PATH` 에 넣으면 됩니다. 실행 파일 `ink` 하나가 툴체인 전체입니다.
> 다른 언어와의 차별점은 [README.md의 "Why Ink"](README.md#why-ink)에 정리했습니다. 아래는 개발 과정과 검증 기록을 포함한 상세 설명입니다.

Ink는 작은 정적 타입 언어이고, **컴파일러가 Ink 자신으로 작성되어 있습니다**(`compiler/`, 약 20,000줄, 표준 라이브러리
`lib/prelude.ink` 약 4,100줄, C 런타임 약 2,600줄).

**현재 상태 (0.9.0).** 언어·컴파일러·표준 라이브러리·도구는 이 저장소의 목표 범위에서 완성된 상태입니다.
- 0.9.0: **C 없이 동작합니다.** 컴파일러가 x86-64 실행 파일(Windows PE, Linux ELF)을 직접 쓰고 자체 런타임(GC, 스레드, 파일 샌드박스,
  프로세스, 소켓, 장치, FFI)을 넣습니다. `ink run`·`ink test`·`ink build --exe` 가 C 컴파일러 없이 동작하고, 컴파일러 자신도 이전 Ink
  컴파일러(시드)로 C 없이 빌드됩니다(`INK_SEED=... ./build.sh`). C 백엔드와 `bootstrap/ink.c` 는 다른 시스템용으로 남아 있습니다.
- AI 사용성: 처음 보는 AI에게 컴파일러 자체 문서(`ink guide`, 약 19 KB)만 주는 시험을 29회 했습니다(29번째는 스레드: 과제 6개 모두 첫 시도, 진단 0건). 최근 시험에서
  작은 모델(Claude Haiku)은 습관대로 쓴 과제 12~14개를 모두 풀며 1,400~2,100줄에 진단 2건 안팎이었고, 큰 모델은
  1,873줄짜리 키-값 데이터베이스 서버(11개 파일, 테스트 48개)를 컴파일러 진단 0건으로 완성했습니다.
- 바깥 제어: 파일·디렉터리, 다른 프로그램 실행(백그라운드 포함), 시리얼 포트·장치 파일, C 함수 호출(FFI), TCP 소켓.
- 0.8.0: 같은 프로세스 안의 스레드와 채널(`thread_start`, `Chan<T>`). 스레드마다 힙과 가비지 컬렉터가 따로 있고
  값은 복사로만 오가서 잠금과 데이터 경쟁이 없습니다. 할당이 많은 작업에서 8스레드가 1스레드보다 5.9배 빨랐습니다.
- 0.7.0: 식으로 쓰는 `match`(`let x = match ...`, `return match ...`), 튜플(`(A, B)`, `t.0`, `let (a, b) = ...`),
  여러 줄 텍스트 블록(`"""` ... `"""`), `file_flush` / `file_sync`.
- 검증: 언어 테스트 319개(네이티브·WebAssembly·JavaScript), 도구·네트워크·FFI·LSP·스레드 테스트, 적대적 검증 6회(결함 49건 모두 수정),
  ASan·UBSan 검사(`tests/sanitize.sh`), 스레드 부하 시험의 ThreadSanitizer·GC 스트레스 검사(`TSAN=1 sh tests/threads.sh`). 상세는 `docs/comparison/ink-vs-other-languages.md` 와 `SECURITY.md`.
- 해 보지 못한 것: macOS와 실제 물리 장치에서의 실행, 사람에 의한 외부 보안 감사.

빌드와 실행에 필요한 것은 C 컴파일러 하나뿐이며 Node.js 등 다른 런타임에 의존하지 않습니다.

```ink
enum Shape {
  Circle(Float)
  Rect(Float, Float)
}

fn area(s: Shape) -> Float {
  match s {
    Shape.Circle(r) { return 3.141592653589793 * r * r }
    Shape.Rect(w, h) { return w * h }
  }
}

fn parse_port(s: Str) -> Int! {                  // Int! = "Int 또는 오류"
  match parse_int(s) {
    some(p) {
      if p < 1 || p > 65535 { return err("port out of range: " + s) }
      return ok(p)
    }
    none { return err("not a number: " + s) }
  }
}

fn map<T, U>(xs: [T], f: fn(T) -> U) -> [U] {    // 제네릭 + 함수 값
  let out: [U] = []
  for x in xs { push(out, f(x)) }
  return out
}

fn main() uses io {                              // uses io: 입출력 권한 선언
  print(Str(area(Shape.Circle(2.0))))
  match parse_port("99999") {
    ok(p) { print("port " + Str(p)) }
    err(e) { print("error: " + e) }
  }
  let scale = 10
  print(join(map([1, 2, 3], fn(x: Int) -> Str { return Str(x * scale) }), ", "))
}
```

## 빌드와 사용 (C 컴파일러만 필요)

```sh
./build.sh                         # bootstrap/ink.c → build/ink  (CC="zig cc" ./build.sh 처럼 컴파일러 지정 가능)
./build/ink run app.ink arg1 arg2   # 컴파일 + 실행을 한 번에 (C 컴파일러: cc·gcc·clang·zig cc 또는 INK_CC; 바뀌지 않은 프로그램은 즉시 실행)
./build/ink test app_test.ink      # `fn test_...()` 함수를 하나씩 별도 프로세스로 실행 (--json: 기계가 읽는 결과)
./build/ink guide                  # 한 쪽짜리 언어 안내서 (코드 생성기용, 명세의 약 1/6 분량)
./build/ink doc pow                # 내장 함수의 시그니처와 설명 (이름 없이 실행하면 전체 목록)
./build/ink check app.ink          # 타입·이펙트 검사 (--json: 기계가 읽는 진단)
./build/ink build app.ink -o app.c # C99 파일 하나 생성 (런타임 포함)
cc -O2 -ffp-contract=off app.c -o app && ./app
./build/ink build app.ink --target=wasm -o app.wasm   # WebAssembly(GC) 모듈 생성 (C 컴파일러 불필요)
wasmtime run -W gc=y -W function-references=y app.wasm
./run.sh app.ink arg1 arg2         # 같은 일을 하는 셸 스크립트 (INK_RUN=wasm 이면 wasmtime으로 실행)
./build/ink fmt app.ink            # 표준 모양으로 정리 (--check: 바뀔 파일만 보고, 종료 코드 1)
# Windows에서는 실행 파일이 build/ink.exe 입니다 (cmd·PowerShell·편집기에서 그대로 실행 가능)
./build/ink lsp                    # 편집기용 언어 서버 (LSP, 표준 입출력): 편집 중인 파일의 진단을 실시간으로 보고
./build/ink spec                   # 언어 명세 전체 출력 (컴파일러에 내장: 실행 파일 하나로 언어를 배울 수 있음)
./build/ink explain E0400          # 진단 코드의 뜻과 고치는 법 (틀린 예·고친 예 포함, 코드 없이 실행하면 목록)
./tests/run.sh                     # 테스트 92개 (컴파일 → 실행 → 출력·트랩·진단 비교)
WASMTIME=/path/to/wasmtime ./tests/run.sh   # WebAssembly 백엔드까지 포함해 135개
```

- `bootstrap/ink.c` 는 컴파일러 자신을 컴파일한 결과물입니다. `build.sh` 는 이것으로 컴파일러를 만든 뒤
  `compiler/*.ink` 를 다시 컴파일하고, 그 결과가 자기 자신과 바이트 단위로 같아질 때까지(고정점) 확인합니다.
- 표준 라이브러리(`lib/prelude.ink`)도 Ink로, 런타임(`runtime/ink_runtime.c`)은 C로 작성되어 컴파일러에 내장됩니다
  (`tools/embed.ink`).
- `ink fmt` 는 들여쓰기(단계당 공백 2칸), 줄 끝 공백, 빈 줄, 줄바꿈 문자만 고치는 포매터입니다
  (`compiler/fmt.ink`). 줄 나눔과 줄 안의 글자는 그대로 두고, 결과를 다시 토큰화해 원본과 토큰 열이 같은지
  확인한 뒤에만 파일을 씁니다(프로그램의 의미를 바꿀 수 없음). 컴파일러·프렐류드 소스는 이 모양을 유지하는지
  테스트에서 검사합니다.
- 렉서의 유니코드 표(`compiler/unicode.ink`: 금지 문자, 이모지)도 Ink 프로그램 `tools/gen_unicode.ink` 가 유니코드
  문자 데이터베이스 파일 세 개에서 생성합니다(유니코드 17.0, 이전 Node 스크립트의 결과와 동일). 툴체인을 만들고
  갱신하는 데 Node.js가 필요한 단계는 없습니다.
- `ink explain CODE` 는 진단 코드 36개 각각의 원인과 고치는 법을, 그 진단을 내는 작은 프로그램과 고친 프로그램으로
  보여 줍니다(`compiler/explain.ink`). 예제는 테스트에서 실제로 컴파일해 "틀린 예는 정확히 그 코드, 고친 예는 통과"를 확인합니다.
- Ink로 쓴 컴파일러는 자기 자신(약 5,100줄 + 프렐류드)을 0.1초에 컴파일합니다.

Ink로 작성된 컴파일러의 출력 대상은 C(네이티브), WebAssembly(GC), JavaScript(`--target=js`, `compiler/jsgen.ink`) 세 가지로, JavaScript 참조 구현의 모든 백엔드가 Ink로 옮겨졌습니다. WebAssembly 백엔드
(`compiler/wgen.ink`, 검사 제거 최적화 포함)는 JavaScript 참조 구현과 **바이트 단위로 같은 모듈**을 냅니다
(테스트·벤치마크·컴파일러 자신 등 47개 프로그램에서 확인). 실수 리터럴은 `compiler/strtod.ink` 의 다배정도
연산으로 정확히 반올림합니다. 컴파일러 자신을 WebAssembly로 컴파일하면 wasmtime 위에서 그대로 동작하므로,
C 컴파일러가 없는 환경에서도 컴파일러를 실행할 수 있습니다.

브라우저 플레이그라운드(`playground/`)도 이 컴파일러로 동작합니다. `build.sh` 가 컴파일러를
`playground/ink.wasm` 으로 컴파일해 두고, 페이지는 그 모듈과 의존성 없는 호스트 `playground/host.js`
(권한 검사, 메모리 안의 가상 파일)만 불러 소스를 컴파일·실행합니다(예제 컴파일 약 3ms). `playground/`
디렉터리를 아무 정적 웹 서버에나 올리면 됩니다. JavaScript 백엔드의 출력도 참조 구현과 글자 단위로 같습니다
(53개 프로그램과 퍼저에서 확인).

## JavaScript 참조 구현 (stage 0)

`src/`, `bin/ink.js` 는 처음 부트스트랩에 쓴 JavaScript 구현입니다. 지금은 Ink 구현을 검증하는 기준으로
남겨 두었습니다: 두 구현은 저장소의 모든 Ink 파일에서 같은 토큰·같은 진단(코드·위치·메시지·힌트)을 내고,
WebAssembly·JavaScript 출력이 바이트 단위로 같습니다. C 출력은 더 이상 같지 않습니다: 루프 버저닝 최적화는
Ink로 작성된 컴파일러에만 있고, 네이티브 동작은 테스트와 `tests/loopfuzz.js` 로 기준 구현과 비교합니다. 아래 명령은 Node.js 22 이상이 필요합니다.

```sh
node bin/ink.js run examples/hello.ink               # 컴파일 후 실행 (WebAssembly)
node bin/ink.js run examples/hello.ink --target=js   # JavaScript 백엔드로 실행
node bin/ink.js check --json examples/calc.ink       # 기계가 읽는 진단(JSON)
node bin/ink.js info examples/safety.ink             # 함수 시그니처·이펙트·필요 권한(JSON)
node bin/ink.js build examples/primes.ink            # primes.wasm 생성 (--target=js 면 primes.mjs)
node bin/ink.js build examples/primes.ink --target=c # primes.c 생성 → cc -O2 -ffp-contract=off primes.c -o primes
node bin/ink.js run examples/primes.ink --allow=io   # 권한 제한 실행 → time 권한이 없어 거부됨
node bin/ink.js run app.ink --dir=data -- a b c      # 파일 접근 디렉터리 지정, 프로그램 인자 전달
node bin/ink.js playground                           # 브라우저 플레이그라운드 (http://127.0.0.1:8080)

npm test          # 테스트 91개(실행 테스트는 두 백엔드 모두) + 문서 검증 + 퍼저 2종
npm run bench     # JavaScript 대비 벤치마크
node tests/wasmtime.js <wasmtime 경로>   # 독립 WebAssembly 엔진에서 검증
node tests/native.js <C 컴파일러> [옵션] # 네이티브 실행 파일로 검증 (예: node tests/native.js zig cc)
```

언어 전체 정의는 [docs/SPEC.md](docs/SPEC.md) 한 파일에 있습니다(영문, 약 550줄).
이 파일 하나를 컨텍스트에 넣으면 AI가 Ink 전체를 알 수 있도록 작성했습니다.

## 설계 목표와 실제 구현

### 1. AI가 활용하고 이해하기 쉽다

AI 에이전트가 사람의 도움 없이 쓰는 흐름은 컴파일러 실행 파일 하나로 닫혀 있습니다:

| 단계 | 명령 | 출력 |
|---|---|---|
| 언어 익히기 | `ink guide` (약 6 KB) / `ink spec` (전체) / `ink doc 이름` | Markdown, 예제는 테스트에서 컴파일 검증 |
| 작성 후 검사 | `ink check app.ink --json` | 진단마다 코드·줄·열·메시지·바로 적용할 `hint` |
| 실행 | `ink run app.ink 인자` | 바뀌지 않은 프로그램은 캐시에서 즉시 실행 |
| 테스트 | `ink test app_test.ink --json` | 테스트별 통과 여부·오류 위치·출력 |
| 바깥 세계 | `uses proc` (다른 프로그램), `uses dev` (시리얼 포트·장치 파일), `uses ffi` (C 라이브러리 함수), `uses net` (TCP) | 실패는 예외가 아니라 오류 값 |


| 설계 | 내용 |
|---|---|
| 한 가지 방법만 | 오버로딩, 암묵적 형변환, 타입에 딸린 메서드, 예외, 매크로가 없습니다. `x.f(a)` 는 `f(x, a)` 의 다른 표기일 뿐입니다(`xs.len()`, `s.trim().split(",")`). 구조체 생성은 항상 `Name(field: value)`, 열거형은 항상 `Enum.Variant`. |
| 작은 문법 | 키워드 23개. 명세 전체가 한 파일. |
| 지역 추론만 | 함수 시그니처는 항상 타입을 명시하므로 한 함수만 읽어도 의미가 결정됩니다. 제네릭 타입 인자는 호출부에서 추론됩니다. |
| 숨은 동작 없음 | 섀도잉 금지, `let`은 불변, 조건은 반드시 `Bool`, 결과 값(`T!`)을 버리려면 `let _ =`, 클로저는 값으로만 캡처합니다. |
| 기계가 읽는 진단 | 모든 오류에 고정 코드·파일·위치·**바로 적용 가능한 수정 힌트**가 있습니다. |
| 시그니처에 부작용 표시 | `uses io` 가 없으면 그 함수와 그 함수가 호출하는 모든 것(함수 값 포함)이 입출력을 하지 않음이 보장됩니다. 시작점인 `main` 과 `test_...` 함수만 선언 없이 추론됩니다. |

```json
{ "code": "E0400", "file": "a.ink", "line": 3, "col": 3,
  "message": "'print' requires the 'io' effect, but function 'helper' does not declare it",
  "hint": "add 'uses io' to the signature of 'helper' (after the return type)" }
```

### 2. 적용 환경에 제한이 없다

- **WebAssembly 백엔드(기본)**: 표준 WebAssembly(GC) 모듈 하나. 브라우저(Chrome/Edge 119+,
  Firefox 120+, Safari 18.2+), Node 22+, Deno, Bun, wasmtime 등 WasmGC 런타임용.
- **JavaScript 백엔드(`--target=js`)**: WasmGC가 없는 환경을 위한 ES2020 모듈 하나.
  의미는 완전히 같습니다(같은 테스트·퍼저를 통과). 정수는 ±2^53 안에서는 일반 숫자, 그 밖에서는 BigInt로 표현해 64비트 의미를 지킵니다.
- **C 백엔드(`--target=c`)**: 런타임(정확한 mark-sweep GC, 검사 연산, 스택 깊이 검사)이 포함된
  C99 파일 하나를 만듭니다. C 컴파일러가 있는 곳이면 운영체제·엔진 없이 독립 실행 파일이 됩니다
  (hello 실행 파일 약 220KB).
- 호스트와의 연결은 WebAssembly·JavaScript 백엔드 모두 WASI preview 1 형태의 함수 8개뿐이고, 프로그램이 쓰는
  이펙트에 해당하는 것만 import합니다. 이펙트가 없는 프로그램은 import가 0개입니다.
- `playground/index.html` 은 WebAssembly로 컴파일된 Ink 컴파일러(`playground/ink.wasm`)를 브라우저에서
  그대로 실행해 소스를 컴파일합니다.

검증한 환경 (Windows 11 x64):

| 환경 | 엔진 | 결과 |
|---|---|---|
| Node v24.21 | V8 | 테스트 91개(두 백엔드), 퍼저 2종, 문서 검증 통과 |
| Deno 2.9.8 | V8 | 위와 동일하게 전부 통과 |
| Bun 1.4.5 | JavaScriptCore | 위와 동일하게 전부 통과 |
| wasmtime 51.0.0 | Cranelift (JavaScript 없음) | `tests/wasmtime.js`: 컴파일된 `.wasm` 42개가 기대 출력·트랩과 일치. `fs`/`env`/`rand`/`time` 동작, `--dir` 없이는 파일 접근 거부 |
| Chrome | V8 | 플레이그라운드의 모든 예제(Ink로 작성된 컴파일러의 wasm 빌드로 컴파일·실행) |
| Linux ARM64 · RISC-V 64 · s390x (빅엔디언) | Docker CPU 에뮬레이션, zig 교차 컴파일 | `tests/cross.sh`: 테스트 프로그램 50개가 세 아키텍처 모두에서 같은 출력·트랩을 내고, 각 아키텍처의 컴파일러가 자기 자신을 `bootstrap/ink.c` 와 바이트 단위로 같게 컴파일 |
| macOS (x86_64·ARM64) · FreeBSD | zig 교차 컴파일 (실행은 못 함) | 컴파일러와 소켓을 쓰는 프로그램이 경고 없이 빌드됨. 실행 검증은 하지 못함 |
| Firefox 161 (headless) | SpiderMonkey | 플레이그라운드의 예제 7개를 같은 방식으로 컴파일·실행: 7/7 (출력, 오버플로 트랩, 컴파일 오류 E0400) |
| VS Code 1.148 | (확장 호스트) | `editors/vscode/editor-test.js`: 실제 편집기에서 확장이 활성화되어 진단 2건(E0300, E0200)을 표시하고, 파일을 고치면 사라짐 |
| 네이티브 실행 파일 | clang 22.1 (Zig 0.17.1) | `tests/native.js`: 프로그램 42개가 기대 출력·트랩과 일치. GC 스트레스 모드(할당마다 수집)와 UBSan에서도 통과. 차분 퍼저 불일치 0건. `tests/native_sandbox.js`: 샌드박스 탈출 시도 50가지 차단 |

wasmtime에서는 `ink build` 로 만든 모듈을 그대로 실행합니다:
`wasmtime run -W gc=y -W function-references=y --dir=. app.wasm`.
Firefox(SpiderMonkey)와 Safari에서는 아직 직접 실행해 보지 않았습니다.

### 3. 성능

`npm run bench` (Node v24.21, WebAssembly 백엔드, 3회 중 최소값, ms).
JS 쪽은 타입 배열을 쓴 관용적 구현입니다.

| 벤치마크 | Ink | JavaScript | Ink/JS |
|---|---:|---:|---:|
| fib(35) — 재귀 호출 | 51 | 73 | 0.70 |
| sieve(2e7) — `[Bool]` 배열 | 56 | 55 | 1.02 |
| collatz(1e6) — 64비트 정수 | 135 | 1424 | 0.09 |
| matmul(300) — `[Float]` 행렬 곱 | 25 | 24 | 1.04 |
| nbody(3e5) — 구조체 필드 | 38 | 45 | 0.84 |
| trees(18×20) — 할당/GC | 49 | 61 | 0.80 |
| hash(5000×4k) — 래핑 64비트 연산 | 16 | 84 | 0.19 |

모든 정수 연산이 오버플로 검사되고 모든 배열 접근이 경계 검사되는 상태의 수치입니다.
검사 비용은 컴파일러가 줄입니다:

- **구간 분석**: 넘칠 수 없음이 증명되는 연산(루프 카운터 `i + 1`, `len(a) - 1`, `x & 255` 등)은 검사 제거
- **부호 기반 검사**: 한쪽 피연산자의 부호를 알면 비교 1회로 오버플로 검출
- **루프 불변식 호이스팅**: `i * n + k` 같은 불변 검사 연산을 루프 밖에서 한 번만 계산하되,
  트랩은 원래 위치에서 원래 조건으로만 발생 (matmul 70ms → 25ms)
- `[Bool]` 1바이트 압축, 문자열 리터럴·페이로드 없는 variant 공유, 미사용 함수 제거(hello 모듈 879바이트)
- 제네릭은 타입별로 따로 컴파일(단형화)되어 실행 시 비용이 없습니다.

**네이티브 C와의 비교.** 같은 벤치마크를 C로 옮겨(`bench/bench.c`) clang 22.1(Zig 0.17.1의 `zig cc -O2 -ffp-contract=off`)로
컴파일한 결과입니다(ms, 여러 번 중 최소값, 결과값은 모두 일치). "검사하는 C"는 Ink가 항상 하는
오버플로·경계 검사를 C에 넣은 것(`-DCHECKED`)입니다.

| 벤치마크 | Ink (Node/V8) | Ink (wasmtime) | Ink (네이티브, C 백엔드) | Ink (네이티브 백엔드, 기본값) | 손으로 쓴 C -O2 | 검사하는 C |
|---|---:|---:|---:|---:|---:|---:|
| fib(35) | 52 | 48 | 31 | 54 | 19 | 36 |
| sieve(2e7) | 56 | 99 | 45 | 118 | 31 | 32 |
| collatz(1e6) | 136 | 176 | 137 | 200 | 84 | 157 |
| matmul(300) | 25 | 76 | 3 | 56 | 3 | 16 |
| nbody(3e5) | 38 | 44 | 41 | 99 | 33 | 32 |
| trees(18×20) | 57 | 64 | 105 | 106 | 213 | 224 |
| hash(5000×4k) | 16 | 23 | 16 | 21 | 17 | 17 |

네이티브 백엔드(0.9.0부터 `ink run`·`ink test`·`ink build --exe` 의 기본값, C 컴파일러 불필요)는 호출·해시·할당에서
C 백엔드에 가깝고(1.0~1.7배), 배열 루프에서는 아직 느립니다(체 2.6배, nbody 2.4배, 행렬 곱 19배). 아래 루프 버저닝은 네이티브 백엔드에도 들어갔지만(행렬 곱 117→56ms),
벡터화는 C 백엔드(`INK_BACKEND=c`)에서 C 컴파일러가 해 주는 것이라 아직 차이가 큽니다.

읽는 법: 정수·실수 위주 코드에서 Ink는 검사 없는 C의 약 1~2.7배 시간이 걸리고, 같은 검사를 하는 C와는
비슷하거나 빠른 항목도 있습니다. 행렬 곱은 검사 없는 C와 같은 3ms입니다(이전 21ms): 네이티브 백엔드는
배열 길이를 바꿀 수 없는 가장 안쪽 `for` 루프에서 `xs[j]`, `xs[k + j]` 꼴 접근의 경계·오버플로 검사를 루프 진입 전
한 번의 검사로 묶고(루프 버저닝), 그 검사가 통과하면 검사 없는 본문을 실행해 C 컴파일러가 자동 벡터화할 수 있게 합니다.
사전 검사가 실패하면 원래의 검사하는 루프가 실행되므로 트랩은 정확히 같은 위치에서 납니다. 이 최적화는
`tests/loopfuzz.js` (무작위 배열 루프 프로그램의 출력과 트랩 종류·줄 번호를 기준 구현과 비교, 불일치 0건)와 독립 리뷰(경계값 전수 조사 7,951회, 확장 퍼저 1,600개 프로그램, 불일치 0건)로 검증했습니다. 할당이 많은 trees는 WebAssembly 엔진의 GC가
가장 빠르고(C의 `malloc`/`free`보다 약 4배), Ink의 네이티브 백엔드도 크기별 풀 할당기 덕분에
`malloc`/`free`를 쓰는 C보다 약 2배 빠릅니다. 속도는 WebAssembly 엔진에 따라 달라지며, wasmtime은 V8보다 대체로 느렸습니다.
JavaScript 백엔드는 소수 계산 예제(`examples/primes.ink`)에서 WebAssembly 백엔드보다 약 9배 느렸습니다(757ms 대 86ms).

### 4. 보안과 취약점

보증 목록, 신뢰 경계, 각 보증을 강제하는 코드 위치, 알려진 한계, 사람의 감사를 위한 점검 목록은 [`SECURITY.md`](SECURITY.md)에 정리되어 있습니다.

기존 언어에서 반복되는 취약점 종류를 언어 수준에서 없애는 것이 목표입니다.

| 취약점 종류 | Ink에서 |
|---|---|
| 버퍼 오버플로, use-after-free, 이중 해제 | 포인터·수동 메모리 관리가 없습니다. 모든 값은 숫자 또는 GC 참조이며, 생성된 모듈은 **실행 엔진의 WebAssembly 검증기가 다시 타입 검사**합니다(컴파일러 버그가 있어도 메모리 안전성은 유지). |
| 범위 밖 읽기/쓰기 | 모든 인덱스 접근은 검사되고, 실패 시 `index out of bounds at line N` 으로 중단 |
| 정수 오버플로 | `+ - *` 는 넘치면 트랩. 래핑이 필요하면 `+% -% *%` 로 명시 |
| null 역참조 | null이 없습니다. `T?` 는 `match`/`??`/`unwrap` 으로만 꺼낼 수 있습니다. |
| 무시된 오류 | 예외가 없고, `T!` 결과를 사용하지 않으면 컴파일 오류(E0305) |
| 초기화되지 않은 값, 미정의 동작 | 모든 변수는 선언 시 초기화. 모든 연산의 결과가 정의되어 있습니다. |
| 과도한 권한(공급망 공격) | 이펙트 시스템(`io`, `fs`, `time`, `env`, `rand`): 함수는 선언한 권한만 사용. 호스트는 허용되지 않은 권한을 요구하는 모듈을 실행 전에 거부하고(`--allow`), 호출마다 다시 확인합니다. 네트워크 API는 없습니다. |
| 경로 탐색(path traversal) | `fs` 권한은 한 디렉터리(`--dir`)로 제한됩니다. `../`, 절대 경로, 밖을 가리키는 심볼릭 링크는 오류 결과를 반환 |
| 해시 충돌 공격(HashDoS) | 내장 `Map<V>` 는 균형 트리라서 악의적인 키로도 모든 연산이 O(log n) |
| 가변 상태 공유 실수 | 클로저는 불변 변수만 값으로 캡처(E0317). 전역 가변 상태가 없습니다. |
| Trojan Source(CVE-2021-42574), 동형 문자 | 양방향 제어·폭 0·서식·태그·비공개 영역 문자와 단독 CR(편집기에서는 줄바꿈으로 보이지만 주석을 끝내지 않음)은 주석·문자열 포함 전체에서 거부. 식별자는 ASCII만 허용 |
| `a & mask == 0` 류의 우선순위 버그 | 비트 연산이 비교보다 먼저 묶이며, `a < b < c` 는 컴파일 오류 |

검증 방법:

- `tests/cases` 43개(실행 결과·트랩 메시지·줄 번호), `tests/errors` 47개(오류 코드·줄 번호).
  실행 테스트는 **WebAssembly와 JavaScript 두 백엔드에서 모두** 같은 결과를 내야 통과합니다.
- `tests/fuzz.js`: 무작위 프로그램을 BigInt 기준 인터프리터 및 두 백엔드와 비교하는 차분 퍼저.
  개발 중 10만 회 이상 실행에서 불일치 0건(최적화가 값·트랩 여부를 바꾸지 않음을 확인)
- `Str(Float)` 은 임의 정밀도 연산으로 정확한 최단 표기를 계산하며, 4,500개 무작위 값이 V8과 일치
- `tests/robust.js`: 테스트 프로그램을 무작위로 망가뜨려 컴파일하는 강건성 퍼저. 컴파일러가 예외를 던지지 않고
  진단을 내는지, 통과시킨 프로그램의 모듈이 항상 WebAssembly 검증을 통과하는지 확인(개발 중 3만여 개 변이)
- `tests/docs.js`: 이 README와 명세의 예제 코드가 실제로 컴파일되는지 검사
- 여덟 번째 리뷰(네트워크 `net` 보안 리뷰)에서는 메모리 오류와 허용 목록 우회는 나오지 않았고, 다음을 찾아 수정했습니다
  (`tests/errors/review8.ink`, `tests/net/`): 사용자 코드가 `NetConn(id: 0)` 으로 다른 함수의 연결 핸들을 위조할 수 있던 것
  (`Map` 도 같은 구멍), 닫은 핸들이 같은 슬롯을 재사용한 새 연결에 작용하던 것, 조금씩 읽는 상대가 `net_send` 를 무한히
  붙잡을 수 있던 것(이제 전체 시간 제한 인자), 내부 주소 분류표의 빈틈(NAT64·6to4·Teredo·사이트 로컬·벤치마크 대역 등),
  익명 함수나 함수 값으로만 네트워크를 쓰는 프로그램을 wasm/js로 빌드하면 E0402 대신 컴파일러가 패닉하던 것.
- 아홉 번째 리뷰(서버 소켓)에서는 메모리 오류, 허용 목록 우회, 핸들 위조가 나오지 않았고, 핸들 세대 번호(24비트)가 약 1,670만 번
  재사용 뒤 한 바퀴 돌아 닫힌 핸들이 되살아나던 것(이제 48비트, 리스너 id에는 별도 표시 비트), Linux에서 `::` 를 허용하면 IPv4 주소
  전체에도 열리던 것(이제 IPv6 전용)을 수정했습니다(`tests/net/handles.c`).
- 열한 번째 리뷰(네이티브 GC와 루트 관리, `cgen.ink` 전체 정독 + GC 스트레스·ASan으로 무작위 프로그램 60개)에서는 64비트 대상의
  빠진 루트나 GC 버그가 나오지 않았고, 32비트 빌드에서 큰 `[v; n]` 의 크기 계산이 넘쳐 힙 밖에 쓰던 것을 고쳤습니다
  (`tests/cross/huge32.ink`, `tests/cross.sh`).
- 열두 번째 리뷰(검사기의 타입 건전성, 타입 지향 무작위 프로그램 약 45,000개를 wasm 검증기로 판정)에서는 타입 혼동이나 선언하지
  않은 이펙트 수행이 나오지 않았고, 제네릭이 `??` 를 거쳐 명세상 금지된 `Int??` 타입을 만들던 것(이제 거부, 인스턴스화에서도 검사),
  모듈이 `print`·`Map`·`NetConn` 같은 내장 이름을 선언할 수 있던 것, 기준 구현이 잘못된 루프 변수 뒤에 스코프를 남기던 것을
  고쳤습니다(`tests/errors/review12*.ink`).
- 열세 번째 리뷰(파일 샌드박스)에서는 같은 디렉터리에 쓸 수 있는 다른 프로세스가 정션 대상을 바꿔치기해 루트 밖을 읽고 쓰는 경쟁 조건과,
  하드 링크로 밖의 파일을 읽고 덮어쓰는 것을 찾았습니다. 검사를 실제로 연 파일 자체에 대해 하도록 바꾸고 하드 링크가 둘 이상인 파일을
  거부해 고쳤습니다(`tests/sandbox.sh`, Windows·Linux).
- 열네 번째 리뷰(WebAssembly 호스트)에서는 호스트의 권한·포인터 검사가 손으로 만든 악의적 모듈에도 버텼고, Node 실행기의 `--dir`
  어댑터에 같은 하드 링크·경쟁 조건 탈출이 있던 것, `--allow io` 처럼 `=` 를 빠뜨리거나 철자가 틀리면 모든 권한을 주던 것(이제
  사용 오류), 권한 없는 모듈도 오류 메시지로 터미널 제어 문자를 출력할 수 있던 것(두 대상 모두 이제 치환)을 고쳤습니다
  (`tests/host_sandbox.sh`).
- 일곱 번째 적대적 리뷰(이름 있는 모듈 대상, 다중 파일 프로그램 약 150개)에서는 타입·이펙트 구멍, 두 컴파일러의 불일치,
  크래시가 나오지 않았고, 두 구현이 똑같이 가진 이름 해석 결함을 찾아 수정했습니다(`tests/*/review7.ink`): 같은 이름의
  지역 변수 때문에 모듈 자신의 함수 대신 다른 파일의 함수가 호출되던 것, 모듈 이름이 같은 이름의 열거형을 가로채던 것,
  타입 매개변수가 모듈의 같은 이름 선언으로 바뀌던 것, 모듈 안에서 예약 이름·섀도잉 규칙이 적용되지 않던 것.
- 다섯 번째 적대적 리뷰(메서드 문법, 포매터, Ink로 작성된 세 백엔드 대상)에서는 타입·이펙트 구멍이나 백엔드 간
  출력 차이는 나오지 않았고, 다음을 찾아 수정했습니다(`tests/*/review5*.ink`): 깊게 중첩된 입력에서 컴파일러가
  진단 없이 스택 오버플로로 종료(→ 중첩 256단계 제한, E0101), 포매터의 들여쓰기 폭주, `-5.abs()` 가 `(-5).abs()` 로
  해석되던 우선순위, 문자열 리터럴 10만 개 이상·원소 1만 개 이상 배열 리터럴에서 엔진이 거부하는 wasm 생성,
  지역 변수 5만 개 초과 함수에 대한 진단 누락, 네이티브 코드에서 매우 큰 함수 프레임이 스택 검사 전에 잡히던 문제.
- 두 퍼저는 모든 생성 프로그램을 **Ink로 작성된 컴파일러**(`playground/ink.wasm`)로도 컴파일해 JavaScript 구현과
  비교합니다(`tests/selfhost.js`): 통과한 프로그램은 WebAssembly 모듈이 바이트 단위로 같아야 하고, 거부한 프로그램은
  진단 코드·위치가 같아야 하며, 컴파일러가 트랩으로 죽으면 실패입니다. 변이 26,000개와 무작위 프로그램 1,800개에서
  불일치 0건(도입 시 진단 열 위치가 1 다른 경우 1건을 찾아 수정).
- Linux(GCC 11, Docker)에서 최신 소스로 다시 확인: 자기 호스팅 빌드가 고정점에 도달하고 생성된 `ink.c` 가 Windows에서 만든
  부트스트랩과 바이트 단위로 같으며, 테스트 112개가 통과합니다(wasmtime 없이). AddressSanitizer + UndefinedBehaviorSanitizer로
  빌드한 컴파일러가 자기 자신을 세 백엔드(C·WebAssembly·JavaScript) 모두 동일하게 컴파일하고, LSP 세션과 테스트 파일 107개
  검사에서 보고 0건이며, 같은 새니타이저로 빌드한 테스트 프로그램 112개(루프 버저닝·모듈 포함)도 모두 통과합니다.
  (GCC 11의 ASan은 최신 커널의 ASLR 설정에서 시작 시 멈출 수 있어 `setarch -R` 로 실행했습니다.)
- 독립적인 적대적 리뷰(별도 AI 에이전트가 보증 사항을 깨는 프로그램을 작성·실행)를 네 차례 수행해 결함 16건을, C 백엔드에 대해 한 차례 더 수행해 6건을 찾아
  수정했고, 각각 회귀 테스트로 남겼습니다(`tests/*/review*.ink`). 가장 심각했던 것은 함수 타입 표기의 모호성으로
  `uses io` 없는 함수가 출력을 할 수 있던 문제입니다. 사람에 의한 외부 감사는 아닙니다.

보안 한계도 분명히 적습니다: 형식 검증된 것은 아니고, 컴파일러·호스트는 외부 감사를 받지 않았으며,
서비스 거부(무한 루프, 큰 할당)는 호스트의 시간·메모리 제한으로 막아야 합니다.

## 언어 한눈에 보기

여러 파일로 나눌 때는 파일 맨 위에 `import "lib/geometry.ink"` 처럼 적습니다.

```ink
const LIMIT: Int = 100

struct Counter { var n: Int, label: Str }      // var 필드만 변경 가능
struct Pair<A, B> { first: A, second: B }      // 제네릭 구조체

fn total(xs: [Int]) -> Int {
  var sum = 0
  for x in xs { sum += x }                      // 넘치면 트랩
  return sum
}

fn first_even(xs: [Int]) -> Int? {              // Int? = 값이 없을 수 있음
  for x in xs {
    if x % 2 == 0 { return some(x) }
  }
  return none
}

fn adder(n: Int) -> fn(Int) -> Int {            // 함수를 반환 (n 을 값으로 캡처)
  return fn(x: Int) -> Int { return x + n }
}

fn main() uses io {
  let xs = [3, 8, 5]
  let c = Counter(n: 0, label: "evens")
  for i in 0..len(xs) {
    if xs[i] % 2 == 0 { c.n += 1 }
  }
  print(c.label + ": " + Str(c.n) + ", total " + Str(total(xs)))
  print("first even: " + Str(first_even(xs) ?? -1))
  assert(total(xs) < LIMIT, "total too large")

  let p = Pair(first: "answer", second: adder(40)(2))
  let ages: Map<Int> = map_new()                // 내장 정렬 맵 (키는 Str)
  map_set(ages, p.first, p.second)
  print(join(map_keys(ages), ",") + " = " + Str(map_get(ages, "answer") ?? 0))
}
```

## 저장소 구조

| 경로 | 내용 |
|---|---|
| `compiler/*.ink` | **Ink로 작성된 컴파일러**: 어휘 분석, 구문 분석, 타입·이펙트 검사, C 코드 생성, CLI |
| `lib/prelude.ink` | Ink로 작성된 표준 함수(문자열, 정확한 실수 출력·파싱, 수학 함수, 입출력, 파일, `Map`) |
| `runtime/ink_runtime.c` | 네이티브 런타임(GC, 검사 연산, 파일 샌드박스) |
| `bootstrap/ink.c` | 컴파일러 자신을 컴파일한 C 파일(빌드의 출발점) |
| `build.sh`, `tests/run.sh` | Node 없이 쓰는 빌드·테스트 스크립트 |
| `src/lexer.js`, `parser.js` | (stage 0) 어휘 분석(유니코드 안전 검사 포함), 구문 분석 |
| `src/checker.js` | 타입·이펙트·완전성 검사, 제네릭 인스턴스화, 진단과 수정 힌트 |
| `src/codegen.js` | WebAssembly GC 바이너리 생성, 검사 제거 최적화 |
| `src/codegen_js.js` | JavaScript 백엔드 |
| `src/codegen_c.js`, `runtime_c.js` | C(네이티브) 백엔드와 그 런타임 |
| `src/prelude.js` | Ink로 작성된 표준 함수(문자열, 정확한 실수 출력, 입출력, 파일, `Map`) |
| `playground/host.js` (`src/host.js` 는 재수출) | 권한 검사를 하는 최소 호스트(Node·브라우저, 두 백엔드 공용, 의존성 없음) |
| `src/compiler.js` | 컴파일 드라이버(여러 파일 로딩) |
| `bin/ink.js` | CLI (파일 샌드박스 포함) |
| `docs/SPEC.md` | 언어 레퍼런스 전체 |
| `examples/`, `bench/`, `tests/`, `playground/` | 예제, 벤치마크, 테스트, 브라우저 플레이그라운드 |

## 0.7의 한계와 다음 단계

- `import "x.ink"` 는 이름을 한 공간에 합치고(겹치면 오류), `import "x.ink" as m` 은 그 파일의 선언을 `m.name` 으로만 쓰게 합니다
  (함수·구조체·열거형·상수·제네릭 모두). 별칭은 가져오는 파일마다 따로 정할 수 있습니다. 패키지 관리자는 없습니다.
- 표준 라이브러리의 함수·타입과 같은 이름을 프로그램이 정의하면 그 프로그램에서는 자기 것이 쓰입니다(표준 라이브러리가 늘어도
  기존 프로그램이 깨지지 않음). 컴파일러가 직접 구현하는 이름(`len`, `push`, `Int` 등)만 예외입니다.
- 제네릭에 제약(trait/interface)이 없습니다. 타입 인자에 의존하는 오류(예: `T` 에 쓴 연산자)는
  실제로 인스턴스화될 때 보고됩니다. 호출되지 않은 제네릭 함수도 그 밖의 오류는 검사합니다.
- 메서드 호출 문법 `x.f(a)` 는 `f(x, a)` 로 풀리는 표기이며, 타입별 메서드·트레이트는 설계상 두지 않습니다: 제네릭 코드에 필요한 연산은 함수 값(또는 함수 값을 담은 구조체)으로 명시적으로 넘깁니다(`tests/cases/interfaces.ink`, 명세 4절). `T!` 의 오류 값은 `Str` 고정입니다. `Map` 의 키는 `Str` 뿐입니다.
- 스레드는 네이티브 프로그램에만 있습니다(WebAssembly·JavaScript 대상은 거부). 스레드끼리 메모리를 공유하지 않으므로
  큰 값을 자주 보내면 복사 비용이 듭니다. async/await 은 없습니다.
- Ink로 작성된 컴파일러에 C·WebAssembly·JavaScript 백엔드가 모두 있습니다. JavaScript 참조 구현(`src/`)은 검증 기준으로만 남아 있습니다.
  x86-64 Windows·Linux와 ARM64 Linux에서는 네이티브 실행 파일도 C 컴파일러 없이 만들고, 그 밖의 시스템(Windows ARM64 등)에서는 C 컴파일러가 필요합니다(`ink run` 이 찾아서 호출합니다). 포매터는 줄 안의 간격과 줄 나눔은 고치지 않습니다. LSP 서버(`ink lsp`)는 진단만 제공합니다(자동 완성·정의로 이동 없음). VS Code용 확장은 `editors/vscode/` 에 있습니다(문법 강조 + 진단, npm 의존성 없음).
- C 백엔드는 WebAssembly 백엔드와 달리 실행 엔진의 재검증이 없어, 메모리 안전성이 컴파일러와 C 런타임의
  정확성에 달려 있습니다. 권한(`--allow`)을 실행 시점에 제한할 호스트도 없습니다(프로그램이 선언한 이펙트만
  코드에 포함되고, 파일 접근은 현재 디렉터리 아래의 일반 파일로 제한됩니다: 상위 경로·절대 경로·장치 이름·
  밖을 가리키는 링크는 거부). 프로세스·장치·FFI·네트워크·파일 기능의 테스트는 Windows와 Linux(Docker)에서 실행해 확인했고,
  macOS와 실제 물리 장치(시리얼 기기 등)에서는 실행해 보지 못했습니다(macOS는 컴파일까지만 확인).
  GCC로 빌드할 때는 `-ffp-contract=off` 가 있어야 실수 결과가 다른 백엔드와 같습니다(clang은 자동).
  GC는 세대 구분이 없는 단순한 mark-sweep이고, 재귀 깊이 한도가 더 낮습니다.
- Firefox와 Safari에서는 아직 실행해 보지 않았고, 사람에 의한 외부 보안 감사를 받지 않았습니다.

네트워크는 네이티브 프로그램의 TCP 연결과 서버 소켓이 있습니다(`uses net`, 기본 전부 허용, `INK_ALLOW_NET`·`INK_ALLOW_LISTEN` 을 주면 그 목록으로 제한,
여러 연결은 연결마다 스레드를 두거나 `net_wait` 로 한 스레드에서 처리). TLS·HTTPS는 의존성 없는 빌드와 작은 공격 표면을 위해
의도적으로 넣지 않았습니다(프록시나 호스트 프로그램이 맡음). 비동기도 없습니다.
설계와 남은 단계는 `docs/design/network.md` 에 있습니다.

다른 프로그램 실행은 네이티브 프로그램에서 `uses proc` 로 할 수 있습니다(`proc_run`, `proc_exec`). 설치된 어떤 도구든
(컴파일러, git, 장치 제어 유틸리티) 부를 수 있습니다. 기본은 전부 허용이고, 실행하는 사람이 환경 변수 `INK_ALLOW_PROC` 를 주면 거기 적힌 프로그램만
허용됩니다(빈 값이면 전부 거부). 셸을 거치지 않아 인자가 그대로 전달되고, 모든 실행에는 시간 제한이 있습니다.
환경 변수는 `env_get` 으로 읽습니다(`uses env`). 컴파일러의 `ink run` 도 이 기능으로 만들어졌습니다.

하드웨어는 네이티브 프로그램에서 `uses dev` 로 직접 다룹니다(`dev_open`, `dev_serial`, `dev_read`, `dev_write`, `dev_close`):
시리얼 포트(`COM3`, `/dev/ttyUSB0` — 마이크로컨트롤러·계측기)와 시스템의 장치 파일(Linux의 `/dev/i2c-1`, `/sys/class/gpio` 등)에
바이트를 읽고 씁니다. 기본은 전부 허용이고, 환경 변수 `INK_ALLOW_DEV` 를 주면 거기 적힌 장치만 열 수 있으며, 읽기·쓰기에는 시간 제한이 있습니다.

그 밖의 모든 시스템 기능은 `uses ffi` 로 닿습니다(`ffi_open`, `ffi_call`, `ffi_alloc`, `ffi_read`, `ffi_write`): 공유 라이브러리를 불러
C 함수를 정수·주소 인자 8개까지로 호출합니다. 장치 제어 호출(`ioctl`, `DeviceIoControl`), USB·블루투스 라이브러리, 창·그래픽 API가 여기에 해당합니다.
기본은 전부 허용이고, `INK_ALLOW_FFI` 를 주면 거기 적힌 라이브러리만 불러올 수 있습니다. **이 기능은 Ink의 메모리 안전 보장 밖**이며
(잘못된 주소·인자는 C와 똑같이 프로그램을 망가뜨림), 실수 인자·구조체 값 전달·콜백은 지원하지 않습니다.
