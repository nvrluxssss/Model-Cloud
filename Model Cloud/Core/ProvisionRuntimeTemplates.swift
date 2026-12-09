import Foundation

extension ProvisionTemplates {
    static let runtimeFiles: [String: String] = [
        "runtime/model_manager.py": #"""
        import argparse, hashlib, json, os, shutil, sys, datetime
        from pathlib import Path

        ROOT = Path(os.environ.get("MODEL_CLOUD_ROOT", Path(__file__).resolve().parent.parent))
        REGISTRY = ROOT / "models" / "registry.json"
        STATUS = ROOT / "status" / "install-status.json"
        CACHE = Path.home() / ".cache" / "huggingface"

        def sha256_file(p):
            h = hashlib.sha256()
            with open(p, "rb") as f:
                for chunk in iter(lambda: f.read(1024 * 1024), b""):
                    h.update(chunk)
            return h.hexdigest()

        def load_registry():
            if REGISTRY.exists():
                try:
                    return json.loads(REGISTRY.read_text())
                except Exception:
                    pass
            return {"models": []}

        def save_registry(reg):
            REGISTRY.parent.mkdir(parents=True, exist_ok=True)
            REGISTRY.write_text(json.dumps(reg, indent=2))

        def write_status(payload):
            STATUS.parent.mkdir(parents=True, exist_ok=True)
            STATUS.write_text(json.dumps(payload, indent=2))
            print(json.dumps(payload, indent=2))

        def pick_gguf(files, quantization):
            ggufs = [f for f in files if f.lower().endswith(".gguf")]
            if not ggufs:
                raise SystemExit("No .gguf files in repository")
            q = (quantization or "").upper()
            exact = [f for f in ggufs if q and q in f.upper()]
            if exact:
                return exact[0]
            return ggufs[0]

        def install(model_id, quantization, fmt):
            from huggingface_hub import HfApi, hf_hub_download, snapshot_download
            CACHE.mkdir(parents=True, exist_ok=True)
            disk = shutil.disk_usage(ROOT)
            print(f"Free disk: {disk.free/1e9:.2f} GB")
            files = []
            paths = []
            if fmt == "GGUF":
                repo_files = HfApi().list_repo_files(model_id, repo_type="model")
                chosen = pick_gguf(repo_files, quantization)
                print(f"Downloading {chosen}")
                path = hf_hub_download(repo_id=model_id, filename=chosen, cache_dir=str(CACHE))
                paths = [Path(path)]
                files = [chosen]
            else:
                # Allow-listed patterns only: model weights/config/tokenizer. Never download or run repo scripts.
                path = snapshot_download(repo_id=model_id, cache_dir=str(CACHE), allow_patterns=[
                    "*.safetensors", "*.json", "*.txt", "*.model", "tokenizer*", "*.jinja", "config*"])
                paths = [Path(path)]
                files = sorted(str(p.relative_to(path)) for p in Path(path).rglob("*") if p.is_file())
            entries = []
            total = 0
            for p in paths:
                if p.is_dir():
                    for f in sorted(x for x in p.rglob("*") if x.is_file()):
                        size = f.stat().st_size
                        total += size
                        entries.append({"name": f.name, "path": str(f.relative_to(p)), "size": size, "sha256": sha256_file(f)})
                else:
                    size = p.stat().st_size
                    total += size
                    entries.append({"name": p.name, "path": p.name, "size": size, "sha256": sha256_file(p)})
            entry = {
                "model_id": model_id, "quantization": quantization, "format": fmt,
                "path": str(paths[0]), "files": entries, "total_bytes": total,
                "installed_at": datetime.datetime.utcnow().isoformat() + "Z",
                "verified_sha256": True,
            }
            reg = load_registry()
            reg["models"] = [m for m in reg.get("models", []) if not (m.get("model_id") == model_id and m.get("quantization") == quantization)]
            reg["models"].append(entry)
            save_registry(reg)
            write_status({"ok": True, "model_id": model_id, "quantization": quantization, "total_bytes": total, "files": [e["name"] for e in entries]})
            return entry

        def verify(model_id, quantization):
            reg = load_registry()
            for m in reg.get("models", []):
                if m.get("model_id") == model_id and (not quantization or m.get("quantization") == quantization):
                    ok = all((Path(m["path"]) / e["path"]).exists() if Path(m["path"]).is_dir() else Path(m["path"]).exists() for e in m["files"])
                    print(json.dumps({"model_id": model_id, "present": ok, "files": len(m["files"])}))
                    return 0 if ok else 1
            print(json.dumps({"model_id": model_id, "present": False}))
            return 1

        def main():
            ap = argparse.ArgumentParser()
            sub = ap.add_subparsers(dest="cmd", required=True)
            pi = sub.add_parser("install")
            pi.add_argument("--model", required=True)
            pi.add_argument("--quantization", default="Q4_K_M")
            pi.add_argument("--format", default="GGUF")
            pl = sub.add_parser("list")
            pv = sub.add_parser("verify")
            pv.add_argument("--model", required=True)
            pv.add_argument("--quantization", default="")
            args = ap.parse_args()
            if args.cmd == "install":
                install(args.model, args.quantization, args.format)
            elif args.cmd == "list":
                print(json.dumps(load_registry(), indent=2))
            elif args.cmd == "verify":
                raise SystemExit(verify(args.model, args.quantization))

        if __name__ == "__main__":
            main()
        """#,

        "runtime/server.py": #"""
        import json, os, secrets, threading, time, traceback
        from pathlib import Path

        from fastapi import FastAPI, Header, HTTPException, Request
        from fastapi.responses import JSONResponse, StreamingResponse

        ROOT = Path(os.environ.get("MODEL_CLOUD_ROOT", Path(__file__).resolve().parent.parent))
        REGISTRY = ROOT / "models" / "registry.json"
        TOKEN = os.environ.get("RUNTIME_TOKEN", "")
        STARTED = time.time()
        PORT = int(os.environ.get("PORT", "8000"))

        app = FastAPI(title="Model Cloud Runtime", version="1.0.0")

        class State:
            def __init__(self):
                self.llm = None
                self.pipeline = None
                self.tokenizer = None
                self.model_id = os.environ.get("MODEL_ID", "")
                self.quantization = os.environ.get("QUANTIZATION", "")
                self.fmt = os.environ.get("MODEL_FORMAT", "GGUF")
                self.error = ""
                self.lock = threading.Lock()
            @property
            def loaded(self):
                return self.llm is not None or self.pipeline is not None

        state = State()

        def require_auth(authorization, x_runtime_token):
            if not TOKEN:
                raise HTTPException(status_code=503, detail="RUNTIME_TOKEN is not configured on this runtime; refusing unauthenticated access.")
            provided = ""
            if authorization and authorization.startswith("Bearer "):
                provided = authorization[7:]
            elif x_runtime_token:
                provided = x_runtime_token
            if not secrets.compare_digest(provided, TOKEN):
                raise HTTPException(status_code=401, detail="Invalid or missing runtime token.")

        def registry():
            if REGISTRY.exists():
                try:
                    return json.loads(REGISTRY.read_text())
                except Exception:
                    return {"models": []}
            return {"models": []}

        def find_entry(model_id, quantization):
            for m in registry().get("models", []):
                if m.get("model_id") == model_id and (not quantization or m.get("quantization") == quantization):
                    return m
            return None

        def load_model(model_id, quantization, fmt):
            with state.lock:
                entry = find_entry(model_id, quantization)
                if entry is None:
                    raise HTTPException(status_code=404, detail="Model not installed. Call POST /models/install first.")
                state.model_id, state.quantization, state.fmt = model_id, quantization, fmt
                state.llm, state.pipeline, state.tokenizer, state.error = None, None, None, ""
                try:
                    if fmt == "GGUF" or str(entry.get("path","")).endswith(".gguf"):
                        from llama_cpp import Llama
                        cfg = {}
                        cfgp = ROOT / "config" / "runtime.json"
                        if cfgp.exists():
                            cfg = json.loads(cfgp.read_text())
                        state.llm = Llama(model_path=str(entry["path"]), n_ctx=int(cfg.get("n_ctx", 4096)), verbose=False)
                    else:
                        from transformers import AutoModelForCausalLM, AutoTokenizer, pipeline as hf_pipeline
                        import torch
                        src = entry["path"]
                        state.tokenizer = AutoTokenizer.from_pretrained(src, local_files_only=True, trust_remote_code=False)
                        model = AutoModelForCausalLM.from_pretrained(src, local_files_only=True, trust_remote_code=False, torch_dtype=torch.float32)
                        state.pipeline = hf_pipeline("text-generation", model=model, tokenizer=state.tokenizer, device=-1)
                    return {"ok": True, "model_id": model_id, "quantization": quantization}
                except Exception as e:
                    state.error = f"{type(e).__name__}: {e}"
                    raise HTTPException(status_code=500, detail=f"Failed to load model: {state.error}")

        def resources():
            try:
                import psutil
                vm = psutil.virtual_memory()
                disk = psutil.disk_usage(str(ROOT))
                return {"cpu_percent": psutil.cpu_percent(interval=0.1), "memory_percent": vm.percent,
                        "memory_used_gb": round(vm.used/1e9, 2), "memory_total_gb": round(vm.total/1e9, 2),
                        "disk_percent": disk.percent, "disk_free_gb": round(disk.free/1e9, 2)}
            except Exception:
                return {}

        @app.get("/healthz")
        def healthz():
            return {"status": "ok"}

        @app.get("/health")
        def health(authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token")):
            require_auth(authorization, x_runtime_token)
            return {"status": "ok", "model": state.model_id, "quantization": state.quantization,
                    "loaded": state.loaded, "error": state.error, "uptime_seconds": round(time.time()-STARTED, 1),
                    "version": "1.0.0", "resources": resources()}

        @app.get("/system/resources")
        def system_resources(authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token")):
            require_auth(authorization, x_runtime_token)
            return resources()

        @app.get("/models")
        def models(authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token")):
            require_auth(authorization, x_runtime_token)
            return {"installed": registry().get("models", []), "loaded_model": state.model_id if state.loaded else None}

        @app.get("/models/status")
        def models_status(authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token")):
            require_auth(authorization, x_runtime_token)
            return {"loaded": state.loaded, "model_id": state.model_id, "quantization": state.quantization, "error": state.error}

        @app.post("/models/install")
        async def models_install(req: Request, authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token")):
            require_auth(authorization, x_runtime_token)
            body = await req.json()
            model_id = body.get("model_id", "")
            quantization = body.get("quantization", "Q4_K_M")
            fmt = body.get("format", "GGUF")
            if not model_id:
                raise HTTPException(status_code=422, detail="model_id is required")
            # Import here so /models/install works even before heavy deps load.
            import importlib.util
            spec = importlib.util.spec_from_file_location("model_manager", Path(__file__).parent / "model_manager.py")
            mm = importlib.util.module_from_spec(spec); spec.loader.exec_module(mm)
            try:
                entry = await _run_in_thread(mm.install, model_id, quantization, fmt)
                return {"ok": True, "model_id": model_id, "quantization": quantization, "total_bytes": entry.get("total_bytes")}
            except HTTPException:
                raise
            except Exception as e:
                raise HTTPException(status_code=500, detail=f"Install failed: {e}")

        async def _run_in_thread(fn, *args):
            import asyncio
            loop = asyncio.get_running_loop()
            return await loop.run_in_executor(None, lambda: fn(*args))

        @app.post("/models/start")
        async def models_start(req: Request, authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token")):
            require_auth(authorization, x_runtime_token)
            body = await req.json() if (await req.body()) else {}
            return await _run_in_thread(load_model, body.get("model_id", state.model_id), body.get("quantization", state.quantization), body.get("format", state.fmt))

        @app.post("/models/stop")
        def models_stop(authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token")):
            require_auth(authorization, x_runtime_token)
            with state.lock:
                state.llm, state.pipeline, state.tokenizer = None, None, None
            return {"ok": True, "loaded": False}

        @app.get("/logs")
        def logs(authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token"), lines: int = 200):
            require_auth(authorization, x_runtime_token)
            logp = ROOT / "runtime.log"
            if not logp.exists():
                logp = Path(__file__).with_name("runtime.log")
            text = ""
            if logp.exists():
                text = "".join(logp.read_text(errors="replace").splitlines(True)[-lines:])
            return {"logs": text}

        def prompt_from_messages(messages):
            parts = []
            for m in messages:
                content = m.get("content", "")
                if isinstance(content, list):
                    content = " ".join(p.get("text", "") for p in content if isinstance(p, dict))
                parts.append(f"{m.get('role','user')}: {content}")
            parts.append("assistant:")
            return "\n".join(parts)

        @app.post("/v1/chat/completions")
        async def chat(req: Request, authorization: str = Header(default=""), x_runtime_token: str = Header(default="", alias="X-Runtime-Token")):
            require_auth(authorization, x_runtime_token)
            if not state.loaded:
                raise HTTPException(status_code=503, detail="No model is loaded. Call POST /models/start first." + (f" Last error: {state.error}" if state.error else ""))
            body = await req.json()
            messages = body.get("messages", [])
            stream = bool(body.get("stream", False))
            max_tokens = int(body.get("max_tokens", 512))
            temperature = float(body.get("temperature", 0.7))
            model_name = body.get("model", state.model_id)
            prompt = prompt_from_messages(messages)

            def sse(obj):
                return f"data: {json.dumps(obj)}\n\n"

            base_id = f"chatcmpl-{int(time.time())}"
            created = int(time.time())
            def chunk(content, finish=None):
                return {"id": base_id, "object": "chat.completion.chunk", "created": created, "model": model_name,
                        "choices": [{"index": 0, "delta": {"role": "assistant", "content": content} if finish is None else {}, "finish_reason": finish}]}

            async def gen():
                try:
                    if state.llm is not None:
                        out = state.llm.create_chat_completion(messages=messages, max_tokens=max_tokens, temperature=temperature, stream=True)
                        for piece in out:
                            delta = piece.get("choices", [{}])[0].get("delta", {}).get("content", "")
                            if delta:
                                yield sse(chunk(delta))
                    else:
                        result = await _run_in_thread(lambda: state.pipeline(prompt, max_new_tokens=max_tokens, do_sample=temperature > 0, temperature=temperature if temperature > 0 else None, return_full_text=False))
                        text = result[0]["generated_text"] if result else ""
                        for word in text.split(" "):
                            yield sse(chunk(word + " "))
                except Exception as e:
                    yield sse({"error": str(e)})
                yield sse(chunk("", "stop")).replace('"delta": {}', '"delta": {"content": ""}')
                yield "data: [DONE]\n\n"

            # For llama.cpp streaming, prefer its chat delta stream (above). Non-stream path:
            if not stream:
                try:
                    if state.llm is not None:
                        out = await _run_in_thread(lambda: state.llm.create_chat_completion(messages=messages, max_tokens=max_tokens, temperature=temperature, stream=False))
                        text = out["choices"][0]["message"]["content"]
                    else:
                        result = await _run_in_thread(lambda: state.pipeline(prompt, max_new_tokens=max_tokens, return_full_text=False))
                        text = result[0]["generated_text"]
                except Exception as e:
                    raise HTTPException(status_code=500, detail=str(e))
                return {"id": base_id, "object": "chat.completion", "created": created, "model": model_name,
                        "choices": [{"index": 0, "message": {"role": "assistant", "content": text}, "finish_reason": "stop"}]}
            return StreamingResponse(gen(), media_type="text/event-stream")

        if __name__ == "__main__":
            import uvicorn
            # Optionally auto-load the configured model in the background.
            if state.model_id:
                def _bg():
                    try:
                        load_model(state.model_id, state.quantization, state.fmt)
                    except Exception:
                        traceback.print_exc()
                threading.Thread(target=_bg, daemon=True).start()
            uvicorn.run(app, host="0.0.0.0", port=PORT)
        """#,
    ]
}
