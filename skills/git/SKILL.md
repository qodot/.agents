---
name: git
description: 작업 전 origin/main 기준 새 워크트리 생성, 커밋, 머지 전 독립 리뷰, 원격 origin/main 직접 머지, 릴리즈 노트 추출과 배포까지 PR 없는 Git 전체 워크플로에 사용한다. 작업 시작, 브랜치와 워크트리 생성, 커밋, 머지, 푸시, 배포 요청 시 적용한다.
---

# Git 워크플로 (PR 없음, origin/main 직접 머지)

- **작업 시작 전 워크트리 강제**: 파일을 수정하거나 작업을 시작하기 전에 반드시 `git fetch` -> `origin/main` 베이스 새 워크트리 생성(`scripts/branch.sh`) -> 생성된 `worktree_path`에서 작업 시작 순서를 따른다. 기본 워크트리에서 직접 작업하거나 `git checkout -b`로 제자리 분기하지 않는다.
- **자율 실행 원칙**: 전체 워크플로 수행을 요청받은 경우 워크트리 생성부터 커밋, Pado MCP 리뷰, 타당한 지적 수정과 재리뷰 반복, `origin/main` 머지(배포 요청 시 배포까지) 전 과정을 중간 확인 없이 끝까지 자율적으로 진행한다. 특정 단계(예: 워크트리 생성, 커밋)만 요청받은 경우 해당 단계까지 자율적으로 진행한다. 멈추고 묻는 경우는 사용자의 원래 의도와 충돌하거나, 작업 범위를 크게 벗어나는 구조 변경이 필요하거나, 권한 또는 환경 오류로 막혔을 때뿐이다.

모든 결정적 검증과 실행은 `scripts/` 아래 단계별 스크립트로 수행한다. `git commit`, `git merge`, `git push origin main`을 직접 호출해 게이트를 우회하지 않는다. `jq`가 없으면 스크립트가 시작 시 자동 설치한다.

```sh
GIT_SCRIPTS=".agents/skills/git/scripts"
[ -d "$GIT_SCRIPTS" ] || GIT_SCRIPTS="$HOME/.agents/skills/git/scripts"
```

## 1. 작업 전 워크트리 생성 ([scripts/branch.sh](scripts/branch.sh))

보호 브랜치(`main`, `master` 등)와 기본 워크트리에서 직접 작업하지 않고, 항상 `origin/main`을 fetch한 뒤 새 워크트리를 생성해 그 안에서 작업을 시작한다.

```sh
"$GIT_SCRIPTS/branch.sh" <author> <feature-name>
# 워크트리 경로를 직접 지정할 때
"$GIT_SCRIPTS/branch.sh" <author> <feature-name> --worktree-dir <path>
```

- 원격 `origin`의 `refs/heads/main`을 명시적 refspec으로 `fetch`하고 `origin/main`을 베이스로 새 워크트리와 `{작성자}/{feature-name}` 브랜치(소문자, 숫자, 하이픈)를 생성한다. `origin`이 없거나 fetch 실패 시 차단한다.
- 기본 워크트리 경로는 `../<레포명>-<feature-name>`이며, 반환된 `worktree_path`로 이동해 모든 파일 수정과 명령을 수행한다.
- 이미 존재하는 로컬이나 원격 동명 브랜치, 기존 파일/경로(끊어진 심볼릭 링크 포함)는 덮어쓰지 않고 차단하며, `git worktree add` 실패 시 이번 실행에서 생성된 브랜치를 정리한다.
- `commit.sh`, `rebase.sh`, `review.sh`, `merge.sh`는 기본 워크트리 실행과 `branch.sh` 생성 기록이 없는 수동/재사용 워크트리 실행을 모두 차단한다. `rebase.sh` 성공 시 생성 기록의 기준 SHA를 갱신한다.

## 2. 커밋 작성과 정리 ([scripts/commit.sh](scripts/commit.sh))

논리적 책임이 다른 변경은 크기 제한 안에 들더라도 한 커밋에 섞지 않는다.

```sh
"$GIT_SCRIPTS/commit.sh" -m "<커밋 메시지>"
# 앞선 커밋에 수정을 합칠 때
"$GIT_SCRIPTS/commit.sh" --amend
# 브랜치 전체 커밋 제약 확인
"$GIT_SCRIPTS/commit.sh" --check-branch
```

- 보호 브랜치 커밋을 차단하고, 자동 생성 파일(`bun.lock`, `linguist-generated` 등)과 전체 파일 삭제를 제외한 변경이 100줄 이상이면 차단한다.
- `--check-branch`는 브랜치당 5커밋 미만, 각 커밋 100줄 미만, 내부 머지 커밋 금지, 워킹 트리 정리를 검증한다.

## 3. 머지 전 독립 리뷰 ([scripts/review.sh](scripts/review.sh))

리베이스는 필수가 아니다. 충돌 해소나 최신 `origin/main` 반영이 필요할 때만 [scripts/rebase.sh](scripts/rebase.sh)를 사용한다.

