---
name: meeting-note-transcribe
description: 음성 녹음 파일(.qta, .m4a, .mp3, .wav 등)을 Soniox REST API v1(stt-async-v6, 화자 분리)으로 전사해 레포의 docs/meeting-notes/YYYYMMDD/ 양식에 맞춰 회의록을 작성할 때 사용한다. 미팅노트 전사, 녹음 파일 회의록 정리 요청에 적용한다.
---

# 미팅노트 전사 (Soniox)

음성 녹음 파일을 Soniox `stt-async-v6`로 화자 분리 전사하고, 레포의 `docs/meeting-notes/YYYYMMDD/` 양식에 맞춰 회의록 마크다운을 작성한다.

## 사전 확인

- `SONIOX_API_KEY` 환경변수 설정 여부
- `ffmpeg`, `ffprobe`, `curl`, `python3` 가용성

## 1. 전사 실행

```bash
python3 scripts/transcribe.py "<오디오_파일_경로>" [--out-dir "<출력_디렉터리>"] [--model stt-async-v6] [--languages ko,en]
```

- `.qta` 등 다중 스트림 컨테이너는 `scripts/transcribe.py`가 Stream 0(오디오)을 무손실 `.m4a`로 자동 추출해 업로드한다. (공간음향 `apac` 등 대용량 부가 스트림 제외)
- 출력 디렉터리를 생략하면 임시 디렉터리를 만들어 사용한다. 레포 안에 임시 오디오나 JSON 원본을 남기지 않는다.
- 실행이 끝나면 원격 Soniox 임시 파일을 자동 삭제하고 아래 파일을 생성한다.
  - `meta.json`: `date_ymd`, `start_hhmm` (KST 기준), `duration_text`, `speakers`, `audio_used`
  - `soniox_transcript.json`: Soniox 원본 응답 JSON
  - `transcript.md`: `[MM:SS] 화자 N: ...` 형식 1차 전사본

## 2. 화자 보정 및 내용 정리

- `transcript.md` 전체를 읽고, 캘린더 일정이나 대화 문맥으로 참석자 이름을 확인한다.
- Soniox 자동 화자 분리에서 화자 번호가 중간 교차되거나 병합된 구간은 문맥 기준으로 보정하고, 메타데이터(`참석자:`)에 보정 범위와 한계를 함께 적는다.
- 회의 종료 후 배경 소음으로 발생한 STT 반복 환각 구간은 제외하고 메타데이터에 남긴다.
- 핵심 결정 사항, 액션 플랜(담당자 포함), 주제별 요약을 정리한다.

## 3. 레포 회의록 작성

경로 규칙: `<레포>/docs/meeting-notes/YYYYMMDD/HHMM-<작성자>-<주제-슬러그>.md` (`YYYYMMDD`, `HHMM`은 `meta.json`의 KST 녹음 시작 시각 기준)

기존 회의록 양식을 따른다.

```markdown
# <회의 제목>

- 날짜: YYYY-MM-DD
- 녹음: `<원본 파일명>` (<길이>, Soniox `stt-async-v6` 전사)
- 참석자: <이름 목록 및 화자 보정/제외 구간 안내>

## 핵심

<1문단 핵심 요약>

## 액션 플랜

- [ ] <액션 아이템> (<담당자>)

## 요약

### 1. <주제>

- **<소항목>**: <내용>

## 전문

[00:00] <화자>: <발화 내용>
```

- 가운뎃점(U+00B7)은 사용하지 않는다. 나열에는 쉼표와 공백을 쓴다.
- 파일 작성 후 `bun run format:check` 등 레포 포맷 검사가 있으면 통과를 확인한다.

## 4. 커밋 및 머지 주의사항

- 긴 회의 전사본은 100줄을 크게 넘기므로 `git` 스킬(`commit.sh` 100줄 제한)을 사용할 때는 `.gitattributes`에 와일드카드가 아니라 **해당 회의록 파일의 정확한 경로만** `linguist-generated=true`로 추가한다.
- 커밋 전에 `git check-attr linguist-generated -- "<회의록 경로>"` 출력이 `true`인지 확인한다. (macOS NFD/NFC 파일명 인코딩 차이 주의)
