"""Hermes Agent transcription provider backed by local audio.cpp TinyASR.

Registers as ``tinyasr`` via :meth:`PluginContext.register_transcription_provider`.
The model is the ``tinyasr-en-ru-uk-q4_0.gguf`` pack fetched with Pirate Face
(``pf download atrezonator/TinyASR-GGUF``) into the Hugging Face cache.
Batch transcription runs ``audiocpp_cli`` once over the recording; live
transcription re-runs it incrementally over the growing 16 kHz PCM buffer so
Hermes can render partial text while the user is still speaking (TinyASR has
no native streaming mode, so partials come from the offline model).
"""

from __future__ import annotations

import glob
import os
import shutil
import subprocess
import tempfile
import threading
import time
import wave
from typing import Any, Optional

from agent.transcription_provider import TranscriptionProvider, TranscriptionStreamSession

PROVIDER_NAME = "tinyasr"
DEFAULT_MODEL_FILE = "tinyasr-en-ru-uk-q4_0.gguf"
DEFAULT_LANGUAGE = "en"
DEFAULT_THREADS = 4
DEFAULT_INTERVAL = 0.6
DEFAULT_TIMEOUT = 120
FFMPEG_TIMEOUT = 120
SAMPLE_RATE = 16000
SAMPLE_WIDTH = 2
BYTES_PER_SECOND = SAMPLE_RATE * SAMPLE_WIDTH
_DEFAULT_BINARY = "audiocpp_cli"
# ffmpeg needs PATH to resolve any helpers; SYSTEMROOT keeps Windows builds working.
_FFMPEG_ENV_ALLOWLIST = ("PATH", "SYSTEMROOT")
# Pirate Face downloads Kiwix/HF models into the Hugging Face cache. Allow a
# stable local-dir copy as a fallback so a host can place the GGUF anywhere.
_MODEL_CANDIDATE_GLOBS = (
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


def _error(message: str) -> dict[str, Any]:
    return {
        "success": False,
        "transcript": "",
        "provider": PROVIDER_NAME,
        "error": message,
    }


def _ok(transcript: str) -> dict[str, Any]:
    return {
        "success": True,
        "transcript": transcript,
        "provider": PROVIDER_NAME,
    }


def _find_model_file(configured: str = "") -> str:
    """Resolve the TinyASR GGUF: explicit path, then env, then cached downloads."""
    for candidate in (configured, os.environ.get("TINYASR_MODEL", "")):
        candidate = str(candidate or "").strip()
        if not candidate:
            continue
        expanded = os.path.expanduser(candidate)
        if os.path.isdir(expanded):
            expanded = os.path.join(expanded, DEFAULT_MODEL_FILE)
        if os.path.isfile(expanded):
            return expanded
    matches: list[str] = []
    for pattern in _MODEL_CANDIDATE_GLOBS:
        matches.extend(glob.glob(os.path.expanduser(pattern)))
    matches = [m for m in matches if os.path.isfile(m)]
    if not matches:
        return ""
    matches.sort(key=lambda path: os.path.getmtime(path), reverse=True)
    return matches[0]


def _write_wav(path: str, pcm: bytes) -> None:
    with wave.open(path, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(SAMPLE_WIDTH)
        wav.setframerate(SAMPLE_RATE)
        wav.writeframes(pcm)


class TinyAsrTranscriptionProvider(TranscriptionProvider):
    """Local TinyASR GGUF transcription through audio.cpp's ``audiocpp_cli``."""

    def __init__(self, ctx: Any = None) -> None:
        self._ctx = ctx

    @property
    def name(self) -> str:
        return PROVIDER_NAME

    @property
    def display_name(self) -> str:
        return "TinyASR (local GGUF)"

    def _setting(self, key: str, default: Any) -> Any:
        if self._ctx is None:
            return default
        try:
            value = self._ctx.get_config(key, default)
        except Exception:
            return default
        return default if value is None else value

    def _resolve_binary(self) -> str:
        configured = str(self._setting("binary", _DEFAULT_BINARY) or _DEFAULT_BINARY).strip()
        if os.path.sep in configured:
            path = os.path.expanduser(configured)
            return path if os.path.isfile(path) and os.access(path, os.X_OK) else ""
        return shutil.which(configured) or ""

    def _resolve_model(self) -> str:
        return _find_model_file(str(self._setting("model_path", "") or ""))

    def _threads(self) -> int:
        try:
            return max(1, int(self._setting("threads", DEFAULT_THREADS)))
        except (TypeError, ValueError):
            return DEFAULT_THREADS

    def _timeout(self) -> int:
        try:
            return max(1, int(self._setting("timeout", DEFAULT_TIMEOUT)))
        except (TypeError, ValueError):
            return DEFAULT_TIMEOUT

    def _language(self, language: Optional[str]) -> str:
        chosen = str(language or "").strip()
        if chosen:
            return chosen
        return str(self._setting("language", DEFAULT_LANGUAGE) or DEFAULT_LANGUAGE).strip()

    def get_setup_schema(self) -> dict[str, Any]:
        return {
            "name": self.display_name,
            "badge": "local",
            "tag": "Local GGUF STT with live transcription (audio.cpp TinyASR)",
            "env_vars": [],
        }

    def list_models(self) -> list[dict[str, Any]]:
        return [
            {
                "id": "tinyasr-en-ru-uk-q4_0",
                "display": "TinyASR en-ru-uk Q4_0 (local, 42.7 MB)",
                "cost": "free (local CPU)",
            }
        ]

    def default_model(self) -> str:
        return "tinyasr-en-ru-uk-q4_0"

    def is_available(self) -> bool:
        try:
            return bool(self._resolve_binary()) and bool(self._resolve_model())
        except Exception:
            return False

    def _transcode_to_wav(self, input_path: str, wav_path: str, ffmpeg_bin: str) -> None:
        env = {key: os.environ[key] for key in _FFMPEG_ENV_ALLOWLIST if key in os.environ}
        try:
            proc = subprocess.run(
                [
                    ffmpeg_bin,
                    "-y",
                    "-v",
                    "error",
                    "-i",
                    input_path,
                    "-vn",
                    "-ac",
                    "1",
                    "-ar",
                    str(SAMPLE_RATE),
                    "-c:a",
                    "pcm_s16le",
                    wav_path,
                ],
                capture_output=True,
                text=True,
                check=False,
                timeout=FFMPEG_TIMEOUT,
                env=env,
            )
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError(f"ffmpeg timed out after {FFMPEG_TIMEOUT}s") from exc
        if proc.returncode != 0:
            detail = (proc.stderr or "").strip() or f"exit {proc.returncode}"
            raise RuntimeError(f"ffmpeg failed: {detail}")

    def _transcribe_wav(self, wav_path: str, language: str) -> dict[str, Any]:
        binary = self._resolve_binary()
        if not binary:
            return _error("audiocpp_cli (audio.cpp) is not installed or not on PATH")
        model = self._resolve_model()
        if not model:
            return _error(
                "TinyASR GGUF model not found; download it with: "
                "pf download atrezonator/TinyASR-GGUF --file tinyasr-en-ru-uk-q4_0.gguf"
            )
        timeout = self._timeout()
        with tempfile.TemporaryDirectory(prefix="tinyasr-out-") as work:
            out_path = os.path.join(work, "transcript.txt")
            cmd = [
                binary,
                "--task",
                "asr",
                "--family",
                "tinyasr",
                "--model",
                model,
                "--backend",
                "cpu",
                "--threads",
                str(self._threads()),
                "--audio",
                wav_path,
                "--language",
                language,
                "--text-out",
                out_path,
            ]
            try:
                proc = subprocess.run(
                    cmd,
                    capture_output=True,
                    text=True,
                    check=False,
                    timeout=timeout,
                )
            except subprocess.TimeoutExpired:
                return _error(f"TinyASR timed out after {timeout}s")
            if proc.returncode != 0:
                detail = (proc.stderr or proc.stdout or "").strip()[-500:] or f"exit {proc.returncode}"
                return _error(f"audiocpp_cli failed: {detail}")
            try:
                with open(out_path, encoding="utf-8") as handle:
                    text = handle.read().strip()
            except OSError as exc:
                return _error(f"could not read TinyASR transcript: {exc}")
            return _ok(text)

    def transcribe(
        self,
        file_path: str,
        *,
        model: Optional[str] = None,
        language: Optional[str] = None,
        **extra: Any,
    ) -> dict[str, Any]:
        del model, extra  # one local model; options are not used by TinyASR
        try:
            ffmpeg_bin = shutil.which("ffmpeg")
            if not ffmpeg_bin:
                return _error("ffmpeg is not installed or not on PATH")
            with tempfile.TemporaryDirectory(prefix="tinyasr-") as work:
                wav_path = os.path.join(work, "in.wav")
                self._transcode_to_wav(file_path, wav_path, ffmpeg_bin)
                return self._transcribe_wav(wav_path, self._language(language))
        except Exception as exc:
            return _error(f"{type(exc).__name__}: {exc}")

    @property
    def streaming_capable(self) -> bool:
        return True

    def open_stream_session(
        self,
        *,
        language: Optional[str] = None,
        prompt: Optional[str] = None,
    ) -> TranscriptionStreamSession:
        return TinyAsrStreamSession(self, self._language(language), prompt)


class TinyAsrStreamSession(TranscriptionStreamSession):
    """Live 16 kHz PCM buffer; partials re-run TinyASR over the growing buffer."""

    def __init__(
        self,
        provider: TinyAsrTranscriptionProvider,
        language: str,
        prompt: Optional[str] = None,
    ) -> None:
        self._provider = provider
        self._language = language
        self._prompt = prompt
        self._lock = threading.Lock()
        self._pcm = bytearray()
        self._partial = ""
        self._last_run = 0.0
        self._last_bytes = 0
        # Partial inference runs in its own thread so the host's audio worker
        # never blocks on a subprocess and can drain its PCM queue immediately
        # when the utterance ends (finalize has a fixed 20 s budget).
        self._stop = threading.Event()
        self._worker: Optional[threading.Thread] = None

    def push_audio(self, chunk: bytes) -> None:
        if not chunk:
            return
        with self._lock:
            self._pcm.extend(chunk)
            if self._worker is None:
                self._worker = threading.Thread(
                    target=self._partial_loop,
                    name="tinyasr-live-partial",
                    daemon=True,
                )
                self._worker.start()

    def _transcribe_pcm(self, pcm: bytes) -> dict[str, Any]:
        try:
            with tempfile.TemporaryDirectory(prefix="tinyasr-live-") as work:
                wav_path = os.path.join(work, "in.wav")
                _write_wav(wav_path, pcm)
                return self._provider._transcribe_wav(wav_path, self._language)
        except Exception as exc:
            return _error(f"{type(exc).__name__}: {exc}")

    def _interval(self, duration: float) -> float:
        try:
            base_interval = float(self._provider._setting("interval", DEFAULT_INTERVAL))
        except (TypeError, ValueError):
            base_interval = DEFAULT_INTERVAL
        # Keep CPU bounded on long dictations: long buffers get re-run less often.
        return max(base_interval, duration / 10.0)

    def _partial_loop(self) -> None:
        while not self._stop.wait(0.05):
            with self._lock:
                data = bytes(self._pcm)
            if len(data) < BYTES_PER_SECOND // 4:  # less than 0.25 s of audio
                continue
            if len(data) - self._last_bytes < BYTES_PER_SECOND // 4:
                continue
            now = time.monotonic()
            duration = len(data) / BYTES_PER_SECOND
            if now - self._last_run < self._interval(duration):
                continue
            self._last_run = now
            self._last_bytes = len(data)
            result = self._transcribe_pcm(data)
            if result.get("success") and result.get("transcript"):
                with self._lock:
                    self._partial = str(result["transcript"])

    def partial_transcript(self) -> str:
        with self._lock:
            return self._partial

    def finalize(self) -> dict[str, Any]:
        self._stop.set()
        with self._lock:
            data = bytes(self._pcm)
        if len(data) < BYTES_PER_SECOND // 10:  # less than 0.1 s: nothing said
            return _ok("")
        return self._transcribe_pcm(data)


def register(ctx: Any) -> None:
    """Register the TinyASR transcription provider plugin."""
    ctx.register_transcription_provider(TinyAsrTranscriptionProvider(ctx))
