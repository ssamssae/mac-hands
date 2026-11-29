# mac-hands

맥 앱을 Claude Code 가 보고 누르게 해 주는 작은 MCP 서버예요. 어떤 요금제의 Claude Code 에서도 씁니다.
허락한 앱 창만 보고(창 사진 + 접근성 요소 + 맥 내장 글자 인식), 그 앱만 조작해요(누르기·클릭·글자 입력·암호 칸 입력·키·스크롤).
**기본은 내 마우스 커서와 맨 앞 앱을 건드리지 않아요.** 내가 다른 앱을 쓰는 동안 뒤에 있는 창을 조작해요.
Swift 만 쓰고, 다른 패키지도 네트워크도 쓰지 않아요.

## 개인정보
- 창 사진은 대화의 일부로 Claude 에게 갑니다. 디스크에는 저장하지 않아요.
- 입력한 글자는 기록하지 않아요. 동작 기록(`~/.mac-hands/actions.log`, 본인만 읽기)에는 시각·도구·앱·결과·글자 수만 남아요.
- 암호는 대화에 나오지 않아요. `type_secret` 은 비밀 파일 **경로만** 받고, 서버가 파일을 직접 읽어 암호 칸에만 넣어요. 응답·동작 기록·오류 문구에는 값도 길이도 남지 않아요(기록에는 파일 경로와 `key` 만).
- 클립보드는 읽지도 쓰지도 않아요. 복사·잘라내기·붙여넣기 키(⌘C·⌘X·⌘V)도 거부해요.

## 권한
Claude Code 를 실행하는 터미널 앱에 두 가지를 켜 주세요: 시스템 설정 → 개인정보 보호 및 보안 → **손쉬운 사용**, **화면 및 시스템 오디오 녹음**.
켜지 않았으면 도구가 `permission_required` 로 알려 줘요.

## 설치
```bash
swift build -c release
claude mcp add mac-hands -- "$PWD/.build/release/mac-hands" --allow-app Telegram
```
`--allow-app` 은 여러 번 쓸 수 있어요(앱 이름이나 번들 ID). 하나도 없으면 시작하지 않아요.
선택: `--external-lock <파일>` 은 동작마다 그 잠금(flock)도 쥐어서 다른 자동화와 겹치지 않게 해요. 보기만 하는 `observe`·`wait_for_text` 는 이 잠금을 쥐지 않아요(자기 잠금만). `--log <파일>` 은 기록 위치를 바꿔요.
`--secret-root <폴더>` 는 `type_secret` 이 비밀 파일을 읽어도 되는 폴더를 더해요(여러 번 가능, 절대 경로). `~/.claude/secrets` 는 늘 포함돼요.

## 도구 10개
| 도구 | 하는 일 |
|---|---|
| `open_app` | 앱을 켜요(앞으로 꺼내지 않음, 창이 뜰 때까지 5초 기다림). |
| `observe` | 창 사진(긴 변 1280px 이하) + 접근성 요소 목록 + 사진 번호(snapshot) + 창 목록. 요소 읽기는 5초까지(넘으면 거기까지 + `truncated`). |
| `focus_window` | 그 앱 안에서 고른 창을 「초점 창」으로 올려요(앱을 앞으로 꺼내지 않고 커서도 안 움직임). 글자·키가 다른 창에 가 있어 `stale_snapshot` 이 나올 때 써요. 창 번호가 바뀌니 다시 `observe`. 초점이 안 옮겨지면 `focus_unchanged`, 앱이 스스로 앞으로 나오면 `front_app_changed`. |
| `press` | 사진 번호의 요소를 접근성으로 눌러요. 요소나 그 주변 글이 바뀌었으면 `stale_snapshot`. 앱이 제때 답하지 않으면(메뉴·대화상자가 열림) 오류 대신 `sent, result unknown …` — 다시 누르기 전에 `observe` 로 확인. |
| `click` | 사진 좌표의 요소를 접근성으로 눌러요(글 칸이면 선택, 오른쪽이면 메뉴 열기). 꺼진 요소는 고르지 않고, 앱이 그 자리 맨 위라고 답한 것과 다르면(덮개가 덮음) `needs_cursor`. 답 없음은 `press` 와 같아요. |
| `type_text` | 한글·이모지 포함 글자 입력(그 앱에만 보냄). 마지막으로 본 창의 글 칸에만 넣고, 비밀번호 칸이면 거부. |
| `type_secret` | 비밀 파일 경로(`source`, `.json` 이면 `key`)만 받아 서버가 읽고, 마지막으로 본 창의 **암호 칸에만** 넣어요. 들어간 것을 칸의 커서 위치·글자 수로 확인하면 `{"ok":true,"typed":true}`, 아니면 `not_typed`. 값은 돌려주지 않아요. 아래 「암호 넣기」. |
| `key` | 키 조합(`cmd+k`, `return`, `escape` …, 그 앱에만 보냄). 마지막으로 본 창에만 보내고, 글자 키는 글 칸에만(비밀번호 칸 거부). |
| `scroll` | 창의 큰 스크롤 영역을 페이지 단위로(음수 = 아래로, 픽셀 → 페이지). |
| `wait_for_text` | 글자가 나타나거나 사라질 때까지 기다려요. 접근성 글자 먼저, 없으면 마지막으로 본 창(없으면 모든 창)을 맥 내장 글자 인식으로. 창을 못 읽으면 「사라짐」이라고 하지 않아요. |

