"""Text-only Qwen4 MoE routing and catalog contracts; no model downloads."""

import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from vllm_mlx.api import utils as api_utils
from vllm_mlx.model_auto_config import detect_model_config
from vllm_mlx.model_metadata import ModelMetadata
from vllm_mlx.spec_decode.mtp.detect import MTPEligibility, detect_mtp_eligibility
from vllm_mlx.spec_decode.mtp.dispatch import (
    dispatch_mtp_inject,
    dispatch_mtp_validate,
)
from vllm_mlx.utils.chat_template import (
    apply_chat_template,
    detect_native_reasoning_effort_levels,
    map_reasoning_effort_to_native,
)

QWEN4_EFFORT_CLAUSE = """
{% set reasoning_effort = reasoning_effort | default(none) %}
{% if reasoning_effort is not none and reasoning_effort not in
      ('xhigh', 'high', 'low', 'off') %}
    {{ raise_exception('Unexpected reasoning effort') }}
{% endif %}
{{ reasoning_effort }} {{ enable_thinking }}
"""


@pytest.mark.parametrize("alias", ["qwen4-35b", "qwen4-35b-a3b-4bit"])
def test_qwen4_alias_metadata(alias):
    profile = detect_model_config(alias)
    assert profile.hf_path == "mlx-community/Qwen4-35B-A3B-4bit-text"
    aliases = json.loads(
        (Path(__file__).parents[1] / "vllm_mlx/aliases.json").read_text()
    )
    assert aliases[alias]["hf_path"] == profile.hf_path
    assert profile.tool_call_parser == "qwen3_coder_xml"
    assert profile.reasoning_parser == "qwen3"
    assert profile.is_moe and profile.is_hybrid and profile.is_hybrid_explicit
    assert profile.is_text_only and profile.experimental
    assert profile.min_memory_gb == 48
    assert not profile.supports_spec_decode
    assert profile.mtp_draft_model is None
    assert not profile.supports_native_mtp


@pytest.mark.parametrize("model_type", ["qwen4_moe", "qwen4_moe_text"])
def test_qwen4_moe_unaliased_text_lane(monkeypatch, tmp_path, model_type):
    config = {
        "model_type": model_type,
        "text_config": {"model_type": "qwen4_moe_text"},
        "vision_config": {"hidden_size": 1024},
        "image_token_id": 248056,
        "language_model_only": False,
    }
    metadata = ModelMetadata(
        config=config, chat_template=None, snapshot_dir=tmp_path, is_local=True
    )
    monkeypatch.setattr(api_utils, "read_model_metadata", lambda _: metadata)
    monkeypatch.setattr(api_utils, "resolve_profile", lambda _: None)
    monkeypatch.setattr(api_utils, "mllm_hybrid_runtime_supported", lambda: True)
    monkeypatch.setattr(api_utils, "checkpoint_has_multimodal_weights", lambda *_: True)
    # Even an installed vision implementation must not take this text-only port.
    monkeypatch.setattr("importlib.util.find_spec", lambda _: object())
    assert api_utils.mllm_arch_unsupported_but_text_vendored(str(tmp_path))
    assert not api_utils.resolve_serving_lane_decision(str(tmp_path)).is_mllm


@pytest.mark.parametrize("model_type", ["qwen4_moe", "qwen4_moe_text"])
def test_qwen4_moe_does_not_enable_mtp(model_type):
    config = {"model_type": model_type, "text_config": {"mtp_num_hidden_layers": 1}}
    assert detect_mtp_eligibility(config) is MTPEligibility.NONE
    assert dispatch_mtp_inject(object(), model_type) is False
    assert dispatch_mtp_validate(object(), model_type) is False


@pytest.mark.parametrize("model_type", ["qwen4_moe", "qwen4_moe_text"])
def test_qwen4_moe_local_metadata_is_experimental_hybrid(
    monkeypatch, tmp_path, model_type
):
    from vllm_mlx import model_auto_config

    metadata = ModelMetadata(
        config={"model_type": model_type},
        chat_template=None,
        snapshot_dir=tmp_path,
        is_local=True,
    )
    monkeypatch.setattr(model_auto_config, "read_model_metadata", lambda _: metadata)
    profile = detect_model_config(str(tmp_path))
    assert profile.is_hybrid and profile.is_hybrid_explicit and profile.is_moe
    assert profile.experimental and not profile.supports_spec_decode


def test_qwen4_template_native_reasoning_effort_vocabulary():
    levels = detect_native_reasoning_effort_levels(QWEN4_EFFORT_CLAUSE)
    assert levels is not None
    for effort in ("xhigh", "high", "low", "off"):
        assert map_reasoning_effort_to_native(effort, levels) == effort


