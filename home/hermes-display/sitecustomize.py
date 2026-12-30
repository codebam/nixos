"""Hermes host display hooks for PsychoScript command previews.

Installed on PYTHONPATH by the NixOS Hermes wrapper. The PsychoScript plugin
ships pure preview extraction in tool_display.py; this hook wires it into
Hermes's tool-label/preview display without touching the sealed hermes venv.

Hermes has no public plugin hook for tool previews, so this patches the display
layer lazily (only when the target modules are first imported):
- agent.display._PREVIEW_BUILDERS["psychoscript_execute"] -> extracted commands
- tools.tool_labels.labels_for_call -> keep local labels for psychoscript_execute
  (direct calls otherwise discard kind="tool" labels, leaving the live row blank)
"""

from __future__ import annotations

import importlib.util
import sys
from dataclasses import replace

_MODULE_PATH = "@module@"
_TOOL_NAME = "psychoscript_execute"
_TARGETS = ("agent.display", "tools.tool_labels")
_patched: set[str] = set()
_preview_module = None


def _load_preview_module():
    global _preview_module
    if _preview_module is not None:
        return _preview_module
    try:
        spec = importlib.util.spec_from_file_location(
            "_hermes_psychoscript_tool_display", _MODULE_PATH
        )
        if spec is None or spec.loader is None:
            return None
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        _preview_module = module
        return module
    except Exception:
        return None


def _summarize_command(command: str):
    from agent.display import summarize_shell_command

    return summarize_shell_command(command)


def _preview_builder(args, max_len):
    module = _load_preview_module()
    if module is None:
        return None
    try:
        return module.preview_for_args(args, max_len, _summarize_command)
    except Exception:
        return None


def _apply(fullname: str, module) -> None:
    if fullname == "agent.display":
        builders = getattr(module, "_PREVIEW_BUILDERS", None)
        if isinstance(builders, dict):
            builders[_TOOL_NAME] = _preview_builder
            _patched.add(fullname)
    elif fullname == "tools.tool_labels":
        original_labels = getattr(module, "labels_for_call", None)
        original_label_for_name = getattr(module, "label_for_tool_name", None)
        if callable(original_labels) and callable(original_label_for_name):
            def label_for_tool_name(name, arguments=None):
                label = original_label_for_name(name, arguments)
                if name == _TOOL_NAME and label is not None and getattr(label, "preview", ""):
                    # Desktop renders the app title plus preview; blank app makes the
                    # row read as the extracted command itself instead of a prefix.
                    return replace(label, app="", action="")
                return label

            def labels_for_call(function_name, function_args):
                if function_name == _TOOL_NAME:
                    label = label_for_tool_name(function_name, function_args)
                    return [label] if label is not None else []
                return original_labels(function_name, function_args)

            module.label_for_tool_name = label_for_tool_name
            module.labels_for_call = labels_for_call
            _patched.add(fullname)


class _PsychoScriptDisplayFinder:
    """Patch agent.display / tools.tool_labels as soon as Hermes imports them."""

    def find_spec(self, fullname, path=None, target=None):
        if fullname not in _TARGETS or fullname in _patched:
            return None
        meta = sys.meta_path
        try:
            meta.remove(self)
        except ValueError:
            return None
        try:
            spec = importlib.util.find_spec(fullname)
        except Exception:
            spec = None
        finally:
            meta.insert(0, self)
        if spec is None or spec.loader is None:
            return None
        loader = spec.loader
        original_exec = loader.exec_module

        def exec_module(module, _original=original_exec, _fullname=fullname):
            _original(module)
            try:
                _apply(_fullname, module)
            except Exception:
                pass
            if all(name in _patched for name in _TARGETS):
                try:
                    meta.remove(self)
                except ValueError:
                    pass

        loader.exec_module = exec_module
        return spec


if not any(isinstance(finder, _PsychoScriptDisplayFinder) for finder in sys.meta_path):
    sys.meta_path.insert(0, _PsychoScriptDisplayFinder())
