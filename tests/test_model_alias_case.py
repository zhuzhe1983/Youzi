# SPDX-License-Identifier: Apache-2.0
"""Case-insensitive CLI alias matching without rewriting paths."""

import pytest


def test_alias_typed_in_another_case_resolves_to_the_alias(capsys):
    from vllm_mlx import cli, model_aliases

    assert model_aliases.alias_ignoring_case("Qwen4-35B") == "qwen4-35b"
    assert model_aliases.alias_ignoring_case(" QWEN3.5-4B-4BIT ") == "qwen3.5-4b-4bit"
    assert cli._alias_in_canonical_case("Qwen4-35B") == "qwen4-35b"
    assert "using qwen4-35b" in capsys.readouterr().out


@pytest.mark.parametrize(
    "name",
    [
        "qwen4-35b",  # already an alias
        "Qwen4-35",  # a typo, not a case difference
        "rapid-mlx/Qwen4-35B-A3B-4bit-MTP",  # a repository id
        "./Qwen4-35B",  # a path spelling
        None,
    ],
)
def test_alias_case_match_leaves_everything_else_alone(name, capsys):
    from vllm_mlx import cli, model_aliases

    assert model_aliases.alias_ignoring_case(name) is None
    if isinstance(name, str):
        assert cli._alias_in_canonical_case(name) == name
        assert capsys.readouterr().out == ""


def test_alias_case_match_refuses_an_ambiguous_name(monkeypatch):
    from vllm_mlx import model_aliases

    monkeypatch.setattr(
        model_aliases, "list_aliases", lambda: {"mymodel": "a/b", "MyModel": "c/d"}
    )
    assert model_aliases.alias_ignoring_case("MYMODEL") is None


def test_alias_case_match_prefers_an_existing_local_folder(
    tmp_path, monkeypatch, capsys
):
    from vllm_mlx import cli

    (tmp_path / "Qwen4-35B").mkdir()
    monkeypatch.chdir(tmp_path)
    assert cli._alias_in_canonical_case("Qwen4-35B") == "Qwen4-35B"
    assert capsys.readouterr().out == ""


def test_alias_case_match_leaves_a_broken_user_alias_file_to_the_resolver(monkeypatch):
    from vllm_mlx import cli, model_aliases
    from vllm_mlx.user_aliases import UserAliasError

    def broken(_name):
        raise UserAliasError("bad file")

    monkeypatch.setattr(model_aliases, "alias_ignoring_case", broken)
    assert cli._alias_in_canonical_case("Qwen4-35B") == "Qwen4-35B"