1. 리뷰 준비와 원격 푸시:
   ```sh
   "$GIT_SCRIPTS/review.sh" prep --intent "<사용자의 원래 요청과 핵심 요구사항>"
   ```
   - 브랜치 제약, 민감정보 스캔, **로컬 `ci` 명령(예: `bun run ci`, `mix precommit`, `mix ci`, `make ci` 또는 `CI_CMD`) 통과 후** 현재 작업 브랜치를 `origin`에 자동 푸시(`--force-with-lease`)하고, `review_dir`과 `review_target`(`<레포명>/origin/<브랜치명>`, 예: `indentm/origin/my-branch-to-review`)을 반환한다. CI가 실패하면 푸시와 리뷰 요청이 차단된다.
   - 원격 푸시 없이 준비만 할 때는 `--no-push`를 붙인다.

2. Pado MCP(`pado`) 코드 리뷰 요청:
   - `list_profiles`로 프로필 목록을 조회해 코드 리뷰와 관련된 프로필(`profile_id`)을 선택한다.
   - `send_message`에 선택한 `profile_id`와 프롬프트를 전달한다. 프롬프트에는 `<레포명>/origin/<브랜치명>` 형식의 레포와 원격 브랜치(예: `indentm/origin/my-branch-to-review`), 해당 원격 브랜치로 체크아웃해서 코드 리뷰를 진행하라는 지시, 사용자의 원래 요청과 핵심 요구사항을 담는다.
   - 반환된 `session_id`로 `get_session(session_id)` 상태를 확인(`schedule` 활용, 셸 `sleep` 폴링 금지)해 `status`가 `idle`이 되면 `latest_reply`를 `<review_dir>/pado-review.md`에 저장한다.

3. 지적 검증, 반영, 완료 스탬프:
   - 리뷰 결과를 실제 코드와 대조해 타당한 지적은 사용자에게 되묻지 않고 스스로 판단해 바로 수정, `"$GIT_SCRIPTS/commit.sh"` 반영, 저장소 검증(린트, 포맷, 타입체크, 테스트) 재통과까지 진행한다. 근거가 틀리거나 환경 차이로 오탐인 지적은 기각한다.
   - 재리뷰가 필요하면 수정 커밋을 푸시한 뒤 같은 `session_id`로 `send_message`를 이어서 보내고, 확인이 끝날 때까지 자율적으로 반복한다.
   - 리뷰어 요구가 **사용자의 원래 지시나 의도와 충돌하거나, 원래 범위를 크게 벗어나는 구조 변경이 필요할 때만** 멈추고 충돌 지점과 선택지를 보고한다.
   - 검증이 끝나면 현재 `HEAD` SHA에 리뷰 완료 스탬프를 발급한다. 리뷰 이후 추가 수정 커밋으로 `HEAD`가 바뀌었으면 `review.sh complete`가 로컬 `ci`를 재실행하고, `HEAD`가 그대로면 `prep`에서 통과한 CI 결과를 그대로 사용한다.

```sh
"$GIT_SCRIPTS/review.sh" complete --dir "<review_dir>" --profile-id "<profile_id>" --session-id "<session_id>" --note "<검증 및 반영 요약>"
```

## 4. 원격 `origin/main` 머지 ([scripts/merge.sh](scripts/merge.sh))

```sh
"$GIT_SCRIPTS/merge.sh" --title "<변경 요약 제목>" --body "<배경과 변경 요약>"
```

- 리뷰 지적 검증과 필요한 수정 및 재리뷰를 마치고 완료 스탬프를 발급하면, 사용자가 머지 보류를 지시하지 않은 한 추가 확인 없이 바로 `merge.sh`로 `origin/main` 머지와 브랜치 정리까지 완료한다.
- 머지 커밋 제목은 `Merge <org>/<branch>` 형식(예: `Merge indentcorp/author/feature-name`)으로 자동 강제하며, `--title`과 `--body`는 머지 커밋 본문에 기록한다.
- 브랜치 제약과 `HEAD` 일치 리뷰 스탬프를 검증한 뒤 작업 브랜치를 `origin`에 푸시하고, GitHub Merges API(`POST /repos/{owner}/{repo}/merges`)로 `origin/main`에 서버 측 3-way 머지를 수행한다.
- 충돌(`409`)이 발생하면 `rebase.sh`로 충돌을 해소하고 재검증과 리뷰를 거친 뒤 다시 `merge.sh`를 실행한다.
- 성공하면 원격과 로컬 작업 브랜치를 정리하고 `origin/main` 참조를 갱신한다. 머지 완료 후 필요하면 워크트리 밖에서 `git worktree remove <worktree_path>`로 워크트리를 정리한다. `--no-push`이거나 비-GitHub 원격일 때는 로컬 `git merge --no-ff` 폴백을 사용한다.

## 5. 배포와 릴리즈 노트 ([scripts/deploy.sh](scripts/deploy.sh))

PR이 없으므로 릴리즈 노트는 `main`의 머지 커밋(`--merges --first-parent`)에서 추출한다.

```sh
"$GIT_SCRIPTS/deploy.sh" --notes-only
"$GIT_SCRIPTS/deploy.sh"
"$GIT_SCRIPTS/deploy.sh" --tag v1.2.3
```

- `main`과 `origin/main` 일치 여부, GitHub Actions CI 통과 여부를 검증한다. 전용 배포 스킬(`deploy` 등)이 있는 저장소는 해당 스킬을 우선 사용한다.