## 안전장치
- **절대 거부 앱**(옵션으로도 못 풀어요): 터미널(Terminal·iTerm·Ghostty·Warp·kitty·Alacritty), 시스템 설정, 키체인, 암호(Passwords·1Password·Bitwarden).
- **비밀번호 칸·보안 입력 중**이면 `type_text`·`key` 는 글자를 입력하지 않아요. 포커스를 읽을 수 없는 앱에서는 비밀번호 칸 거부를 보장하지 못해요. 암호는 `type_secret` 으로만 넣어요.
- **본 창에만 입력**: 글자·키는 마지막 `observe` 로 본 창에만 보내요. 키보드 포커스가 그 앱의 다른 창에 있으면 `stale_snapshot`(→ `focus_window` 로 그 창을 올린 뒤 다시 `observe`), 글 칸이 아닌 곳(목록·버튼)에 글자를 보내려 하면 `bad_args`.
- **커서 안 뺏기(기본)**: 누르기·클릭은 접근성으로, 글자·키는 그 앱에만 보내요. 진짜 커서가 꼭 필요하면 `needs_cursor` 로 멈춰요.
- **`--allow-cursor`(선택)**: 켰을 때만 진짜 커서로 클릭·휠을 써요. 이때는 동작 직전과 이벤트 하나하나 직전에 대상 앱·창이 맨 앞인지 보고, 바뀌면 멈추고 `front_app_changed`.
- **멈춤 스위치**: `~/.mac-hands/STOP` 파일이 있으면 모든 도구가 `stopped`.
- **한 번에 하나**: `~/.mac-hands/lock` 을 쥔 동안만 조작해요. 이미 쥐어져 있으면 `busy`.

## 암호 넣기 (`type_secret`)
암호를 글자 인자로 넘기면 대화 기록과 로그에 남아요. 그래서 `type_secret` 은 글자를 받지 않고 비밀 파일 위치만 받아요.
1. 비밀 파일을 만들어요: `~/.claude/secrets/`(또는 `--secret-root` 폴더) 안, 내 소유, 권한 `600`(또는 `400`), 64KB 이하.
   - 일반 파일: 파일 전체가 값이에요. 끝의 줄바꿈 하나(`\n` 또는 `\r\n`)만 떼요.
   - `.json` 파일: `key` 로 고른 최상위 문자열 칸이 값이에요(`key` 필수). 일반 파일에 `key` 를 주면 거부해요.
2. `observe` → 암호 칸 `click`(초점만 옮김, 아무것도 입력하지 않음) → `type_secret {"app": …, "source": "/절대/경로", "key": …}` → 로그인 단추 `press` 또는 `key return`.
3. **입력 뒤 `observe` 는 본 창 번호를 고르세요.** 암호 칸에 초점이 가면 맥이 「암호」 자동 완성 작은 창(제목 없음)을 그 앱의 0번 창으로 띄울 수 있어요. 입력은 본 창의 암호 칸으로 가지만(실측), 그 뒤 `observe` 기본값(0번)은 그 작은 창을 봐요. `windows` 목록에서 본 창 번호를 찾아 `window` 로 넘기세요.

