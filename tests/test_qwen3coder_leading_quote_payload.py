# SPDX-License-Identifier: Apache-2.0
"""Qwen XML tool calls preserve opening quotes and file layout (#6113)."""

import json

import pytest

from tests.qwen3coder_stream_harness import non_stream, stream
from vllm_mlx.tool_parsers.qwen3coder_tool_parser import _convert_param_value

STRING_SCHEMA = {"content": {"type": "string"}}

REQUEST = {
    "tools": [
        {
            "type": "function",
            "function": {
                "name": "write_file",
                "parameters": {
                    "type": "object",
                    "properties": {"content": {"type": "string"}},
                },
            },
        }
    ]
}

PY_DOCSTRING = '"""Core store."""\nimport os\n'
JS_DIRECTIVE = '"use strict";\nconst a = 1;\n'
PROSE = '"A quotation," he said.\n'
TWO_WORDS = '"hello" world'

PAYLOADS = [
    pytest.param(PY_DOCSTRING, id="python-module-docstring"),
    pytest.param('""\nstill text', id="empty-quotes-then-text"),
    pytest.param('    """Indented."""\n    pass\n', id="indented-python"),
    pytest.param(JS_DIRECTIVE, id="js-use-strict"),
    pytest.param(PROSE, id="prose-opening-quotation"),
    pytest.param(TWO_WORDS, id="quoted-word-then-text"),
]

# A JSON string on the wire: decoding is the contract and must not regress.
JSON_STRINGS = [
    pytest.param(json.dumps("a\nb\tc \u00e9 end"), "a\nb\tc \u00e9 end", id="complete"),
    pytest.param('""', "", id="empty"),
    pytest.param('"null"', "null", id="quoted-null"),
    pytest.param(json.dumps('"quoted"'), '"quoted"', id="nested-quotes"),
    pytest.param('"abc', "abc", id="truncated-at-eos"),
    pytest.param('"a\\u00e9', "a\u00e9", id="truncated-after-escape"),
    pytest.param('"' + "a" * 200, "a" * 200, id="truncated-after-streaming"),
    pytest.param(
        json.dumps("a" * 80 + "</parameter> literal"),
        "a" * 80 + "</parameter> literal",
        id="quoted-xml",
    ),
]


@pytest.mark.parametrize("payload", PAYLOADS)
def test_raw_payload_keeps_its_quotes(payload):
    assert (
        _convert_param_value(payload, "content", STRING_SCHEMA, "write_file") == payload
    )


@pytest.mark.parametrize(("wire", "expected"), JSON_STRINGS)
def test_json_string_on_the_wire_still_decodes(wire, expected):
    assert (
        _convert_param_value(wire, "content", STRING_SCHEMA, "write_file") == expected
    )


def _envelope(value: str) -> str:
    return (
        "<tool_call>\n<function=write_file>\n"
        f"<parameter=content>\n{value}\n</parameter>\n"
        "</function>\n</tool_call>"
    )


@pytest.mark.parametrize("payload", PAYLOADS)
def test_payload_survives_end_to_end(payload):
    calls, _ = non_stream(_envelope(payload), REQUEST)
    assert len(calls) == 1
    assert json.loads(calls[0][1])["content"] == payload


@pytest.mark.parametrize("size", [1, 3, 7, 0])
@pytest.mark.parametrize("payload", PAYLOADS)
def test_stream_matches_non_stream(payload, size):
    text = _envelope(payload)
    assert stream(text, REQUEST, size) == non_stream(text, REQUEST)


@pytest.mark.parametrize("size", [1, 3, 7, 0])
@pytest.mark.parametrize(("wire", "expected"), JSON_STRINGS)
def test_stream_decodes_only_once(wire, expected, size):
    text = _envelope(wire)
    calls, _ = stream(text, REQUEST, size)
    assert json.loads(calls[0][1]) == {"content": expected}
    assert stream(text, REQUEST, size) == non_stream(text, REQUEST)


CONTROL_CHAR_RUNS = [
    pytest.param('"line1\nline2"', id="newline-inside-quoted-run"),
    pytest.param('"line1\nline2', id="newline-inside-unterminated-run"),
    pytest.param('"col1\tcol2"', id="tab-inside-quoted-run"),
    pytest.param('"abc\nd"e"f', id="newline-then-more-quotes"),
]


@pytest.mark.parametrize("size", [1, 3, 7, 0])
@pytest.mark.parametrize("value", CONTROL_CHAR_RUNS)
def test_control_character_in_quoted_run_keeps_stream_parity(value, size):
    text = _envelope(value)
    assert stream(text, REQUEST, size) == non_stream(text, REQUEST)


def test_malformed_quoted_suffix_cannot_finish_with_spliced_text():
    # The first part of a long JSON string may have already been streamed.
    # If the model switches to raw source, never join incompatible fragments.
    text = _envelope('"' + "a" * 200 + '" and more')
    calls, _ = stream(text, REQUEST, 3)
    with pytest.raises(json.JSONDecodeError):
        json.loads(calls[0][1])


@pytest.mark.parametrize("size", [1, 0])
def test_unterminated_quote_without_function_close_is_not_completed(size):
    text = _envelope('"abc').split("</function>")[0]
    calls, _ = stream(text, REQUEST, size)
    assert all(not arguments.endswith("}") for _, arguments in calls)
