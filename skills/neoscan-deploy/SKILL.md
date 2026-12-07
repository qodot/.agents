---
name: neoscan-deploy
description: Neoscan 운영 배포 요청에 사용한다. indentcorp/neoscan 저장소의 .github/scripts/deploy.sh 스크립트를 실행해 드래프트 릴리즈 공유, 운영 배포 워크플로 실행, 완료 추적과 릴리즈 링크 갱신까지 수행한다.
---

# Neoscan 운영 배포

Neoscan 운영 배포는 수동으로 단계를 쪼개 실행하지 않고 `indentcorp/neoscan` 저장소의 `.github/scripts/deploy.sh`를 실행한다.

## 실행 절차

1. 로컬 `neoscan` 저장소(`/Users/qodot/workspace/indent/neoscan`)에서 최신 `origin/main`의 `.github/scripts/deploy.sh`를 실행한다. 로컬 작업 트리가 뒤처져 있으면 `git fetch origin main` 후 최신 스크립트를 사용한다.
2. 산나비 앱 인증 환경에서는 `DEPLOY_GH_CMD`로 `gh_sanabi` 래퍼를 넘겨 실행한다.

```sh
DEPLOY_GH_CMD="/Users/qodot/.agents/skills/gh-sanabi/scripts/gh_sanabi indentcorp/neoscan" \
  /Users/qodot/workspace/indent/neoscan/.github/scripts/deploy.sh
```

3. 스크립트가 수행하는 항목:
   - 최신 `main` SHA, 최신 운영 배포 SHA, 진행 중인 `workflow_dispatch` 실행 확인
   - `neoscan@upcoming` 드래프트 검증
   - `#release-notice`(`C04ABEMS4PQ`) 채널 확인 및 배포 전 공유
   - `deploy.yml` `workflow_dispatch` 실행 및 run ID, SHA 대조, 스레드 시작 알림
   - CI, 빌드, 마이그레이션, Terraform 적용(`계획과 적용`), 릴리즈 발행까지 완료 추적
   - 성공 시 스레드 완료 알림과 원본 메시지의 발행 릴리즈 링크 갱신, 실패 시 실패 단계와 링크 보고
4. 스크립트 종료 코드가 `0`일 때만 운영 배포 완료로 보고한다. `push` 워크플로 성공이나 PR 머지를 운영 배포 완료로 보고하지 않는다.
5. 배포 요청만으로 PR 머지, 피처 플래그 변경, 캠페인 추적 실행을 함께 수행하지 않는다.
