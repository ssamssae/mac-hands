# mac-hands

맥 앱을 Claude Code 가 보고 누르게 해 주는 작은 MCP 서버예요. 어떤 요금제의 Claude Code 에서도 씁니다.
허락한 앱 창만 보고(창 사진 + 접근성 요소 + 맥 내장 글자 인식), 그 앱만 조작해요(누르기·클릭·글자 입력·키·스크롤).
**기본은 내 마우스 커서와 맨 앞 앱을 건드리지 않아요.** 내가 다른 앱을 쓰는 동안 뒤에 있는 창을 조작해요.
Swift 만 쓰고, 다른 패키지도 네트워크도 쓰지 않아요.

## 개인정보
- 창 사진은 대화의 일부로 Claude 에게 갑니다. 디스크에는 저장하지 않아요.
- 입력한 글자는 기록하지 않아요. 동작 기록(`~/.mac-hands/actions.log`, 본인만 읽기)에는 시각·도구·앱·결과·글자 수만 남아요.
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

## 도구 9개
| 도구 | 하는 일 |
|---|---|
| `open_app` | 앱을 켜요(앞으로 꺼내지 않음, 창이 뜰 때까지 5초 기다림). |
| `observe` | 창 사진(긴 변 1280px 이하) + 접근성 요소 목록 + 사진 번호(snapshot) + 창 목록. 요소 읽기는 5초까지(넘으면 거기까지 + `truncated`). |
| `focus_window` | 그 앱 안에서 고른 창을 「초점 창」으로 올려요(앱을 앞으로 꺼내지 않고 커서도 안 움직임). 글자·키가 다른 창에 가 있어 `stale_snapshot` 이 나올 때 써요. 창 번호가 바뀌니 다시 `observe`. 초점이 안 옮겨지면 `focus_unchanged`, 앱이 스스로 앞으로 나오면 `front_app_changed`. |
| `press` | 사진 번호의 요소를 접근성으로 눌러요. 요소나 그 주변 글이 바뀌었으면 `stale_snapshot`. 앱이 제때 답하지 않으면(메뉴·대화상자가 열림) 오류 대신 `sent, result unknown …` — 다시 누르기 전에 `observe` 로 확인. |
| `click` | 사진 좌표의 요소를 접근성으로 눌러요(글 칸이면 선택, 오른쪽이면 메뉴 열기). 꺼진 요소는 고르지 않고, 앱이 그 자리 맨 위라고 답한 것과 다르면(덮개가 덮음) `needs_cursor`. 답 없음은 `press` 와 같아요. |
| `type_text` | 한글·이모지 포함 글자 입력(그 앱에만 보냄). 마지막으로 본 창의 글 칸에만 넣고, 비밀번호 칸이면 거부. |
| `key` | 키 조합(`cmd+k`, `return`, `escape` …, 그 앱에만 보냄). 마지막으로 본 창에만 보내고, 글자 키는 글 칸에만(비밀번호 칸 거부). |
| `scroll` | 창의 큰 스크롤 영역을 페이지 단위로(음수 = 아래로, 픽셀 → 페이지). |
| `wait_for_text` | 글자가 나타나거나 사라질 때까지 기다려요. 접근성 글자 먼저, 없으면 마지막으로 본 창(없으면 모든 창)을 맥 내장 글자 인식으로. 창을 못 읽으면 「사라짐」이라고 하지 않아요. |

