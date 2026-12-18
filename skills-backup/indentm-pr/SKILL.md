---
name: pr
description: 브랜치 생성부터 커밋, 사전 독립 리뷰(현재 모델 서브에이전트, 사용자가 qodot일 때 GLM 5.4 추가), PR 생성, 리뷰 모니터링과 코멘트 해결까지 PR 전체 워크플로에 사용한다. '피알', 'PR 올려줘', '브랜치 따서 PR 만들어줘' 등 PR 작성과 후속 리뷰 대응 요청 시 적용한다.
---

# PR 워크플로

모든 결정적 검증과 실행은 [scripts/pr.sh](scripts/pr.sh)를 통해 수행한다. `git commit`이나 `gh pr create`를 직접 호출해 게이트를 우회하지 않는다. `jq`가 없으면 스크립트가 시작 시 패키지 매니저로 자동 설치한다.

```sh
# 이 스킬 디렉터리의 scripts/pr.sh를 사용한다 (프로젝트: .agents/skills/pr/scripts/pr.sh, 전역: ~/.agents/skills/pr/scripts/pr.sh)
PR_CLI=".agents/skills/pr/scripts/pr.sh"
[ -x "$PR_CLI" ] || PR_CLI="$HOME/.agents/skills/pr/scripts/pr.sh"
```

## 1. 브랜치 생성

```sh
"$PR_CLI" branch <author> <feature-name>
```

- `{작성자}/{feature-name}` 형식(소문자, 숫자, 하이픈)과 보호 브랜치 차단을 스크립트가 강제한다.

## 2. 커밋 작성과 정리

논리적 책임이 다른 변경은 크기 제한 안에 들더라도 한 커밋이나 한 PR에 섞지 않는다. 커밋은 반드시 스크립트로 실행한다.

```sh
"$PR_CLI" commit -m "<커밋 메시지>"
# 앞선 커밋에 중간 수정을 합칠 때
"$PR_CLI" commit --amend
```

- 자동 생성 파일(`bun.lock`, `package-lock.json` 등과 `.gitattributes` 에 `linguist-generated` 로 표시한 파일)을 제외한 추가와 삭제 합산이 100줄 이상이면 커밋이 차단된다.
- 충돌은 rebase로 해결하고 원격 갱신은 `--force-with-lease`를 사용한다.
- PR 전체 크기(5커밋 미만, 각 커밋 100줄 미만, 워킹 트리 정리)는 언제든 `"$PR_CLI" check-pr`로 검증할 수 있다.

## 3. PR 올리기 전 사전 독립 리뷰

### 3-1. 리뷰 입력 준비와 민감정보 차단

```sh
"$PR_CLI" review-prep --intent "<사용자의 원래 요청과 핵심 요구사항>"
```

- `check-pr` 게이트를 먼저 통과해야 실행된다.
- 임시 디렉터리(`review_dir`)에 `review-input.md`를 만들고 비밀값 패턴을 스캔한다. 탐지되면 실패 종료한다.
- 스크립트 스캔 외에 고객 데이터, 개인정보, 운영 로그 원문이 섞이지 않았는지 확인한다.

### 3-2. 독립 리뷰 실행

`review-prep`이 반환한 `review_dir`과 `review_input` 경로로 리뷰를 실행한다. 사용자(요청자 또는 브랜치 작성자)가 `qodot`이면 아래 두 작업을 병렬 실행하고, 그 외 사용자는 1번만 실행한다.

1. **현재 모델 서브에이전트 리뷰 (필수)**: 현재 모델(`Model: "inherit"`)로 새 서브에이전트를 실행한다. 이전 대화 맥락이나 작성자 해명을 덧붙이지 않고 `review_input` 파일만 읽고 의도 부합 여부와 결함을 검토하게 한 뒤, 그 결과를 `<review_dir>/subagent-review.md`에 저장한다.
2. **GLM 5.4 리뷰 (사용자가 `qodot`일 때만 실행, 미설치나 미인증 시 자동 스킵)**:
   ```sh
   "$PR_CLI" review-glm --dir "<review_dir>"
   ```

### 3-3. 지적 검증, 반영, 리뷰 완료 스탬프

- 리뷰 결과를 실제 코드와 대조해 검증한다. 타당한 지적만 수정하고 근거가 틀린 지적은 기각한다.
- 수정이 발생했다면 `"$PR_CLI" commit` 또는 `--amend`로 반영하고 저장소 검증(린트, 포맷, 타입체크, 테스트)을 다시 확인한다.
- 검증을 마치면 아래 명령으로 현재 `HEAD` SHA에 리뷰 완료 스탬프를 기록하고 임시 디렉터리를 자동 삭제한다. `<review_dir>/subagent-review.md`가 비어 있거나 GLM을 실행한 경우 그 상태가 `failed`이면 스탬프 발급이 차단되며, 리뷰 이후 `HEAD`가 바뀐 경우 최종 diff 비밀값 재스캔을 자동 수행한다.

```sh
"$PR_CLI" review-complete --dir "<review_dir>" --note "<검증 및 반영 요약>"
```

## 4. PR 생성과 자동 병합

PR 본문에는 배경, 작업 내용, 테스트 방법(화면이나 사용자 결과가 바뀌면 수동 확인 절차 포함)을 간결하게 적고 생성한다.

```sh
"$PR_CLI" create --title "<PR 제목>" --body "<PR 본문>"
```

- `check-pr` 통과와 현재 `HEAD` SHA에 일치하는 리뷰 완료 스탬프가 없으면 PR 생성이 차단된다.
- `--draft`는 지원하지 않으며 항상 open 상태로 생성한다.
- 생성 직후 자동 병합(`--auto --merge`, 실패 시 `--auto --squash`)을 시도하고 결과를 JSON으로 반환한다.

## 5. 리뷰 모니터링과 자동 해결

PR을 올린 뒤 `schedule`로 주기적으로 모니터링한다(셸 `sleep` 폴링 금지).

```sh
"$PR_CLI" status <PR번호>
```

- `done: true`이면(`merged`, `closed`, `approved_and_resolved`) 모니터링을 종료하고 최종 상태를 보고한다.
- `unresolved_threads`나 새 리뷰 코멘트가 있으면 실제 코드로 검증해 타당한 항목은 수정, 검증, `"$PR_CLI" commit`, push까지 처리한다.
- 각 인라인 코멘트에 답글을 남기고 리뷰 봇에 재리뷰를 요청한다. 오해이거나 이미 반영된 지적은 근거와 함께 답글만 남긴다.

```sh
"$PR_CLI" reply <PR번호> --comment-id <코멘트ID> --body "<처리 결과>"
"$PR_CLI" rereview <PR번호>
```

- 리뷰어 요구가 **사용자의 원래 지시나 의도와 어긋날 때만** 멈추고 충돌 지점과 선택지를 보고한다.
