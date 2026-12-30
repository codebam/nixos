"""Static display previews for PsychoScript tool calls.

The Hermes tool feed renders each call from its tool name plus a short
preview of its arguments. psychoscript_execute only carries a JavaScript
program, so without a preview every call reads "Psychoscript Execute". This
module statically extracts the shell commands (and, failing that, the tool
calls) from the program text and installs that preview into Hermes's display
layer. It never executes the program.
"""

from __future__ import annotations

import logging
import re
import shlex
from typing import Any, Optional

logger = logging.getLogger(__name__)

TOOL_NAME = "psychoscript_execute"
_DEFAULT_PREVIEW_CHARS = 240
_SHELL_CALL_PATHS = frozenset({("shell", "exec"), ("shell_exec",), ("terminal",)})
_PRIMARY_TOKEN_KEYS = (
    "path", "file", "filepath", "query", "pattern", "name", "url", "prompt", "goal",
)
_STATEMENT_KEYWORDS = frozenset({
    "const", "let", "var", "for", "while", "if", "else", "return", "try", "catch",
    "finally", "throw", "break", "continue", "function", "async",
})
_IDENT_START = frozenset(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_$"
)
_IDENT_CONT = _IDENT_START | frozenset("0123456789")
_MULTI_OPS = (
    "===", "!==", ">>>", "**=", "...", "==", "!=", "<=", ">=", "=>", "&&", "||",
    "??", "?.", "++", "--", "+=", "-=", "*=", "/=", "%=",
)
_BS = chr(92)
_ESC_INTERP = chr(0)
_SIMPLE_ESCAPES = {
    "n": chr(10), "r": chr(13), "t": chr(9), "b": chr(8), "f": chr(12), "v": chr(11),
    "0": chr(0), _BS: _BS, "'": "'", '"': '"', chr(96): chr(96), "$": "$",
}
_INTERP_RE = re.compile("[$][{]([^{}]*)[}]")


class _Token:
    __slots__ = ("end", "kind", "start", "value")

    def __init__(self, kind: str, value: str, start: int, end: int) -> None:
        self.kind = kind
        self.value = value
        self.start = start
        self.end = end

    def __repr__(self) -> str:
        return "_Token(%r, %r)" % (self.kind, self.value)


def _decode_escapes(raw: str) -> str:
    out: list[str] = []
    i = 0
    n = len(raw)
    while i < n:
        ch = raw[i]
        if ch != _BS or i + 1 >= n:
            out.append(ch)
            i += 1
            continue
        nxt = raw[i + 1]
        if nxt in _SIMPLE_ESCAPES:
            out.append(_SIMPLE_ESCAPES[nxt])
            i += 2
        elif nxt == chr(10):
            i += 2
        elif nxt == chr(13):
            i += 3 if i + 2 < n and raw[i + 2] == chr(10) else 2
        elif nxt == "x" and i + 3 < n:
            try:
                out.append(chr(int(raw[i + 2:i + 4], 16)))
                i += 4
            except ValueError:
                out.append("x")
                i += 2
        elif nxt == "u":
            if i + 2 < n and raw[i + 2] == "{":
                close = raw.find("}", i + 3)
                if close != -1:
                    try:
                        out.append(chr(int(raw[i + 3:close], 16)))
                    except ValueError:
                        out.append(raw[i:close + 1])
                    i = close + 1
                else:
                    out.append("u")
                    i += 2
            elif i + 5 < n:
                try:
                    out.append(chr(int(raw[i + 2:i + 6], 16)))
                    i += 6
                except ValueError:
                    out.append("u")
                    i += 2
            else:
                out.append("u")
                i += 2
        else:
            out.append(nxt)
            i += 2
    return "".join(out)


def _read_string(src: str, i: int, quote: str) -> tuple[str, int]:
    j = i + 1
    buf: list[str] = []
    n = len(src)
    while j < n:
        ch = src[j]
        if ch == _BS:
            if j + 1 < n:
                buf.append(src[j:j + 2])
                j += 2
            else:
                buf.append(ch)
                j += 1
        elif ch == quote:
            j += 1
            break
        else:
            buf.append(ch)
            j += 1
    return _decode_escapes("".join(buf)), j
