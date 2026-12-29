---
name: metabase
description: Spray 또는 Blaster 운영 DB 접근이 필요할 때 Metabase에서 조회하거나 승인 후 데이터를 변경한다. Google Chrome 앱의 computer use만 사용한다.
---

# Metabase

## 접속과 조작

- Spray와 Blaster 운영 DB 접근은 https://metabase.indentcorp.com 을 통해 수행한다. 직접 DB 접속이나 Metabase API 호출로 우회하지 않는다.
- Google Chrome 앱을 `cua-driver` CLI로만 조작한다. 다른 브라우저, 인앱 브라우저, 외부 browser use, Playwright, `mcp__cua_repl`과 그 밖의 computer use 도구는 사용하지 않는다.
- `cua-driver` 스킬을 읽고, `list_windows`로 Chrome 창을 찾아 조작한다. 네이티브 창 입력은 `target: {kind: "window", pid, window_id}`와 기본값 `delivery_mode: "background"`만 사용하고, `delivery_mode: "foreground"`, `target: {kind: "desktop"}`, `scope: "desktop"`, `foreground_fallback: true`는 qodot이 명시적으로 허용한 경우에만 쓴다.
- Chrome 페이지 조작은 `cua-driver`의 타입 지정 `browser_*` 도구를 우선한다. `get_browser_state`로 바인딩해 받은 `target_id`, `tab_id`로 `browser_navigate`, `browser_click`, `browser_type`, `browser_pointer`를 기본값 `delivery_mode: "background"`로 호출해 비활성 탭도 마우스와 포커스 이동 없이 다룬다. 페이지 바인딩이 불가능하거나 백그라운드 실행이 거부될 때만 `get_window_state({pid, window_id})`와 요소 우선(`element_token`, `set_value`, `invoke_menu`, `press_key`) 백그라운드 입력으로 내려간다. 네이티브 입력으로 전환할 때는 대상 탭이 해당 창에서 선택된 상태인지 다시 확인하고, 포커스를 빼앗지 않고 대상 탭을 선택하거나 확인할 수 없거나 네이티브 입력도 불가능하면 중단하고 제약을 보고한다.
- 앱 실행이나 URL 열기에 `open`, `open -a`, `osascript ... activate`를 절대 쓰지 않는다. Chrome을 새로 실행해야 할 때만 `cua-driver launch_app`을 사용하고, 이미 바인딩된 Chrome 탭의 URL 이동은 `browser_navigate`를 우선한다.
- 작업을 시작할 때 `list-tools`로 `agent_display` 지원 여부를 확인하고, macOS 가상 디스플레이(`agent_display({action: "create", width, height})`)를 만들어 `set_window_frame`으로 에이전트 전용 작업 Chrome 창만 옮겨 사용자 화면을 가리지 않게 한다. `agent_display`가 미지원이거나 생성에 실패하면 GUI 조작 전에 중단하고 제약을 보고한다. 작업이 끝나면 `agent_display({action: "remove", display_id})` 또는 `end_session`으로 가상 디스플레이를 정리하되, Metabase 탭 자체는 다음 작업 재사용을 위해 닫지 않는다.
- 별도 요청이 없으면 새 격리 프로필(`isolated_new`)을 띄우지 않고 기존에 로그인된 Chrome 프로필(`existing_profile`)을 사용한다. 에이전트가 열었거나 재사용해도 안전하다고 확인된 Metabase 탭(`metabase.indentcorp.com`)이 있으면 그 탭을 재사용한다. 사용자가 작성 중인 미저장 SQL 등 작업이 남아 있을 수 있는 탭은 덮어쓰지 않고 동일 프로필에 작업용 탭을 하나만 연다. 사용자가 다른 탭과 함께 쓰고 있는 Chrome 창은 가상 디스플레이로 이동하지 않고 `browser_*`로 백그라운드 조작한다. 새 창을 띄우거나 `launch_app`에 URL을 넘겨 새 탭이나 새 창을 계속 열지 않는다.
- 여러 쿼리를 실행하거나 조회와 변경을 이어서 수행할 때도 새 탭이나 새 창을 열지 말고, 열어 둔 Metabase 탭 하나에서 SQL 편집기 내용 교체, DB 전환, 페이지 이동으로 반복 사용한다.
- `cua-driver status`로 daemon을 확인하고, 연결할 수 없으면 제약을 알린다. 다른 접근 수단으로 대체하지 않는다.
- 로그인은 Google 로그인을 사용하며 계정은 `qodot@indentcorp.com`이다. 이미 로그인되어 있으면 기존 세션을 사용하고, 로그인 화면에서는 해당 Google 계정을 선택한다. 사용자의 인증 조작이 필요한 단계는 요청하고 기다린다.
- 쿼리를 실행하기 전에 선택한 데이터베이스가 요청 대상인 Spray 또는 Blaster의 운영 DB인지 화면에서 확인한다. DB 표시 이름이나 ID를 추측하지 않는다.

