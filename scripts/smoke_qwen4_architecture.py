#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Exercise a tiny synthetic Qwen4 checkpoint through the real HTTP server.

Run with the repository's test dependencies and MLX available. No checkpoint
is downloaded. This checks text routing, GDN/PLE/QSA execution and both chat
response modes; it does not qualify the published 35B weights or output quality.
The child binds an ephemeral loopback port and is reaped in finally.
"""

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from dataclasses import asdict
from pathlib import Path

import mlx.core as mx
from mlx.utils import tree_flatten
from tokenizers import Tokenizer, models, pre_tokenizers
from transformers import PreTrainedTokenizerFast

from tests.test_qwen4_exp_vendored import _ple_args
from vllm_mlx.models.qwen4_exp import Model, ModelArgs

root = Path(__file__).resolve().parent.parent
run = Path(tempfile.mkdtemp(prefix="youzi-qwen4-http-"))
model_path = run / "tiny-qwen4"
model_path.mkdir()
args = _ple_args(
    hidden_size=64, ple_embed_dim=32, linear_key_head_dim=128, linear_value_head_dim=128
)
config = {
    "model_type": "qwen4_moe",
    "text_config": asdict(args),
    "vision_config": {"model_type": "unused_vision_tower"},
    "image_token_id": 29,
}
mx.random.seed(0)
model = Model(ModelArgs.from_dict(config))
weights = dict(tree_flatten(model.parameters()))
mx.eval(list(weights.values()))
mx.save_safetensors(str(model_path / "model.safetensors"), weights)
(model_path / "config.json").write_text(json.dumps(config))
vocab = {
    "<unk>": 0,
    "<|im_start|>": 1,
    "<|im_end|>": 2,
    "<think>": 3,
    "</think>": 4,
    **{f"word{i}": i for i in range(5, 32)},
}
backend = Tokenizer(models.WordLevel(vocab, unk_token="<unk>"))
backend.pre_tokenizer = pre_tokenizers.Whitespace()
tokenizer = PreTrainedTokenizerFast(
    tokenizer_object=backend, unk_token="<unk>", eos_token="<|im_end|>"
)
tokenizer.chat_template = (
    root / "tests/fixtures/qwen4_moe/chat_template.jinja"
).read_text()
tokenizer.save_pretrained(model_path)
(model_path / "generation_config.json").write_text(json.dumps({"eos_token_id": 2}))
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
env = {
    **os.environ,
    "PYTHONDONTWRITEBYTECODE": "1",
    "HF_HUB_OFFLINE": "1",
    "TRANSFORMERS_OFFLINE": "1",
    "HF_HOME": str(run / "hf"),
    "HF_HUB_CACHE": str(run / "hf/hub"),
    "RAPID_MLX_STATE_DIR": str(run / "state"),
    "RAPID_MLX_MODEL_MIRROR": "",
    "RAPID_MLX_AUTO_PULL": "0",
    "RAPID_DESKTOP_NO_PORT_SWEEP": "1",
    "XDG_CACHE_HOME": str(run / "cache"),
}
cmd = [
    sys.executable,
    "-P",
    "-u",
    "-s",
    "-m",
    "vllm_mlx.cli",
    "serve",
    str(model_path),
    "--host",
    "127.0.0.1",
    "--port",
    str(port),
    "--max-tokens",
    "8",
    "--no-thinking",
    "--pflash",
    "off",
    "--disable-prefix-cache",
]
result = {
    "synthetic_checkpoint": True,
    "weights_bytes": (model_path / "model.safetensors").stat().st_size,
    "port": port,
    "report_directory": str(run),
    "published_35b_inference": False,
}
log = run / "server.log"
with log.open("w") as output:
    child = subprocess.Popen(
        cmd,
        cwd=root,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=output,
        stderr=subprocess.STDOUT,
        start_new_session=True,
    )
    print(
        "Synthetic Qwen4 HTTP server PID",
        child.pid,
        "port",
        port,
        "report",
        run,
        flush=True,
    )
    try:
        deadline = time.monotonic() + 45
        health = None
        while time.monotonic() < deadline and child.poll() is None:
            try:
                with urllib.request.urlopen(
                    f"http://127.0.0.1:{port}/health", timeout=1
                ) as r:
                    health = json.load(r)
                if health.get("ready"):
                    break
            except Exception:
                pass
            time.sleep(0.2)
        assert health and health.get("ready"), (
            "server failed to become ready: " + log.read_text()[-7000:]
        )
        assert health.get("model_type") == "llm", health
        result["health"] = {
            k: health.get(k) for k in ["ready", "model_loaded", "model_type"]
        }
        body = {
            "model": "default",
            "messages": [{"role": "user", "content": "word5 word6"}],
            "max_tokens": 4,
            "temperature": 0,
            "chat_template_kwargs": {"reasoning_effort": "off"},
        }
        request = urllib.request.Request(
            f"http://127.0.0.1:{port}/v1/chat/completions",
            data=json.dumps(body).encode(),
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(request, timeout=20) as r:
            reply = json.load(r)
        assert reply["object"] == "chat.completion" and reply["choices"], reply
        assert reply["usage"]["completion_tokens"] > 0, reply
        result["non_stream"] = {
            "status": 200,
            "completion_tokens": reply["usage"]["completion_tokens"],
            "finish_reason": reply["choices"][0]["finish_reason"],
        }
        body["stream"] = True
        request = urllib.request.Request(
            f"http://127.0.0.1:{port}/v1/chat/completions",
            data=json.dumps(body).encode(),
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(request, timeout=20) as r:
            stream = r.read().decode()
        assert "[DONE]" in stream and "chat.completion.chunk" in stream, stream
        result["stream"] = {
            "status": 200,
            "done": True,
            "chunks": stream.count("chat.completion.chunk"),
        }
        print(json.dumps(result, indent=2), flush=True)
    finally:
        child.terminate()
        try:
            child.wait(timeout=10)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait(timeout=5)
        result["server_exit_code"] = child.returncode
        (run / "result.json").write_text(json.dumps(result, indent=2) + "\n")