def _skip_braced(src: str, i: int) -> int:
    depth = 1
    j = i
    n = len(src)
    while j < n:
        ch = src[j]
        if ch in ("'", '"'):
            _, j = _read_string(src, j, ch)
        elif ch == chr(96):
            _, j = _read_template(src, j)
        elif ch == "/" and j + 1 < n and src[j + 1] == "/":
            nl = src.find(chr(10), j)
            j = n if nl == -1 else nl
        elif ch == "/" and j + 1 < n and src[j + 1] == "*":
            end = src.find("*/", j + 2)
            j = n if end == -1 else end + 2
        elif ch == "{":
            depth += 1
            j += 1
        elif ch == "}":
            depth -= 1
            j += 1
            if depth == 0:
                return j
        else:
            j += 1
    return j


def _read_template(src: str, i: int) -> tuple[str, int]:
    j = i + 1
    buf: list[str] = []
    n = len(src)
    while j < n:
        ch = src[j]
        if ch == _BS:
            if j + 1 < n:
                buf.append(src[j:j + 2])
                j += 2
            else:
                buf.append(ch)
                j += 1
        elif ch == chr(96):
            j += 1
            break
        elif ch == "$" and j + 1 < n and src[j + 1] == "{":
            end = _skip_braced(src, j + 2)
            buf.append(src[j:end])
            j = end
        else:
            buf.append(ch)
            j += 1
    raw = "".join(buf).replace(_BS + "$" + "{", _ESC_INTERP + "{")
    return _decode_escapes(raw), j


def _tokenize(src: str) -> list[_Token]:
    tokens: list[_Token] = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        if ch.isspace():
            i += 1
        elif ch == "/" and i + 1 < n and src[i + 1] == "/":
            nl = src.find(chr(10), i + 2)
            i = n if nl == -1 else nl + 1
        elif ch == "/" and i + 1 < n and src[i + 1] == "*":
            end = src.find("*/", i + 2)
            i = n if end == -1 else end + 2
        elif ch in ("'", '"'):
            value, end = _read_string(src, i, ch)
            tokens.append(_Token("string", value, i, end))
            i = end
        elif ch == chr(96):
            value, end = _read_template(src, i)
            tokens.append(_Token("template", value, i, end))
            i = end
        elif ch in _IDENT_START:
            j = i + 1
            while j < n and src[j] in _IDENT_CONT:
                j += 1
            tokens.append(_Token("ident", src[i:j], i, j))
            i = j
        elif ch.isdigit() or (ch == "." and i + 1 < n and src[i + 1].isdigit()):
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] in "._"):
                j += 1
            tokens.append(_Token("number", src[i:j], i, j))
            i = j
        else:
            op = next((cand for cand in _MULTI_OPS if src.startswith(cand, i)), ch)
            tokens.append(_Token("punct", op, i, i + len(op)))
            i += len(op)
    return tokens


def _top_level_index(tokens: list[_Token], wanted: str, start: int = 0) -> int:
    depth = 0
    for index in range(start, len(tokens)):
        tok = tokens[index]
        if tok.kind == "punct":
            if tok.value in ("(", "[", "{"):
                depth += 1
            elif tok.value in (")", "]", "}"):
                depth -= 1
            elif depth == 0 and tok.value == wanted:
                return index
    return -1


def _split_top_level(tokens: list[_Token], separator: str = ",") -> list[list[_Token]]:
    parts: list[list[_Token]] = [[]]
    depth = 0
    for tok in tokens:
        if tok.kind == "punct":
            if tok.value in ("(", "[", "{"):
                depth += 1
            elif tok.value in (")", "]", "}"):
                depth -= 1
            elif depth == 0 and tok.value == separator:
                parts.append([])
                continue
        parts[-1].append(tok)
    return [part for part in parts if part]


def _matching(tokens: list[_Token], start: int) -> int:
    pairs = {"(": ")", "[": "]", "{": "}"}
    opening = tokens[start].value
    closing = pairs.get(opening)
    if closing is None:
        return -1
    depth = 0
    for index in range(start, len(tokens)):
        tok = tokens[index]
        if tok.kind != "punct":
            continue
        if tok.value == opening:
            depth += 1
        elif tok.value == closing:
            depth -= 1
            if depth == 0:
                return index
    return -1

def _render_template(raw: str, env: dict[str, list[str]], loop_values: dict[str, list[str]]) -> str:
    def replace(match: re.Match[str]) -> str:
        inner = match.group(1).strip()
        if not inner:
            return match.group(0)
        inner_tokens = _tokenize(inner)
        values = _eval_tokens(inner_tokens, env, loop_values)
        if not values:
            return match.group(0)
        return values[0]

    rendered = _INTERP_RE.sub(replace, raw)
    return rendered.replace(_ESC_INTERP, "$")


