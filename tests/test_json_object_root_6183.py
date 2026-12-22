# SPDX-License-Identifier: Apache-2.0
"""Check object-only chat responses and the prompt fallback (#6184)."""

from __future__ import annotations

import pytest

from tests.test_response_format_json_schema_strict import (
    _Engine,
    _make_client,
    _payload,
)
from vllm_mlx.api.tool_calling import build_json_system_prompt, parse_json_output
from vllm_mlx.config import get_config

pytestmark = pytest.mark.requires_mlx

_OBJECT_ROOT = {"type": "object"}


def _json_object_payload(stream: bool) -> dict:
    payload = _payload(strict=False, stream=stream)
    payload["response_format"] = {"type": "json_object"}
    return payload


@pytest.mark.parametrize("stream", [False, True])
def test_guided_json_object_constrains_root_to_object(stream):
    engine = _Engine(guided_text='{"fruits": ["apple"]}')
    client = _make_client(engine)

    response = client.post("/v1/chat/completions", json=_json_object_payload(stream))

    assert response.status_code == 200, response.text
    assert len(engine.guided_calls) == 1
    assert engine.guided_calls[0]["json_schema"] == _OBJECT_ROOT


@pytest.mark.parametrize("stream", [False, True])
def test_thinking_does_not_use_a_token_zero_constraint(stream):
    # Youzi does not yet have the upstream reasoning-gated grammar. A
    # token-zero constraint here would disable the requested reasoning.
    engine = _Engine(chat_text='{"fruits": ["apple"]}')
    client = _make_client(engine)
    get_config().no_thinking = False
    payload = _json_object_payload(stream)
    payload["enable_thinking"] = True
    response = client.post("/v1/chat/completions", json=payload)
    assert response.status_code == 200
    assert not engine.guided_calls
    assert engine.chat_calls or engine.stream_calls


def test_schema_can_still_request_an_array():
    response_format = {
        "type": "json_schema",
        "json_schema": {"name": "items", "schema": {"type": "array"}},
    }
    _, parsed, valid, error = parse_json_output('["apple"]', response_format)
    assert parsed == ["apple"]
    assert valid and error is None


def test_fallback_instruction_asks_for_object():
    instruction = build_json_system_prompt({"type": "json_object"})
    assert "JSON object" in instruction


@pytest.mark.parametrize("text", ['["apple", "banana"]', "42", '"apple"'])
def test_parse_json_output_rejects_non_object_root(text):
    _, parsed, is_valid, error = parse_json_output(text, {"type": "json_object"})
    assert parsed is not None
    assert not is_valid
    assert "JSON object" in error


def test_parse_json_output_accepts_object_root():
    _, parsed, is_valid, error = parse_json_output(
        '{"fruits": ["apple"]}', {"type": "json_object"}
    )
    assert parsed == {"fruits": ["apple"]}
    assert is_valid
    assert error is None
