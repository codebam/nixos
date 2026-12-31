#!/usr/bin/env python3
"""TinyASR (audio.cpp GGUF) transcription helper.

Used by the standalone tinyasr-dictate app and runnable on its own:

  tinyasr transcribe <wav> [--language en] [--out FILE]
  tinyasr dictate-live <pcm> <out> <stop-file> [--language en] [--interval 0.6]
  tinyasr model-path

The model is the tinyasr-en-ru-uk-q4_0.gguf pack downloaded with Pirate Face
(pf download atrezonator/TinyASR-GGUF) into the Hugging Face cache. TinyASR is
an offline recognizer with no native streaming mode, so live partials re-run
it over the growing 16 kHz mono s16le PCM buffer.
"""

from __future__ import annotations

import argparse
import glob
import os
import shutil
import subprocess
import sys
import tempfile
import time
import wave

SAMPLE_RATE = 16000
SAMPLE_WIDTH = 2
BYTES_PER_SECOND = SAMPLE_RATE * SAMPLE_WIDTH
DEFAULT_MODEL_FILE = "tinyasr-en-ru-uk-q4_0.gguf"
DEFAULT_LANGUAGE = "en"
DEFAULT_THREADS = 4
DEFAULT_INTERVAL = 0.6
DEFAULT_TIMEOUT = 120
_MODEL_GLOBS = (
    os.path.join(
        "~",
        ".cache",
        "huggingface",
        "hub",
        "models--atrezonator--TinyASR-GGUF",
        "snapshots",
        "*",
        DEFAULT_MODEL_FILE,
    ),
    os.path.join("~", ".local", "share", "tinyasr", "*.gguf"),
)


def find_model(configured: str = "") -> str:
    for candidate in (configured, os.environ.get("TINYASR_MODEL", "")):
        candidate = str(candidate or "").strip()
        if not candidate:
            continue
        expanded = os.path.expanduser(candidate)
        if os.path.isdir(expanded):
            expanded = os.path.join(expanded, DEFAULT_MODEL_FILE)
        if os.path.isfile(expanded):
            return expanded
    matches = []
    for pattern in _MODEL_GLOBS:
        matches.extend(glob.glob(os.path.expanduser(pattern)))
    matches = [m for m in matches if os.path.isfile(m)]
    if not matches:
        return ""
    matches.sort(key=lambda path: os.path.getmtime(path), reverse=True)
    return matches[0]


def find_binary(configured: str = "") -> str:
    configured = str(configured or os.environ.get("TINYASR_BINARY", "") or "").strip()
    if configured:
        if os.path.sep in configured:
            if os.path.isfile(configured) and os.access(configured, os.X_OK):
                return configured
        else:
            found = shutil.which(configured)
            if found:
                return found
    return shutil.which("audiocpp_cli") or ""


def write_wav(path: str, pcm: bytes) -> None:
    with wave.open(path, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(SAMPLE_WIDTH)
        wav.setframerate(SAMPLE_RATE)
        wav.writeframes(pcm)


def read_pcm_file(path: str) -> bytes:
    """Decode any audio file to 16 kHz mono s16le PCM (ffmpeg, or wav fallback)."""
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg:
        proc = subprocess.run(
            [
                ffmpeg,
                "-v",
                "error",
                "-i",
                path,
                "-vn",
                "-ac",
                "1",
                "-ar",
                str(SAMPLE_RATE),
                "-c:a",
                "pcm_s16le",
                "-f",
                "s16le",
                "-",
            ],
            capture_output=True,
            check=False,
            timeout=DEFAULT_TIMEOUT,
        )
        if proc.returncode == 0:
            return proc.stdout
        detail = proc.stderr.decode("utf-8", "replace").strip()
        raise RuntimeError(f"ffmpeg failed: {detail or proc.returncode}")
    with wave.open(path, "rb") as wav:
        if (
            wav.getnchannels() != 1
            or wav.getsampwidth() != SAMPLE_WIDTH
            or wav.getframerate() != SAMPLE_RATE
        ):
            raise RuntimeError("ffmpeg is required to resample non-16k-mono audio")
        return wav.readframes(wav.getnframes())


def transcribe_pcm(
    pcm: bytes,
    language: str = DEFAULT_LANGUAGE,
    *,
    binary: str = "",
    model: str = "",
    threads: int = DEFAULT_THREADS,
    timeout: int = DEFAULT_TIMEOUT,
) -> str:
    if len(pcm) < BYTES_PER_SECOND // 10:
        return ""
    exe = find_binary(binary)
    if not exe:
        raise RuntimeError("audiocpp_cli is not installed or not on PATH")
    gguf = find_model(model)
    if not gguf:
        raise RuntimeError(
            "TinyASR GGUF model not found; download it with: "
            "pf download atrezonator/TinyASR-GGUF --file tinyasr-en-ru-uk-q4_0.gguf"
        )
    with tempfile.TemporaryDirectory(prefix="tinyasr-") as work:
        wav_path = os.path.join(work, "in.wav")
        out_path = os.path.join(work, "transcript.txt")
        write_wav(wav_path, pcm)
        cmd = [
            exe,
            "--task",
            "asr",
            "--family",
            "tinyasr",
            "--model",
            gguf,
            "--backend",
            "cpu",
            "--threads",
            str(threads),
            "--audio",
            wav_path,
            "--language",
            language,
            "--text-out",
            out_path,
        ]
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            check=False,
            timeout=timeout,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout or "").strip()[-500:]
            raise RuntimeError(f"audiocpp_cli failed ({proc.returncode}): {detail}")
        with open(out_path, encoding="utf-8") as handle:
            return handle.read().strip()