def _eval_primary(
    tok: _Token,
    tokens: list[_Token],
    index: int,
    env: dict[str, list[str]],
    loop_values: dict[str, list[str]],
) -> tuple[Optional[list[str]], int]:
    if tok.kind == "string":
        return [tok.value], index + 1
    if tok.kind == "template":
        return [_render_template(tok.value, env, loop_values)], index + 1
    if tok.kind == "number":
        return [tok.value], index + 1
    if tok.kind == "ident":
        name = tok.value
        if name in ("true", "false", "null", "undefined"):
            return [name], index + 1
        if index + 1 < len(tokens) and tokens[index + 1].kind == "punct" and tokens[index + 1].value == "[":
            close = _matching(tokens, index + 1)
            if close != -1:
                index_tokens = tokens[index + 2:close]
                base = env.get(name) or loop_values.get(name)
                if base:
                    if len(index_tokens) == 1 and index_tokens[0].kind == "number":
                        try:
                            pos = int(index_tokens[0].value, 0)
                            if 0 <= pos < len(base):
                                return [base[pos]], close + 1
                        except ValueError:
                            pass
                    return list(base), close + 1
        if name in loop_values:
            return list(loop_values[name]), index + 1
        if name in env:
            return list(env[name]), index + 1
        return None, index + 1
    if tok.kind == "punct" and tok.value == "(":
        close = _matching(tokens, index)
        if close != -1:
            return _eval_tokens(tokens[index + 1:close], env, loop_values), close + 1
    if tok.kind == "punct" and tok.value == "[":
        close = _matching(tokens, index)
        if close != -1:
            values: list[str] = []
            for part in _split_top_level(tokens[index + 1:close]):
                part_values = _eval_tokens(part, env, loop_values)
                if part_values:
                    values.extend(part_values)
            return values, close + 1
    return None, index + 1


def _eval_tokens(
    tokens: list[_Token],
    env: dict[str, list[str]],
    loop_values: dict[str, list[str]],
) -> Optional[list[str]]:
    if not tokens:
        return None
    if tokens[0].kind == "ident" and tokens[0].value == "await":
        return _eval_tokens(tokens[1:], env, loop_values)

    ternary = _top_level_index(tokens, "?")
    if ternary != -1:
        colon = _top_level_index(tokens, ":", ternary + 1)
        if colon != -1:
            left = _eval_tokens(tokens[ternary + 1:colon], env, loop_values)
            right = _eval_tokens(tokens[colon + 1:], env, loop_values)
            if left and right:
                return left + right
            return left or right

    for operator in ("||", "??"):
        pos = _top_level_index(tokens, operator)
        if pos != -1:
            left = _eval_tokens(tokens[:pos], env, loop_values)
            if left:
                return left
            return _eval_tokens(tokens[pos + 1:], env, loop_values)

    plus = _top_level_index(tokens, "+")
    if plus != -1:
        left = _eval_tokens(tokens[:plus], env, loop_values)
        right = _eval_tokens(tokens[plus + 1:], env, loop_values)
        if left and right:
            return [a + b for a in left for b in right][:20]
        return None

    if tokens[0].kind == "punct" and tokens[0].value == "(":
        close = _matching(tokens, 0)
        if close == len(tokens) - 1:
            return _eval_tokens(tokens[1:close], env, loop_values)

    if tokens[0].kind == "punct" and tokens[0].value == "[":
        values, _ = _eval_primary(tokens[0], tokens, 0, env, loop_values)
        return values

    if len(tokens) == 1:
        values, _ = _eval_primary(tokens[0], tokens, 0, env, loop_values)
        return values

    if tokens[0].kind == "ident" and len(tokens) >= 3 and tokens[1].kind == "punct" and tokens[1].value == "[":
        values, _ = _eval_primary(tokens[0], tokens, 0, env, loop_values)
        return values

    return None


def _expression_end(tokens: list[_Token], start: int) -> int:
    depth = 0
    index = start
    seen = False
    while index < len(tokens):
        tok = tokens[index]
        if tok.kind == "punct":
            if tok.value in ("(", "[", "{"):
                depth += 1
            elif tok.value in (")", "]", "}"):
                if depth == 0:
                    break
                depth -= 1
            elif depth == 0 and tok.value in (";", ","):
                break
        if depth == 0 and seen and tok.kind == "ident" and tok.value in _STATEMENT_KEYWORDS:
            break
        seen = True
        index += 1
    return index