## SQL 실행과 승인

- 데이터를 변경하지 않는 SELECT는 별도 승인 없이 실행한다. 조회 형태라도 변경 구문을 포함하거나 변경을 일으키는 함수 호출은 무승인 조회로 취급하지 않는다.
- INSERT, UPDATE, DELETE는 실행 직전에 qodot에게 알리고 명시적인 승인을 받은 뒤 실행한다. 일반적인 수정 요청만으로 실행 전 승인을 갈음하지 않는다.
- 승인 요청 전에 실제 실행할 SQL, 대상 DB와 테이블, 조건과 변경 값, 예상 영향 범위를 준비한다. UPDATE와 DELETE는 같은 조건의 SELECT로 대상과 건수를 확인한다. INSERT는 넣을 행을 제시한다.
- Slack을 사용할 수 있으면 `agent-slackbot` 스킬을 읽고 산나비 봇으로 qodot을 멘션해 승인 요청을 보낸다. 사용자와 채널은 현재 대화나 확인된 Slack 정보에서 찾고 추측하지 않는다. Slack을 사용할 수 없으면 현재 채팅 등 사용자에게 도달하는 수단으로 승인 요청을 알린다.
- 알림 전송, 이모지 반응, 무응답, 시간 경과는 승인이 아니다. qodot의 명시적 응답을 기다리며 승인 전에는 실행 버튼이나 실행 단축키를 누르지 않는다.
- 승인받은 SQL과 대상에 한해 실행한다. SQL이나 변경 범위가 달라지면 바뀐 내용을 제시하고 다시 승인받는다. SELECT 이외의 다른 쓰기 작업에도 무승인 조회 규칙을 적용하지 않는다.
- 실행 결과가 불분명한 변경 쿼리는 재실행하지 말고 SELECT로 반영 여부를 먼저 확인한다. 추가 변경이 필요하면 해당 SQL에 대한 승인을 받는다.

## 결과 확인

- Metabase가 표시한 결과나 오류를 직접 읽고 판단한다. 실행 버튼을 누른 사실만으로 성공을 보고하지 않는다.
- 결과가 많거나 화면만으로 검증하기 어려우면 Metabase UI에서 CSV를 다운로드하고 파일을 읽어 확인한다. 내려받은 CSV의 로컬 분석에는 파일 도구나 스크립트를 사용할 수 있다. 다운로드 자체는 computer use로 수행한다.
- 화면의 표시 행 수나 CSV 내보내기 제한을 확인하고, 일부 결과만 확인한 경우 전체 결과로 일반화하지 않는다.
- 변경 후에는 SELECT로 승인한 대상의 변경 결과를 확인한다.
- 결과 확인이 끝나도 다음 작업에서 같은 탭을 재사용할 수 있도록 작업에 사용한 Metabase 탭을 닫지 않고 유지한다.
- 보고에는 대상 DB, 실행한 SQL 또는 핵심 조건, 확인된 결과와 필요한 경우 CSV 경로를 포함한다. 오류나 결과 제한으로 확인할 수 없는 부분은 확인 불가라고 밝힌다.
