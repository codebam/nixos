#!/usr/bin/env python3
"""Subprocess-per-model OpenAI-compatible router for ExLlamaV3 (ROCm).

Runs a single HTTP endpoint (:3953) that lists all configured models in
GET /v1/models and transparently starts/stops a child `exl3-server` process
on a loopback backend port when requests switch models or call
POST /v1/models/load and POST /v1/models/unload.

Subprocess isolation guarantees 100% kernel VRAM reclamation on model switch
and avoids native ROCm/HIP allocator fragmentation or unload SIGSEGVs.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import secrets
import signal
import sys
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

import httpx
import uvicorn
from fastapi import FastAPI, HTTPException, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import HTMLResponse, JSONResponse, StreamingResponse


class ModelManager:
    def __init__(
        self,
        exl3_bin: str,
        models: dict[str, dict[str, Any]],
        backend_host: str,
        backend_port: int,
        key_file: str | None,
        default_model: str | None,
        idle_unload_sec: int,
    ) -> None:
        self.exl3_bin = exl3_bin
        self.models = models
        self.backend_host = backend_host
        self.backend_port = backend_port
        self.backend_url = f"http://{backend_host}:{backend_port}"
        self.key_file = key_file
        self.api_key = self._read_key(key_file)
        self.default_model = default_model
        self.idle_unload_sec = idle_unload_sec

        self.active_model: str | None = None
        self.loading_model: str | None = None
        self.proc: asyncio.subprocess.Process | None = None
        self.last_used: float = time.monotonic()

        self._switch_lock = asyncio.Lock()
        self._inflight = 0
        self._no_inflight = asyncio.Event()
        self._no_inflight.set()
        self._idle_task: asyncio.Task | None = None
        self._preload_task: asyncio.Task | None = None

        self.http = httpx.AsyncClient(
            base_url=self.backend_url,
            timeout=httpx.Timeout(connect=10.0, read=None, write=60.0, pool=None),
        )

    @staticmethod
    def _read_key(key_file: str | None) -> str | None:
        if not key_file:
            return None
        return Path(key_file).read_text(encoding="utf-8").strip() or None

    def check_auth(self, request: Request) -> None:
        if not self.api_key:
            raise HTTPException(status_code=503, detail="API key not configured")
        auth = request.headers.get("authorization", "")
        bearer = auth[7:] if auth.startswith("Bearer ") else ""
        provided = request.headers.get("x-api-key", "")
        key = self.api_key.encode("utf-8")
        if bearer and secrets.compare_digest(bearer.encode("utf-8"), key):
            return
        if provided and secrets.compare_digest(provided.encode("utf-8"), key):
            return
        raise HTTPException(status_code=401, detail="Invalid or missing API key")

    def _is_alive(self) -> bool:
        return self.proc is not None and self.proc.returncode is None

    def _backend_headers(self) -> dict[str, str]:
        if self.api_key:
            return {"Authorization": f"Bearer {self.api_key}"}
        return {}

    async def start_background(self) -> None:
        if self.idle_unload_sec > 0:
            self._idle_task = asyncio.create_task(self._idle_watcher())
        if self.default_model and self.default_model in self.models:
            model_path = self.models[self.default_model].get("path")
            if not model_path or Path(model_path).is_dir():
                self._preload_task = asyncio.create_task(self._preload_default())

    async def _preload_default(self) -> None:
        assert self.default_model is not None
        try:
            print(f" -- [router] Preloading default model: {self.default_model}", flush=True)
            await self.ensure_loaded(self.default_model)
        except Exception as exc:
            print(f" -- [router] Default preload failed ({self.default_model}): {exc}", flush=True)

    async def _idle_watcher(self) -> None:
        while True:
            await asyncio.sleep(15)
            if (
                self._is_alive()
                and self._inflight == 0
                and (time.monotonic() - self.last_used) >= self.idle_unload_sec
            ):
                print(
                    f" -- [router] Idle timeout ({self.idle_unload_sec}s) reached; unloading {self.active_model}",
                    flush=True,
                )
                await self.unload()

    async def _stop_proc(self) -> None:
        if self.proc is None:
            self.active_model = None
            return
        proc = self.proc
        old_model = self.active_model
        if proc.returncode is None:
            print(f" -- [router] Unloading {old_model} (pid {proc.pid})...", flush=True)
            try:
                proc.terminate()
            except ProcessLookupError:
                pass
            try:
                await asyncio.wait_for(proc.wait(), timeout=10.0)
            except asyncio.TimeoutError:
                print(f" -- [router] SIGKILL {old_model} (pid {proc.pid})", flush=True)
                try:
                    proc.kill()
                except ProcessLookupError:
                    pass
                await proc.wait()
        self.proc = None
        self.active_model = None
        print(f" -- [router] Unloaded {old_model}", flush=True)

    async def unload(self, force: bool = False) -> dict[str, Any]:
        async with self._switch_lock:
            if not force:
                await self._no_inflight.wait()
            prev = self.active_model
            await self._stop_proc()
            return {"status": "unloaded", "previous_model": prev}

    async def ensure_loaded(self, model_id: str, *, pin: bool = False) -> None:
        if model_id not in self.models:
            raise HTTPException(
                status_code=404,
                detail=f"Unknown model '{model_id}'. Available: {sorted(self.models.keys())}",
            )

        if not pin and self.active_model == model_id and self._is_alive():
            self.last_used = time.monotonic()
            return

        async with self._switch_lock:
            if self.active_model == model_id and self._is_alive():
                if pin:
                    self.acquire_inflight()
                self.last_used = time.monotonic()
                return

            spec = self.models[model_id]
            model_path = spec.get("path")
            if model_path and not Path(model_path).is_dir():
                raise HTTPException(
                    status_code=503,
                    detail=f"Model directory not found for '{model_id}': {model_path}",
                )

            await self._no_inflight.wait()
            if self.proc is not None:
                await self._stop_proc()

            cmd = [
                self.exl3_bin,
                "-smn",
                model_id,
                "-host",
                self.backend_host,
                "-port",
                str(self.backend_port),
            ]
            if self.key_file:
                cmd += ["-keyf", self.key_file]
            if model_path:
                cmd += ["-m", model_path]
            cmd += [str(a) for a in spec.get("args", [])]

            self.loading_model = model_id
            print(f" -- [router] Starting {model_id} on {self.backend_url}", flush=True)
            proc = await asyncio.create_subprocess_exec(
                *cmd,
                stdin=asyncio.subprocess.DEVNULL,
                stdout=None,
                stderr=None,
            )
            self.proc = proc

            try:
                await self._wait_ready(proc, model_id)
                self.active_model = model_id
                self.last_used = time.monotonic()
                if pin:
                    self.acquire_inflight()
                print(f" -- [router] Ready: {model_id}", flush=True)
            except Exception:
                await self._stop_proc()
                raise
            finally:
                self.loading_model = None

    async def _wait_ready(
        self, proc: asyncio.subprocess.Process, model_id: str, timeout: float = 300.0
    ) -> None:
        deadline = time.monotonic() + timeout
        headers = self._backend_headers()
        while time.monotonic() < deadline:
            if proc.returncode is not None:
                raise HTTPException(
                    status_code=500,
                    detail=f"Backend for '{model_id}' exited early with code {proc.returncode}",
                )
            try:
                r = await self.http.get("/health", headers=headers, timeout=2.0)
                if r.status_code == 200:
                    return
            except httpx.HTTPError:
                pass
            await asyncio.sleep(0.5)
        raise HTTPException(
            status_code=504,
            detail=f"Timed out waiting for '{model_id}' to become ready ({timeout:.0f}s)",
        )

    def acquire_inflight(self) -> None:
        self._inflight += 1
        self._no_inflight.clear()
        self.last_used = time.monotonic()

    def release_inflight(self) -> None:
        self._inflight = max(0, self._inflight - 1)
        self.last_used = time.monotonic()
        if self._inflight == 0:
            self._no_inflight.set()

    async def shutdown(self) -> None:
        if self._idle_task is not None:
            self._idle_task.cancel()
            try:
                await self._idle_task
            except asyncio.CancelledError:
                pass
        if self._preload_task is not None:
            self._preload_task.cancel()
            try:
                await self._preload_task
            except asyncio.CancelledError:
                pass
        async with self._switch_lock:
            await self._stop_proc()
        await self.http.aclose()


def build_app(mgr: ModelManager, ui_html: str | None = None) -> FastAPI:
    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        await mgr.start_background()
        try:
            yield
        finally:
            await mgr.shutdown()

    app = FastAPI(title="ExLlamaV3 Model Router", lifespan=lifespan)
    app.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_methods=["*"],
        allow_headers=["*"],
    )

    @app.get("/")
    async def index():
        if ui_html is not None:
            return HTMLResponse(ui_html)
        return JSONResponse({"service": "exl3-router", "models": list(mgr.models.keys())})

    @app.get("/health")
    async def health():
        if mgr.loading_model:
            state = "loading"
        elif mgr.active_model and mgr._is_alive():
            state = "ready"
        else:
            state = "idle"
        return {
            "status": "ok",
            "state": state,
            "loaded_model": mgr.active_model if mgr._is_alive() else None,
            "loading_model": mgr.loading_model,
            "available_models": list(mgr.models.keys()),
        }

    @app.get("/v1/models")
    async def list_models(request: Request):
        mgr.check_auth(request)
        now = int(time.time())
        data = []
        for mid, spec in mgr.models.items():
            path = spec.get("path")
            present = True if not path else Path(path).is_dir()
            data.append(
                {
                    "id": mid,
                    "object": "model",
                    "created": now,
                    "owned_by": "exllamav3",
                    "loaded": bool(mgr.active_model == mid and mgr._is_alive()),
                    "available": present,
                }
            )
        return {"object": "list", "data": data}

    @app.post("/v1/models/load")
    async def load_model(request: Request):
        mgr.check_auth(request)
        body = await request.json()
        model_id = body.get("model")
        if not model_id:
            raise HTTPException(status_code=400, detail="Missing 'model' field")
        await mgr.ensure_loaded(model_id)
        return {"status": "loaded", "model": model_id}

    @app.post("/v1/models/unload")
    async def unload_model(request: Request):
        mgr.check_auth(request)
        force = False
        raw = await request.body()
        if raw:
            try:
                force = bool(json.loads(raw).get("force", False))
            except Exception:
                pass
        return await mgr.unload(force=force)

    async def proxy_request(request: Request, target_model: str | None = None):
        mgr.check_auth(request)
        raw_body = await request.body()
        model_id = target_model
        if model_id is None and raw_body:
            try:
                parsed = json.loads(raw_body)
                if isinstance(parsed, dict) and parsed.get("model"):
                    model_id = str(parsed["model"])
            except Exception:
                pass
        if model_id is None:
            model_id = mgr.active_model or mgr.default_model or next(iter(mgr.models))

        await mgr.ensure_loaded(model_id, pin=True)

        fwd_headers = {
            k: v
            for k, v in request.headers.items()
            if k.lower() not in ("host", "content-length", "connection", "transfer-encoding")
        }
        if mgr.api_key and "authorization" not in {k.lower() for k in fwd_headers}:
            fwd_headers["Authorization"] = f"Bearer {mgr.api_key}"

        path = request.url.path
        if request.url.query:
            path = f"{path}?{request.url.query}"

        try:
            req = mgr.http.build_request(
                method=request.method,
                url=path,
                headers=fwd_headers,
                content=raw_body if raw_body else None,
            )
            upstream = await mgr.http.send(req, stream=True)
        except Exception as exc:
            mgr.release_inflight()
            raise HTTPException(status_code=502, detail=f"Backend proxy error: {exc}")

        resp_headers = {
            k: v
            for k, v in upstream.headers.items()
            if k.lower() not in ("content-length", "transfer-encoding", "connection")
        }
        media_type = upstream.headers.get("content-type")

        async def body_iter():
            try:
                async for chunk in upstream.aiter_bytes():
                    yield chunk
            finally:
                await upstream.aclose()
                mgr.release_inflight()

        return StreamingResponse(
            body_iter(),
            status_code=upstream.status_code,
            headers=resp_headers,
            media_type=media_type,
        )

    @app.api_route(
        "/v1/{full_path:path}",
        methods=["GET", "POST", "PUT", "DELETE", "PATCH"],
    )
    async def catch_all(full_path: str, request: Request):
        return await proxy_request(request)

    return app


def main() -> None:
    parser = argparse.ArgumentParser(description="ExLlamaV3 subprocess model router")
    parser.add_argument("--config", required=True, help="JSON model registry file")
    parser.add_argument("--exl3-bin", required=True, help="Path to exl3-server binary")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=3953)
    parser.add_argument("--backend-host", default="127.0.0.1")
    parser.add_argument("--backend-port", type=int, default=3954)
    parser.add_argument("--keyf", default=None)
    parser.add_argument("--default-model", default=None)
    parser.add_argument("--idle-unload", type=int, default=0)
    parser.add_argument("--ui-html", default=None, help="Path to single-file chat UI HTML")
    args = parser.parse_args()

    models = json.loads(Path(args.config).read_text(encoding="utf-8"))
    if not isinstance(models, dict) or not models:
        sys.exit("exl3-router: --config must be a non-empty JSON object of models")

    ui_html = Path(args.ui_html).read_text(encoding="utf-8") if args.ui_html else None

    mgr = ModelManager(
        exl3_bin=args.exl3_bin,
        models=models,
        backend_host=args.backend_host,
        backend_port=args.backend_port,
        key_file=args.keyf,
        default_model=args.default_model,
        idle_unload_sec=args.idle_unload,
    )
    app = build_app(mgr, ui_html=ui_html)
    uvicorn.run(app, host=args.host, port=args.port, log_level="warning")


if __name__ == "__main__":
    main()