규칙:
- **암호 칸에만**: 키보드 초점이 마지막으로 본 창의 암호 칸(`AXSecureTextField`)일 때만 넣어요. 보이는 글 칸이거나 초점을 읽을 수 없으면 `not_password_field`. 넣는 도중 초점이 그 칸을 떠나면 나머지는 넣지 않아요.
- **파일 검사**: 허용 폴더 밖(링크를 풀어서 봄) `secret_outside_root` · 파일 자체가 심볼릭 링크 `secret_symlink` · 일반 파일 아님 `secret_not_file` · 다른 사용자 소유 `secret_owner` · 그룹·남이 읽을 수 있음 `secret_permissions` · 64KB 초과 `secret_too_large` · JSON 키 없음 `secret_key_missing` · 문자열 아님 `secret_not_string` · 빈 값 `secret_empty` · 값 가운데 줄바꿈 `secret_multiline` · 탭 같은 제어 문자 `secret_control_char` · 못 읽음 `secret_unreadable`. 오류 문구에는 규칙만 있고 내용·일부·길이는 없어요.
- **들어갔는지 확인**: 값은 읽지 않고 암호 칸의 커서 위치(`AXSelectedTextRange`)와 글자 수(`AXNumberOfCharacters`)만 봐요. 앱의 「넣었다」 답은 믿지 않아요(맥 암호 칸은 접근성 넣기에 성공이라 답하고 아무것도 넣지 않아요, 실측). 칸이 그대로면 그 앱에 키 입력으로 한 번 넣고 다시 확인해요. 끝내 안 들어가면 `not_typed`. 일부만 바뀌었으면 두 번 들어가지 않게 다시 치지 않고 `not_typed`(칸을 비운 뒤 다시). 커서·글자 수를 둘 다 못 읽는 칸은 확인할 수 없어서 아무것도 넣지 않고 `not_typed`.
- **파일은 늦게 읽고 빨리 버려요**: 허용 앱·절대 거부·멈춤 스위치·잠금·대상 칸 검사를 모두 통과한 뒤에만 파일을 읽고, 넣자마자 값을 버려요. 파일에서 읽은 바이트는 0으로 덮지만, 입력하려고 잠깐 만든 문자열 사본까지 지우는 것은 Swift 에서 보장하지 못해요.
- **보안 입력**: 암호 칸에 초점이 있으면 맥이 보안 입력을 켜요. `type_secret` 만 이때도 넣고, `type_text`·`key` 의 거부는 그대로예요.
- 허용 앱·절대 거부 앱·멈춤 스위치·한 번에 하나·본 창에만 입력은 `type_text` 와 똑같아요.

## 한계
- 접근성이 빈 앱(예: 텔레그램 일부 화면)의 클릭·두 번 클릭은 `--allow-cursor` 없이는 안 돼요.
- 잠긴 화면, 맥 보안·권한 대화상자는 다루지 않아요. 비밀번호는 `type_secret` 으로 앱의 암호 칸에만 넣어요.
- macOS 14 이상. 새로 빌드한 뒤 첫 글자 인식은 30초쯤 걸려요(서버가 켜질 때 미리 준비해요).

## 시험
```bash
swift build -c release && swift test
.build/release/mac-hands-fixture   # 손 시험용 창(네트워크·파일 없음)
.build/release/mac-hands-fixture --password-field   # 암호 칸 추가: Continue 를 누르면 값이 시험용 암호와 같은지 보여 줌
```

설계 메모: [docs/design.md](docs/design.md) · 실화면 시험 기록: [docs/verification-2026-11.md](docs/verification-2026-11.md)

라이선스: MIT · Kang Daejong

---

# mac-hands (English)

A small MCP server that lets Claude Code (any plan) see and operate Mac apps.
It only looks at windows of apps you allow (window screenshot + accessibility elements + built-in macOS text recognition) and only operates those apps (press, click, type, type a password, key, scroll).
**By default it never moves your cursor or changes the front app**: it works on a window behind the app you are using.
Pure Swift: no third-party packages, no network.

## Privacy
- Screenshots go to Claude as part of the conversation. Nothing is written to disk.
- Typed text is never logged. The action log (`~/.mac-hands/actions.log`, owner-only) keeps time, tool, app, result and character count.
- Passwords never enter the conversation: `type_secret` takes only the path of a secret file, the server reads it and types it into a password field only. Neither the value nor its length appears in answers, the action log or error messages (the log keeps the file path and `key`).
- The clipboard is never read or written; copy/cut/paste keys (⌘C ⌘X ⌘V) are refused.

## Permissions
Give the terminal app that runs Claude Code: System Settings → Privacy & Security → **Accessibility** and **Screen & System Audio Recording**.
Without them the tools answer `permission_required`.

## Install
```bash
swift build -c release
claude mcp add mac-hands -- "$PWD/.build/release/mac-hands" --allow-app Telegram
```
Repeat `--allow-app` for more apps (name or bundle id); with none, the server refuses to start.
Optional: `--external-lock <file>` also holds that flock during each action, so another automation and mac-hands never overlap; `observe` and `wait_for_text` only look and hold mac-hands' own lock only. `--log <file>` moves the action log.
`--secret-root <dir>` adds a folder `type_secret` may read secret files from (repeatable, absolute path); `~/.claude/secrets` is always one.