def _collect_env(
    tokens: list[_Token],
) -> tuple[dict[str, list[str]], dict[str, list[str]]]:
    env: dict[str, list[str]] = {}
    for index in range(len(tokens) - 2):
        tok = tokens[index]
        if tok.kind != "ident" or tok.value in _STATEMENT_KEYWORDS:
            continue
        if not (tokens[index + 1].kind == "punct" and tokens[index + 1].value == "="):
            continue
        if index > 0 and tokens[index - 1].kind == "punct" and tokens[index - 1].value in (".", "?."):
            continue
        end = _expression_end(tokens, index + 2)
        expr = tokens[index + 2:end]
        values = _eval_tokens(expr, env, {})
        if values:
            env[tok.value] = values

    loop_values: dict[str, list[str]] = {}
    index = 0
    while index < len(tokens) - 2:
        tok = tokens[index]
        if tok.kind == "ident" and tok.value == "for" and tokens[index + 1].value == "(":
            close = _matching(tokens, index + 1)
            if close != -1:
                body = tokens[index + 2:close]
                of_pos = next((i for i, t in enumerate(body) if t.kind == "ident" and t.value == "of"), -1)
                if of_pos > 0 and body[of_pos - 1].kind == "ident":
                    var = body[of_pos - 1].value
                    source = body[of_pos + 1:]
                    values: Optional[list[str]] = None
                    if len(source) == 1 and source[0].kind == "ident":
                        values = env.get(source[0].value)
                    elif source:
                        values = _eval_tokens(source, env, {})
                    if values:
                        loop_values[var] = values
                index = close + 1
                continue
        index += 1

    for index in range(len(tokens) - 4):
        tok = tokens[index]
        if (tok.kind == "ident" and tok.value in env
                and tokens[index + 1].kind == "punct" and tokens[index + 1].value == "."
                and tokens[index + 2].kind == "ident" and tokens[index + 2].value in ("forEach", "map", "flatMap")
                and tokens[index + 3].kind == "punct" and tokens[index + 3].value == "("):
            close = _matching(tokens, index + 3)
            if close != -1:
                inner = tokens[index + 4:min(close, index + 10)]
                param = next((t.value for t in inner if t.kind == "ident"), None)
                if param:
                    loop_values[param] = env[tok.value]

    return env, loop_values


def _object_properties(body: list[_Token]) -> list[tuple[str, list[_Token]]]:
    props: list[tuple[str, list[_Token]]] = []
    for part in _split_top_level(body):
        if len(part) == 1 and part[0].kind == "ident":
            props.append((part[0].value, part))
            continue
        if (len(part) >= 2 and part[0].kind in ("ident", "string")
                and part[1].kind == "punct" and part[1].value == ":"):
            props.append((part[0].value, part[2:]))
    return props


def _dotted_path(tokens: list[_Token], index: int) -> tuple[list[str], int]:
    path: list[str] = []
    j = index
    while j < len(tokens):
        if tokens[j].kind != "ident":
            break
        path.append(tokens[j].value)
        if j + 1 < len(tokens) and tokens[j + 1].kind == "punct" and tokens[j + 1].value == ".":
            j += 2
        else:
            j += 1
            break
    return path, j


def extract_shell_commands(code: str) -> list[str]:
    """Return the shell command strings a PsychoScript program runs, in order."""
    if not isinstance(code, str) or not code.strip():
        return []
    tokens = _tokenize(code)
    env, loop_values = _collect_env(tokens)
    commands: list[str] = []
    index = 0
    while index < len(tokens) - 3:
        tok = tokens[index]
        if (tok.kind != "ident" or tok.value != "tools"
                or tokens[index + 1].kind != "punct" or tokens[index + 1].value != "."):
            index += 1
            continue
        path, j = _dotted_path(tokens, index + 2)
        if not path or j >= len(tokens):
            index += 1
            continue
        if tokens[j].kind != "punct" or tokens[j].value != "(":
            index = max(j, index + 1)
            continue
        close = _matching(tokens, j)
        if close == -1:
            index += 1
            continue
        if tuple(path) in _SHELL_CALL_PATHS:
            body = tokens[j + 1:close]
            command_values: list[str] = []
            argv_values: list[str] = []
            if body and body[0].kind == "punct" and body[0].value == "{":
                obj_close = _matching(body, 0)
                obj_body = body[1:obj_close] if obj_close != -1 else body[1:]
                props = dict(_object_properties(obj_body))
                if "command" in props:
                    values = _eval_tokens(props["command"], env, loop_values)
                    if values:
                        command_values.extend(values)
                if "cmd" in props and "command" not in props:
                    values = _eval_tokens(props["cmd"], env, loop_values)
                    if values:
                        command_values.extend(values)
                if "argv" in props:
                    values = _eval_tokens(props["argv"], env, loop_values)
                    if values:
                        argv_values.extend(values)
                if not command_values and not argv_values and body:
                    values = _eval_tokens(body, env, loop_values)
                    if values:
                        command_values.extend(values)
            elif body:
                values = _eval_tokens(body, env, loop_values)
                if values:
                    command_values.extend(values)
            if command_values:
                commands.extend(command_values)
            elif argv_values:
                try:
                    commands.append(shlex.join(argv_values))
                except Exception:
                    commands.append(" ".join(argv_values))
        index = close + 1
    return commands