def stable_prefix(text: str, hold_words: int = 2) -> str:
    """Text safe to type while speaking: all but the last few words."""
    words = text.split()
    if len(words) <= hold_words:
        return ""
    return " ".join(words[:-hold_words]) + " "


def notify(title: str, body: str) -> None:
    exe = shutil.which("notify-send")
    if exe:
        subprocess.run([exe, title, body], check=False)


def type_text(text: str) -> bool:
    if not text:
        return True
    data = text.encode("utf-8")
    wtype = shutil.which("wtype")
    if wtype and os.environ.get("WAYLAND_DISPLAY"):
        if subprocess.run([wtype, "-"], input=data, check=False).returncode == 0:
            return True
    ydotool = shutil.which("ydotool")
    if ydotool:
        proc = subprocess.run(
            [ydotool, "type", "-d", "1", "-H", "1", "-f", "-"],
            input=data,
            check=False,
        )
        if proc.returncode == 0:
            return True
        notify("Typing failed (ydotool); text is on the clipboard")
        return False
    notify("No typer available; text is on the clipboard")
    return False


def cmd_transcribe(args: argparse.Namespace) -> int:
    try:
        pcm = read_pcm_file(args.audio)
        text = transcribe_pcm(
            pcm,
            args.language,
            binary=args.binary,
            model=args.model,
            threads=args.threads,
            timeout=args.timeout,
        )
    except Exception as exc:  # health: allow BLE001 -- CLI boundary
        print(f"tinyasr: {exc}", file=sys.stderr)
        return 1
    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            handle.write(text)
    else:
        print(text)
    return 0


def cmd_dictate_live(args: argparse.Namespace) -> int:
    typed = ""
    last_run = 0.0
    last_bytes = 0
    reported_error = ""
    while not os.path.exists(args.stop):
        try:
            size = os.path.getsize(args.pcm)
        except OSError:
            time.sleep(0.05)
            continue
        now = time.monotonic()
        if (
            size >= BYTES_PER_SECOND // 2
            and now - last_run >= args.interval
            and size - last_bytes >= BYTES_PER_SECOND // 4
        ):
            last_run = now
            last_bytes = size
            try:
                with open(args.pcm, "rb") as handle:
                    pcm = handle.read()
                text = transcribe_pcm(
                    pcm,
                    args.language,
                    binary=args.binary,
                    model=args.model,
                    threads=args.threads,
                    timeout=args.timeout,
                )
            except Exception as exc:  # health: allow BLE001 -- keep recording alive
                message = str(exc)
                if message != reported_error:
                    reported_error = message
                    print(f"tinyasr: live partial failed: {message}", file=sys.stderr, flush=True)
                continue
            stable = stable_prefix(text)
            if stable.startswith(typed) and len(stable) > len(typed):
                delta = stable[len(typed) :]
                if args.no_type or type_text(delta):
                    typed = stable
        time.sleep(0.05)
    with open(args.pcm, "rb") as handle:
        pcm = handle.read()
    try:
        final = transcribe_pcm(
            pcm,
            args.language,
            binary=args.binary,
            model=args.model,
            threads=args.threads,
            timeout=args.timeout,
        )
    except Exception as exc:  # health: allow BLE001 -- CLI boundary
        print(f"tinyasr: final transcription failed: {exc}", file=sys.stderr, flush=True)
        notify("Dictation", f"Transcription failed: {exc}")
        return 1
    with open(args.out, "w", encoding="utf-8") as handle:
        handle.write(final)
    if final.startswith(typed):
        delta = final[len(typed) :]
    else:
        common = os.path.commonprefix([typed, final])
        delta = final[len(common) :]
    if delta and not args.no_type:
        type_text(delta)
    return 0


def cmd_model_path(_args: argparse.Namespace) -> int:
    print(find_model())
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(prog="tinyasr", description="Local TinyASR GGUF transcription")
    sub = parser.add_subparsers(dest="command", required=True)

    def add_common(p: argparse.ArgumentParser) -> None:
        p.add_argument("--language", default=os.environ.get("TINYASR_LANGUAGE", DEFAULT_LANGUAGE))
        p.add_argument("--binary", default=os.environ.get("TINYASR_BINARY", ""))
        p.add_argument("--model", default=os.environ.get("TINYASR_MODEL", ""))
        p.add_argument("--threads", type=int, default=int(os.environ.get("TINYASR_THREADS", DEFAULT_THREADS)))
        p.add_argument("--timeout", type=int, default=DEFAULT_TIMEOUT)

    p_transcribe = sub.add_parser("transcribe", help="transcribe an audio file")
    p_transcribe.add_argument("audio")
    p_transcribe.add_argument("--out")
    add_common(p_transcribe)
    p_transcribe.set_defaults(func=cmd_transcribe)

    p_live = sub.add_parser("dictate-live", help="live-transcribe growing raw PCM and type it")
    p_live.add_argument("pcm")
    p_live.add_argument("out")
    p_live.add_argument("stop")
    p_live.add_argument("--interval", type=float, default=DEFAULT_INTERVAL)
    p_live.add_argument("--no-type", action="store_true")
    add_common(p_live)
    p_live.set_defaults(func=cmd_dictate_live)

    p_model = sub.add_parser("model-path", help="print the resolved TinyASR GGUF path")
    p_model.set_defaults(func=cmd_model_path)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