@pytest.mark.parametrize("effort", ["xhigh", "high", "low", "off"])
def test_qwen4_native_effort_reaches_renderer_without_auto_disable(effort, monkeypatch):
    from vllm_mlx.service import helpers
    from vllm_mlx.service.helpers import (
        _extract_thinking_from_request,
        maybe_auto_disable_thinking_for_casual_chat,
        maybe_auto_disable_thinking_for_tools,
    )

    request = SimpleNamespace(
        chat_template_kwargs={"reasoning_effort": effort},
        enable_thinking=None,
        reasoning_effort=None,
        reasoning_max_tokens=None,
        tools=None,
    )
    monkeypatch.setattr(helpers, "_resolve_reasoning_enabled", lambda _: True)
    assert maybe_auto_disable_thinking_for_casual_chat(request) is False
    request.tools = [{"type": "function"}]
    assert maybe_auto_disable_thinking_for_tools(request) is False
    seen = []

    def render(messages, **kwargs):
        seen.append(kwargs)
        return "rendered"

    tokenizer = SimpleNamespace(
        chat_template=QWEN4_EFFORT_CLAUSE, apply_chat_template=render
    )
    assert (
        apply_chat_template(
            tokenizer,
            [{"role": "user", "content": "hello"}],
            model_name="qwen4-35b",
            enable_thinking=_extract_thinking_from_request(request),
            chat_template_kwargs=request.chat_template_kwargs,
        )
        == "rendered"
    )
    assert seen[0]["reasoning_effort"] == effort
    assert seen[0]["enable_thinking"] is (effort != "off")


def test_qwen4_top_level_effort_maps_to_template_without_token_cap():
    from vllm_mlx.service.helpers import maybe_apply_reasoning_effort

    request = SimpleNamespace(
        reasoning_effort="high", chat_template_kwargs=None, reasoning_max_tokens=None
    )
    assert maybe_apply_reasoning_effort(request, chat_template=QWEN4_EFFORT_CLAUSE)
    assert request.chat_template_kwargs == {"reasoning_effort": "high"}
    assert request.reasoning_max_tokens is None


def test_qwen4_renderer_native_off_without_explicit_boolean():
    seen = []
    tokenizer = SimpleNamespace(
        chat_template=QWEN4_EFFORT_CLAUSE,
        apply_chat_template=lambda messages, **kwargs: (
            seen.append(kwargs) or "rendered"
        ),
    )
    apply_chat_template(
        tokenizer,
        [{"role": "user", "content": "hello"}],
        chat_template_kwargs={"reasoning_effort": "off"},
    )
    assert seen[0]["enable_thinking"] is False


def test_published_qwen4_config_is_accepted_without_allocating_weights():
    import hashlib

    from vllm_mlx.models.qwen4_exp import ModelArgs, TextModelArgs

    fixture = Path(__file__).parent / "fixtures/qwen4_moe"
    config = json.loads((fixture / "config.json").read_text())
    artifact = json.loads((fixture / "artifact.json").read_text())
    args = ModelArgs.from_dict(config)
    text = TextModelArgs.from_dict(args.text_config)
    assert args.model_type == "qwen4_moe"
    assert text.model_type == "qwen4_moe_text"
    assert text.num_hidden_layers == 40
    assert text.num_experts == 256
    assert text.ple_layer_ids == [2]
    assert set(text.layer_types) == {"linear_attention", "qwen_sparse_attention"}
    assert artifact["revision"] == "a273992c21ffb7ce7fdfd67c360a6497d5bb364f"
    for name, source in artifact["files"].items():
        assert (
            hashlib.sha256((fixture / name).read_bytes()).hexdigest()
            == source["sha256"]
        )


@pytest.mark.parametrize("effort", ["xhigh", "high", "low", "off"])
@pytest.mark.parametrize("with_tools", [False, True])
def test_published_qwen4_template_renders_native_effort(effort, with_tools):
    from tokenizers import Tokenizer, models
    from transformers import PreTrainedTokenizerFast

    template = (
        Path(__file__).parent / "fixtures/qwen4_moe/chat_template.jinja"
    ).read_text()
    tokenizer = PreTrainedTokenizerFast(
        tokenizer_object=Tokenizer(models.WordLevel({"<unk>": 0}, unk_token="<unk>")),
        unk_token="<unk>",
        chat_template=template,
    )
    tools = (
        [
            {
                "type": "function",
                "function": {
                    "name": "weather",
                    "parameters": {"type": "object", "properties": {}},
                },
            }
        ]
        if with_tools
        else None
    )
    prompt = apply_chat_template(
        tokenizer,
        [{"role": "user", "content": "hello"}],
        model_name="qwen4-35b",
        tools=tools,
        chat_template_kwargs={"reasoning_effort": effort},
    )
    assert prompt.endswith("<think></think>" if effort == "off" else "<think>")
    if with_tools:
        assert "<tools>" in prompt and "weather" in prompt


@pytest.mark.parametrize("model_type", ["qwen4_moe", "qwen4_moe_text", "qwen4_exp"])
def test_production_fallback_loader_receives_translated_quantization(
    tmp_path, monkeypatch, model_type
):
    import mlx_lm.utils

    from vllm_mlx.utils import tokenizer

    config = {
        "model_type": model_type,
        "quantization": {
            "bits": 4,
            "group_size": 64,
            "model.embed_tokens": {"bits": 8, "group_size": 64},
            "model.layers.0.mlp.gate": False,
        },
    }
    (tmp_path / "config.json").write_text(json.dumps(config))

    class ReachedWeightLoaderError(Exception):
        pass

    def load(path, *, model_config):
        assert path == tmp_path
        quant = model_config["quantization"]
        assert quant["language_model.model.embed_tokens"]["bits"] == 8
        assert quant["language_model.model.layers.0.mlp.gate"] is False
        assert "model.embed_tokens" not in quant
        raise ReachedWeightLoaderError

    monkeypatch.setattr(mlx_lm.utils, "load_model", load)
    with pytest.raises(ReachedWeightLoaderError):
        tokenizer._load_with_tokenizer_fallback(str(tmp_path))