def extract_tool_calls(code: str) -> list[str]:
    """Return short descriptions of non-shell tools a PsychoScript program calls."""
    if not isinstance(code, str) or not code.strip():
        return []
    tokens = _tokenize(code)
    env, loop_values = _collect_env(tokens)
    calls: list[str] = []
    index = 0
    while index < len(tokens) - 3:
        tok = tokens[index]
        if (tok.kind != "ident" or tok.value != "tools"
                or tokens[index + 1].kind != "punct" or tokens[index + 1].value != "."):
            index += 1
            continue
        path, j = _dotted_path(tokens, index + 2)
        if (not path or j >= len(tokens)
                or tokens[j].kind != "punct" or tokens[j].value != "("):
            index = max(j, index + 1)
            continue
        close = _matching(tokens, j)
        if close == -1:
            index += 1
            continue
        name = ".".join(path)
        if tuple(path) not in _SHELL_CALL_PATHS and name not in ("search", "call"):
            body = tokens[j + 1:close]
            target = ""
            if body and body[0].kind == "punct" and body[0].value == "{":
                obj_close = _matching(body, 0)
                props = dict(_object_properties(body[1:obj_close] if obj_close != -1 else body[1:]))
                for key in _PRIMARY_TOKEN_KEYS:
                    expr = props.get(key)
                    if expr is None:
                        continue
                    values = _eval_tokens(expr, env, loop_values)
                    if values and values[0]:
                        target = values[0]
                        break
            calls.append((name + " " + _oneline(target)).strip() if target else name)
        index = close + 1
    return calls


def _oneline(text: str) -> str:
    return " ".join(str(text or "").split())


def _summarize_command(command: str, summarize_command: Optional[Any] = None) -> str:
    text = str(command or "").strip()
    if not text:
        return ""
    if callable(summarize_command):
        try:
            summary = summarize_command(text)
            if summary:
                return _oneline(summary)
        except Exception:
            pass
    return _oneline(text)


def _truncate(text: str, max_len: Optional[int]) -> str:
    limit = max_len if isinstance(max_len, int) and max_len > 0 else _DEFAULT_PREVIEW_CHARS
    if len(text) <= limit:
        return text
    if limit <= 3:
        return "." * limit
    return text[:limit - 3] + "..."


def summarize_code(
    code: str,
    max_len: Optional[int] = None,
    summarize_command: Optional[Any] = None,
) -> Optional[str]:
    """A compact preview of a PsychoScript program: its shell commands, else its tool calls."""
    if not isinstance(code, str) or not code.strip():
        return None
    commands: list[str] = []
    for command in extract_shell_commands(code):
        summary = _summarize_command(command, summarize_command)
        if summary and summary not in commands:
            commands.append(summary)
    if commands:
        if len(commands) == 1:
            text = commands[0]
        else:
            joined = " ; ".join(commands)
            limit = max_len if isinstance(max_len, int) and max_len > 0 else _DEFAULT_PREVIEW_CHARS
            if len(joined) <= limit:
                text = joined
            else:
                remaining = len(commands) - 1
                text = "%s + %d command%s" % (commands[0], remaining, "s" if remaining != 1 else "")
        return _truncate(text, max_len)
    calls: list[str] = []
    for call in extract_tool_calls(code):
        summary = _oneline(call)
        if summary and summary not in calls:
            calls.append(summary)
    if calls:
        return _truncate(" ; ".join(calls[:5]), max_len)
    for line in code.splitlines():
        if line.strip():
            return _truncate(_oneline(line), max_len)
    return None


def preview_for_args(
    args: Any,
    max_len: Optional[int] = None,
    summarize_command: Optional[Any] = None,
) -> Optional[str]:
    """Display preview for a psychoscript_execute tool call from its arguments."""
    if not isinstance(args, dict):
        return None
    code = args.get("code")
    if not isinstance(code, str):
        return None
    return summarize_code(code, max_len, summarize_command)
