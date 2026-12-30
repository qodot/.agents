#!/usr/bin/env python3
import argparse
import datetime
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

BASE = "https://api.soniox.com/v1"
KST = datetime.timezone(datetime.timedelta(hours=9))


def api_request(api_key: str, method: str, path: str, body: dict | None = None) -> dict:
    url = f"{BASE}{path}"
    data = json.dumps(body).encode("utf-8") if body is not None else None
    headers = {"Authorization": f"Bearer {api_key}"}
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            raw = resp.read().decode("utf-8")
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        err_body = e.read().decode("utf-8", errors="replace")
        print(f"HTTP {e.code} on {method} {path}: {err_body}", file=sys.stderr)
        raise


def probe_media(path: str) -> dict:
    proc = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_format",
            "-show_streams",
            "-print_format",
            "json",
            path,
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    info = json.loads(proc.stdout)
    fmt = info.get("format", {})
    streams = info.get("streams", [])
    duration_sec = float(fmt.get("duration") or 0.0)
    creation_time = (fmt.get("tags") or {}).get("creation_time")
    if not creation_time:
        for s in streams:
            ct = (s.get("tags") or {}).get("creation_time")
            if ct:
                creation_time = ct
                break

    if creation_time:
        dt = datetime.datetime.fromisoformat(creation_time.replace("Z", "+00:00")).astimezone(KST)
    else:
        dt = datetime.datetime.fromtimestamp(os.path.getmtime(path), tz=KST)

    total_sec = int(round(duration_sec))
    h, rem = divmod(total_sec, 3600)
    m, s = divmod(rem, 60)
    if h > 0:
        duration_text = f"{h}시간 {m}분 {s}초"
    else:
        duration_text = f"{m}분 {s}초"

    audio_streams = [s for s in streams if s.get("codec_type") == "audio"]
    needs_extract = (
        path.lower().endswith(".qta")
        or len(audio_streams) > 1
        or len(streams) > 1
    )

    return {
        "duration_sec": duration_sec,
        "duration_text": duration_text,
        "date_ymd": dt.strftime("%Y%m%d"),
        "date_iso": dt.strftime("%Y-%m-%d"),
        "start_hhmm": dt.strftime("%H%M"),
        "creation_time_kst": dt.isoformat(),
        "stream_count": len(streams),
        "audio_stream_count": len(audio_streams),
        "needs_extract": needs_extract,
    }


def extract_primary_audio(src: str, dst: str) -> str:
    print(f"[extract] Extracting stream 0:a:0 -> {dst}", flush=True)
    subprocess.run(
        ["ffmpeg", "-y", "-i", src, "-map", "0:a:0", "-c:a", "copy", dst],
        check=True,
        capture_output=True,
        text=True,
    )
    return dst


