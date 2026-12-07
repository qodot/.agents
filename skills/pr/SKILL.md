---
name: pr
description: 브랜치 생성부터 커밋, 사전 독립 리뷰(현재 모델 서브에이전트와 GLM 5.4), PR 생성, 리뷰 모니터링과 코멘트 해결까지 PR 전체 워크플로에 사용한다. '피알', 'PR 올려줘', '브랜치 따서 PR 만들어줘' 등 PR 작성과 후속 리뷰 대응 요청 시 적용한다.
---

# PR 워크플로

브랜치 네이밍, 커밋과 PR 크기 제한, 사전 독립 리뷰, PR 생성과 자동 병합 설정, 리뷰 모니터링과 해결을 순서대로 수행한다.

## 1. 브랜치 이름 규칙
- `{작성자}/{feature-name}` 형식으로 짓는다. 작성자는 영문 이름(`sanabi`, `qodot` 등), `feature-name`은 소문자와 하이픈으로 변경 목적을 짧게 드러낸다.

## 2. 커밋과 PR 크기 제한
- **커밋 100줄 미만**: 커밋 하나의 추가와 삭제 합산은 100줄 미만(최대 99줄)으로 제한한다(`bun.lock` 등 자동 생성 파일 제외). 커밋 전 `git diff --cached --shortstat`으로 확인하고 초과하면 논리적 책임에 따라 나눈다.
- **PR 5커밋 미만**: PR 하나에 포함하는 커밋은 5커밋 미만(최대 4커밋)으로 제한한다. PR 전 `git log --oneline "${BASE_REF:-origin/main}..HEAD" | wc -l`로 확인하고 초과하면 별도 PR이나 스택 PR로 나눈다.
- 논리적 책임이 다른 변경은 크기 제한 안에 들더라도 한 커밋이나 한 PR에 섞지 않는다.
- 중간 수정이 생기면 앞선 커밋에 합쳐 정리한 뒤 push한다. 충돌은 rebase로 해결하고 원격 갱신은 `--force-with-lease`를 사용한다.

## 3. PR 올리기 전 사전 독립 리뷰

PR을 생성하기 전에 아래 두 가지 독립 리뷰를 병렬로 실행한다. 두 리뷰어 모두 이전 대화 맥락이나 작성자의 자기 합리화를 주지 않고, 사용자의 원래 요청(변경 의도)과 merge-base부터 HEAD까지의 diff만 담은 `review-input.md`로 검토하게 한다. 비밀값, 개인정보, 고객 데이터와 운영 로그 원문은 제외한다.

### 3-1. 리뷰 입력 준비

`PR_INTENT`에 사용자의 원래 요청과 핵심 요구사항을 원문에 가깝게 적어 `review-input.md`를 만든다.

```sh
REVIEW_DIR=$(mktemp -d)
BASE_REF=${BASE_REF:-origin/main}
PR_INTENT="<사용자의 원래 요청과 요구사항>"
{
  printf '# PR 사전 리뷰 요청\n\n'
  printf '1. 변경 의도 부합 여부: 사용자의 요청과 요구사항을 빠짐없이 충족하는지, 의도에서 벗어나거나 불필요하게 확장한 부분이 없는지 먼저 판단하세요.\n'
  printf '2. 결함과 품질: 회귀, 잘못된 결과, 오류 처리 누락, 데이터 정합성, 호환성, 실질적인 테스트 누락을 검토하세요.\n'
  printf '각 지적에 중요도, 파일과 줄, 발생 조건, 실제 영향, 최소 수정 방향을 적고, 지적이 없으면 없다고 답하세요.\n\n'
  printf '## 변경 의도\n%s\n\n' "${PR_INTENT}"
  printf '## 커밋 목록\n'
  git log --oneline "${BASE_REF}..HEAD"
  printf '\n## Diff\n```diff\n'
  git diff "${BASE_REF}...HEAD"
  printf '\n```\n'
} > "${REVIEW_DIR}/review-input.md"
```
두 리뷰어에 전달하기 전에 `${REVIEW_DIR}/review-input.md`의 변경 의도, 커밋 제목과 diff 추가, 삭제, 문맥 줄을 검사해 비밀값, 개인정보, 고객 데이터, 운영 로그 원문을 제거한다. 안전하게 정제됐는지 확인할 수 없으면 외부 모델에 전송하지 않는다.

### 3-2. 현재 모델 서브에이전트 리뷰 (필수)

- 현재 모델(`Model: "inherit"`)로 새 서브에이전트를 실행해 이전 대화 컨텍스트 없이 `${REVIEW_DIR}/review-input.md`만 읽고 의도 부합 여부와 결함을 독립 리뷰하게 한다.
- 서브에이전트 프롬프트에는 작성자의 해명이나 사전 판단을 덧붙이지 않고, `${REVIEW_DIR}/review-input.md`를 읽고 검토하라는 지시만 전달한다.

### 3-3. GLM 5.4 리뷰 (존재할 때만, 없으면 스킵)

아래 명령으로 `pi`와 `zai/glm-5.4` 모델, 인증을 확인한다. `pi --list-models`는 공백으로 구분된 표(`zai   glm-5.4`)를 출력하므로 정규식으로 검사한다. 조건이 맞지 않으면 스킵한다.

```sh
if command -v pi >/dev/null 2>&1 \
  && pi --list-models 2>/dev/null | grep -Eq '^zai[[:space:]]+glm-5\.4([[:space:]]|$)' \
  && pi auth check --no-refresh --model zai/glm-5.4 >/dev/null 2>&1; then
  (
    cd "${REVIEW_DIR}" && \
    pi --print --no-session --no-tools --no-extensions --no-mcp \
      --no-skills --no-prompt-templates --no-context-files \
      --model zai/glm-5.4 --thinking low < review-input.md > glm-review.md
  )