## 안전장치
- **절대 거부 앱**(옵션으로도 못 풀어요): 터미널(Terminal·iTerm·Ghostty·Warp·kitty·Alacritty), 시스템 설정, 키체인, 암호(Passwords·1Password·Bitwarden).
- **비밀번호 칸·보안 입력 중**이면 글자를 입력하지 않아요. 포커스를 읽을 수 없는 앱에서는 비밀번호 칸 거부를 보장하지 못해요.
- **본 창에만 입력**: 글자·키는 마지막 `observe` 로 본 창에만 보내요. 키보드 포커스가 그 앱의 다른 창에 있으면 `stale_snapshot`(→ `focus_window` 로 그 창을 올린 뒤 다시 `observe`), 글 칸이 아닌 곳(목록·버튼)에 글자를 보내려 하면 `bad_args`.
- **커서 안 뺏기(기본)**: 누르기·클릭은 접근성으로, 글자·키는 그 앱에만 보내요. 진짜 커서가 꼭 필요하면 `needs_cursor` 로 멈춰요.
- **`--allow-cursor`(선택)**: 켰을 때만 진짜 커서로 클릭·휠을 써요. 이때는 동작 직전과 이벤트 하나하나 직전에 대상 앱·창이 맨 앞인지 보고, 바뀌면 멈추고 `front_app_changed`.
- **멈춤 스위치**: `~/.mac-hands/STOP` 파일이 있으면 모든 도구가 `stopped`.
- **한 번에 하나**: `~/.mac-hands/lock` 을 쥔 동안만 조작해요. 이미 쥐어져 있으면 `busy`.

## 한계
- 접근성이 빈 앱(예: 텔레그램 일부 화면)의 클릭·두 번 클릭은 `--allow-cursor` 없이는 안 돼요.
- 잠긴 화면, 맥 보안·권한 대화상자, 비밀번호 입력은 하지 않아요.
- macOS 14 이상. 새로 빌드한 뒤 첫 글자 인식은 30초쯤 걸려요(서버가 켜질 때 미리 준비해요).

## 시험
```bash
swift build -c release && swift test
.build/release/mac-hands-fixture   # 손 시험용 창(네트워크·파일 없음)
```

설계 메모: [docs/design.md](docs/design.md) · 실화면 시험 기록: [docs/verification-2026-11.md](docs/verification-2026-11.md)

라이선스: MIT · Kang Daejong

---

# mac-hands (English)

A small MCP server that lets Claude Code (any plan) see and operate Mac apps.
It only looks at windows of apps you allow (window screenshot + accessibility elements + built-in macOS text recognition) and only operates those apps (press, click, type, key, scroll).
**By default it never moves your cursor or changes the front app**: it works on a window behind the app you are using.
Pure Swift: no third-party packages, no network.

## Privacy
- Screenshots go to Claude as part of the conversation. Nothing is written to disk.
- Typed text is never logged. The action log (`~/.mac-hands/actions.log`, owner-only) keeps time, tool, app, result and character count.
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

## The nine tools
`open_app`, `observe`, `focus_window`, `press`, `click`, `type_text`, `key`, `scroll`, `wait_for_text` — see the table above.

## Safety
- Hard-denied apps (no flag can lift this): terminals, Keychain Access, password managers.
- System Settings is never allowed by default; it works only when you pass `--allow-app com.apple.systempreferences` yourself.
- No typing into password fields or while secure keyboard input is on. In apps whose keyboard focus cannot be read, refusing password fields is not guaranteed.
- Text and keys go only to the window of the last `observe`: keyboard focus in another window of the app → `stale_snapshot` (raise that window with `focus_window`, which never brings the app to the front, then observe again); characters into something that is not a text field (list, button) → `bad_args`.
- Cursor left alone by default: press/click via accessibility, typed text and keys go to that app only; what truly needs a cursor answers `needs_cursor`. A background click skips disabled elements and needs the app's own hit-test to agree on what is on top there.
- When the app does not answer a press or click in time (a menu or dialog opened), the answer is `sent, result unknown …`, not an error: observe before trying again.
- `--allow-cursor` (opt-in) adds real-cursor clicks and wheel scrolls, with a front app and window check before every event (`front_app_changed`).
- Stop switch: if `~/.mac-hands/STOP` exists every tool returns `stopped`.
- One action at a time per Mac (`~/.mac-hands/lock`); held → `busy`.

## Limits
Clicks in apps without accessibility need `--allow-cursor`; no locked screen, macOS security/permission dialogs or password entry; macOS 14+. The first text recognition after a fresh build takes about 30 s (the server warms it up at start).

License: MIT · Kang Daejong