def upload_file(api_key: str, path: str) -> str:
    print(f"[1/4] Uploading {path}...", flush=True)
    proc = subprocess.run(
        [
            "curl",
            "-sS",
            "-w",
            "\n%{http_code}",
            "-X",
            "POST",
            f"{BASE}/files",
            "-H",
            f"Authorization: Bearer {api_key}",
            "-F",
            f"file=@{path}",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    body_text, _, code_str = proc.stdout.rpartition("\n")
    status_code = int(code_str.strip()) if code_str.strip().isdigit() else 0
    if status_code < 200 or status_code >= 300:
        raise RuntimeError(f"Upload failed HTTP {status_code}: {body_text}")
    data = json.loads(body_text)
    file_id = data["id"]
    print(f"Uploaded file_id={file_id} size={data.get('size')}", flush=True)
    return file_id


def format_ms(ms: int | float | None) -> str:
    if ms is None:
        return "00:00"
    total_sec = int(ms // 1000)
    h, rem = divmod(total_sec, 3600)
    m, s = divmod(rem, 60)
    if h > 0:
        return f"{h:02d}:{m:02d}:{s:02d}"
    return f"{m:02d}:{s:02d}"


def build_markdown(transcript_data: dict) -> str:
    tokens = transcript_data.get("tokens") or []
    if not tokens:
        text = (transcript_data.get("text") or "").replace("\u00b7", ", ")
        return f"[00:00] {text.strip()}\n"

    segments: list[tuple[str, int, list[str]]] = []
    cur_speaker: str | None = None
    cur_start = 0
    cur_texts: list[str] = []
    prev_end: int | None = None

    for tok in tokens:
        tok_text = tok.get("text", "")
        if not tok_text:
            continue
        speaker = str(tok.get("speaker") or "?")
        start_ms = tok.get("start_ms")
        end_ms = tok.get("end_ms")
        if start_ms is None:
            start_ms = prev_end or 0

        should_break = False
        if cur_speaker is None:
            should_break = True
        elif speaker != cur_speaker:
            should_break = True
        elif prev_end is not None and start_ms - prev_end > 4000 and len("".join(cur_texts)) > 80:
            should_break = True
        elif len("".join(cur_texts)) > 450 and cur_texts and cur_texts[-1].rstrip().endswith((".", "?", "!", "다", "요", "죠")):
            should_break = True

        if should_break:
            if cur_speaker is not None and cur_texts:
                segments.append((cur_speaker, cur_start, cur_texts))
            cur_speaker = speaker
            cur_start = int(start_ms)
            cur_texts = [tok_text]
        else:
            cur_texts.append(tok_text)

        prev_end = int(end_ms) if end_ms is not None else int(start_ms)

    if cur_speaker is not None and cur_texts:
        segments.append((cur_speaker, cur_start, cur_texts))

    lines: list[str] = []
    for spk, st, parts in segments:
        body = "".join(parts).strip().replace("\u00b7", ", ")
        if not body:
            continue
        label = f"화자 {spk}" if spk != "?" else "화자 미상"
        lines.append(f"[{format_ms(st)}] {label}: {body}")

    return "\n\n".join(lines) + "\n"


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Transcribe an audio file using Soniox REST API v1 with speaker diarization."
    )
    parser.add_argument("audio_path", help="Path to the input audio file (.qta, .m4a, .mp3, .wav, etc.)")
    parser.add_argument("--out-dir", help="Directory to save transcript.md, soniox_transcript.json, and meta.json")
    parser.add_argument("--model", default="stt-async-v6", help="Soniox async model ID (default: stt-async-v6)")
    parser.add_argument("--languages", default="ko,en", help="Comma-separated language hints (default: ko,en)")
    parser.add_argument("--poll-interval", type=int, default=5, help="Polling interval in seconds (default: 5)")
    parser.add_argument("--keep-remote-file", action="store_true", help="Do not delete uploaded file on Soniox")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    api_key = os.environ.get("SONIOX_API_KEY")
    if not api_key:
        print("ERROR: SONIOX_API_KEY is not set", file=sys.stderr)
        sys.exit(1)

    audio_path = os.path.abspath(os.path.expanduser(args.audio_path))
    if not os.path.isfile(audio_path):
        print(f"ERROR: file not found: {audio_path}", file=sys.stderr)
        sys.exit(1)

    out_dir = os.path.abspath(os.path.expanduser(args.out_dir)) if args.out_dir else tempfile.mkdtemp(prefix="soniox-note-")
    os.makedirs(out_dir, exist_ok=True)

    meta = probe_media(audio_path)
    upload_path = audio_path
    if meta["needs_extract"]:
        upload_path = extract_primary_audio(audio_path, os.path.join(out_dir, "extracted.m4a"))

    languages = [x.strip() for x in args.languages.split(",") if x.strip()]
    file_id = upload_file(api_key, upload_path)
    try:
        print(f"[2/4] Creating transcription job ({args.model})...", flush=True)
        job = api_request(
            api_key,
            "POST",
            "/transcriptions",
            {
                "model": args.model,
                "file_id": file_id,
                "enable_speaker_diarization": True,
                "language_hints": languages,
            },
        )
        tid = job["id"]
        print(f"Created transcription_id={tid} status={job.get('status')}", flush=True)

        print("[3/4] Polling status...", flush=True)
        start_time = time.time()
        while True:
            st = api_request(api_key, "GET", f"/transcriptions/{tid}")
            status = st.get("status")
            elapsed = int(time.time() - start_time)
            print(f"  [{elapsed}s] status={status}", flush=True)
            if status == "completed":
                break
            if status == "error":
                print(f"ERROR: {json.dumps(st, ensure_ascii=False)}", file=sys.stderr)
                sys.exit(1)
            time.sleep(args.poll_interval)

        print("[4/4] Fetching transcript...", flush=True)
        transcript = api_request(api_key, "GET", f"/transcriptions/{tid}/transcript")
        raw_json_path = os.path.join(out_dir, "soniox_transcript.json")
        md_path = os.path.join(out_dir, "transcript.md")
        meta_path = os.path.join(out_dir, "meta.json")

        with open(raw_json_path, "w", encoding="utf-8") as f:
            json.dump(transcript, f, ensure_ascii=False, indent=2)

        md = build_markdown(transcript)
        with open(md_path, "w", encoding="utf-8") as f:
            f.write(md)

        speakers = sorted({str(t.get("speaker") or "?") for t in (transcript.get("tokens") or [])})
        meta_out = {
            **meta,
            "source_file": audio_path,
            "audio_used": upload_path,
            "model": args.model,
            "languages": languages,
            "transcription_id": tid,
            "speakers": speakers,
            "token_count": len(transcript.get("tokens") or []),
            "transcript_md": md_path,
            "raw_json": raw_json_path,
        }
        with open(meta_path, "w", encoding="utf-8") as f:
            json.dump(meta_out, f, ensure_ascii=False, indent=2)

        print(json.dumps(meta_out, ensure_ascii=False, indent=2), flush=True)
    finally:
        if not args.keep_remote_file:
            try:
                api_request(api_key, "DELETE", f"/files/{file_id}")
                print(f"Deleted temp file_id={file_id}", flush=True)
            except Exception as e:
                print(f"WARN: failed to delete temp file_id={file_id}: {e}", flush=True)


if __name__ == "__main__":
    main()