fi
```

### 3-4. 지적 검증과 반영
- 두 리뷰 결과를 실제 코드와 대조해 검증한다. 타당한 지적만 수정 반영하고 근거가 틀린 지적은 기각한다.
- 수정이 발생했다면 커밋 크기 제한(100줄 미만)과 저장소 검증(린트, 포맷, 타입체크, 테스트)을 다시 확인한다.
- 리뷰 검증이 끝나면 수정 여부와 무관하게 `rm -rf "${REVIEW_DIR}"`로 임시 디렉터리를 정리한다.

## 4. PR 생성
- 일반 open 상태로 생성한다(`--draft` 제외). `gh-sanabi` 스킬이 있는 환경에서는 산나비 GitHub App 래퍼로 `gh`를 실행한다.
- PR 본문에는 배경, 작업 내용, 테스트 방법(화면이나 사용자 결과가 바뀌면 수동 확인 절차 포함)을 간결하게 적는다.
- PR 생성 직후 자동 병합을 켠다. 저장소 설정상 실패하면 사유를 기록하고 5단계로 넘어간다.
  ```sh
  gh pr merge <PR번호> --auto --merge || gh pr merge <PR번호> --auto --squash
  ```

## 5. 리뷰 모니터링과 자동 해결
PR을 올린 뒤 `schedule`로 리뷰와 스레드를 모니터링하고(셸 `sleep` 폴링 금지), 코멘트가 달리면 직접 해결한다.

- **조회 명령** (`gh-sanabi` 환경에서는 `gh` 대신 래퍼 사용):
  ```sh
  gh pr view <PR번호> --json state,reviewDecision,reviews,comments
  gh api repos/<owner>/<repo>/pulls/<PR번호>/comments --paginate
  gh api graphql -f query='{ repository(owner:"<owner>",name:"<repo>") { pullRequest(number:<PR번호>) { reviewThreads(first:50) { nodes { isResolved } } } } }'
  ```
- **자동 해결과 답글, 재리뷰 요청**: 새 코멘트는 실제 코드로 검증해 타당하면 수정, 검증, 커밋, 푸시하고, 각 인라인 코멘트에 답글을 남긴 뒤 리뷰 봇에 재리뷰를 요청한다. 오해이거나 이미 반영된 지적은 근거와 함께 답글만 남긴다.
  ```sh
  gh api repos/<owner>/<repo>/pulls/<PR번호>/comments/<코멘트ID>/replies -f body="<처리 결과>"
  gh pr comment <PR번호> --body "@dobby-indent 재리뷰"
  ```
- **사용자 호출 기준**: 리뷰어 요구가 **사용자의 원래 지시나 의도와 어긋날 때만** 멈추고 충돌 지점과 선택지를 보고한다.
- **종료 조건**: `state`가 `MERGED`/`CLOSED`이거나, 승인(`APPROVED`) 후 미해결 `reviewThreads`(`isResolved: false`)가 없거나, 사용자 판단이 필요해 멈춘 경우 종료하고 최종 상태를 보고한다.