## The ten tools
`open_app`, `observe`, `focus_window`, `press`, `click`, `type_text`, `type_secret`, `key`, `scroll`, `wait_for_text` — see the table above.

## Safety
- Hard-denied apps (no flag can lift this): terminals, Keychain Access, password managers.
- System Settings is never allowed by default; it works only when you pass `--allow-app com.apple.systempreferences` yourself.
- `type_text` and `key` never type into password fields or while secure keyboard input is on. In apps whose keyboard focus cannot be read, refusing password fields is not guaranteed. Passwords go in only through `type_secret`.
- Text and keys go only to the window of the last `observe`: keyboard focus in another window of the app → `stale_snapshot` (raise that window with `focus_window`, which never brings the app to the front, then observe again); characters into something that is not a text field (list, button) → `bad_args`.
- Cursor left alone by default: press/click via accessibility, typed text and keys go to that app only; what truly needs a cursor answers `needs_cursor`. A background click skips disabled elements and needs the app's own hit-test to agree on what is on top there.
- When the app does not answer a press or click in time (a menu or dialog opened), the answer is `sent, result unknown …`, not an error: observe before trying again.
- `--allow-cursor` (opt-in) adds real-cursor clicks and wheel scrolls, with a front app and window check before every event (`front_app_changed`).
- Stop switch: if `~/.mac-hands/STOP` exists every tool returns `stopped`.
- One action at a time per Mac (`~/.mac-hands/lock`); held → `busy`.

## Typing a password (`type_secret`)
A password passed as a text argument stays in the conversation and logs, so `type_secret` takes no text, only where the secret file is.
1. Make a secret file inside `~/.claude/secrets/` (or a `--secret-root` folder): owned by you, mode `600` (or `400`), at most 64 KB.
   - Plain file: the whole file is the value, minus one trailing newline (`\n` or `\r\n`).
   - `.json` file: the top-level string field named by `key` (required). `key` on a plain file is refused.
2. `observe` → `click` the password field (only moves focus, types nothing) → `type_secret {"app": …, "source": "/absolute/path", "key": …}` → `press` the sign-in button or `key return`.
3. **After typing, observe the real window by number.** A focused password field can make macOS show a small untitled password AutoFill window as the app's window 0. Typing still goes to the password field of the observed window (live check), but a plain `observe` (window 0) then looks at that small window: find the real one in `windows` and pass its `window` number.

Rules:
- Password fields only: types only while keyboard focus is in a password field (`AXSecureTextField`) of the last observed window. A visible text field, or focus that cannot be read → `not_password_field`. If focus leaves that field while typing, the rest is not typed.
- File checks: outside the allowed folders (links resolved) `secret_outside_root` · the file itself is a symbolic link `secret_symlink` · not a regular file `secret_not_file` · another user's file `secret_owner` · readable by group or others `secret_permissions` · over 64 KB `secret_too_large` · JSON key absent `secret_key_missing` · not a string `secret_not_string` · empty `secret_empty` · a line break inside `secret_multiline` · a control character such as a tab `secret_control_char` · cannot be read `secret_unreadable`. Messages name the rule only, never the content, a part of it or its length.
- Checked, not trusted: the value is never read; only the field's caret (`AXSelectedTextRange`) and character count (`AXNumberOfCharacters`) are compared before and after. The app's own answer is not trusted (a macOS password field answers success to the accessibility insert and takes nothing — live check). An unchanged field gets the secret once more as key events to that app, then is checked again; still not in → `not_typed`. A field that changed by something else (part of it) is not typed into again, so nothing goes in twice → `not_typed` (clear the field first). A field whose caret and count both cannot be read cannot be checked, so nothing is typed → `not_typed`.
- Read late, dropped early: the file is read only after the allow list, hard deny, stop switch, lock and target field checks pass, and the value is dropped right after typing. The bytes read from the file are overwritten with zeros; the short-lived string copies made for typing cannot be wiped reliably in Swift.
- Secure keyboard input: a focused password field turns it on. Only `type_secret` types then; `type_text` and `key` still refuse.
- Allow list, hard deny, stop switch, one action at a time and typing only into the observed window work as for `type_text`.

## Limits
Clicks in apps without accessibility need `--allow-cursor`; no locked screen or macOS security/permission dialogs; passwords only through `type_secret` into an app's password field; macOS 14+. The first text recognition after a fresh build takes about 30 s (the server warms it up at start).

License: MIT · Kang Daejong
