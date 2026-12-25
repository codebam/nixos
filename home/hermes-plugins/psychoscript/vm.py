"""Confined, resumable JavaScript bytecode VM (PsychoScript) for Hermes Agent.

Pure Python, zero external dependencies. Compiles a strict-mode subset of
JavaScript to bytecode and executes it on a stack VM with no ambient I/O.
Snapshots serialize the full VM state (frames, stack, lexical environments,
logs, metadata) to build-pinned bytes via JSON + zlib.
"""

from __future__ import annotations

import base64
import hashlib
import json
import math
import time
import zlib
from dataclasses import dataclass, field
from typing import Any, Callable, Optional

# ---------------------------------------------------------------------------
# Sentinels & Errors
# ---------------------------------------------------------------------------

_UNDEFINED = {"__ps_undef__": True}
_IS_UNDEF = lambda v: isinstance(v, dict) and v.get("__ps_undef__") is True  # noqa: E731

OPCODES = [
    "CONST",
    "UNDEF",
    "LOAD",
    "DECL",
    "STORE",
    "POP",
    "DUP",
    "SWAP",
    "GET_PROP",
    "SET_PROP",
    "GET_IDX",
    "SET_IDX",
    "BUILD_ARR",
    "BUILD_OBJ",
    "SPREAD_ARR",
    "SPREAD_OBJ",
    "ADD",
    "SUB",
    "MUL",
    "DIV",
    "MOD",
    "POW",
    "EQ",
    "NEQ",
    "STRICT_EQ",
    "STRICT_NEQ",
    "LT",
    "LTE",
    "GT",
    "GTE",
    "NEG",
    "POS",
    "NOT",
    "TYPEOF",
    "IN",
    "JUMP",
    "JUMP_IF_FALSE",
    "JUMP_IF_TRUE",
    "JUMP_IF_NULLISH",
    "CALL",
    "CALL_METHOD",
    "MAKE_FN",
    "RETURN",
    "THROW",
    "SETUP_TRY",
    "POP_TRY",
    "AWAIT",
    "ITER_NEW",
    "ITER_NEXT",
    "KEYS",
    "NEW",
]

SNAPSHOT_FORMAT = "psychoscript-py-v1"
BUILD_HASH = hashlib.sha256(
    (SNAPSHOT_FORMAT + ":" + ",".join(OPCODES)).encode("utf-8")
).hexdigest()[:16]


class PsychoScriptError(Exception):
    """Base error raised by the PsychoScript compiler/VM."""

    def __init__(self, message: str, kind: str = "Error", line: int = 0, col: int = 0) -> None:
        super().__init__(message)
        self.kind = kind
        self.line = line
        self.col = col


class SyntaxErrorPS(PsychoScriptError):
    def __init__(self, message: str, line: int = 0, col: int = 0) -> None:
        super().__init__(message, kind="SyntaxError", line=line, col=col)


class SnapshotError(PsychoScriptError):
    def __init__(self, message: str) -> None:
        super().__init__(message, kind="SnapshotError")


class SuspendSignal(Exception):
    """Raised internally or by a host function to suspend the VM mid-run."""

    def __init__(self, reason: str = "suspended") -> None:
        super().__init__(reason)
        self.reason = reason


class _ThrowSignal(Exception):
    def __init__(self, value: Any) -> None:
        super().__init__(str(value))
        self.value = value


# ---------------------------------------------------------------------------
# Host Function Wrapper
# ---------------------------------------------------------------------------

@dataclass
class HostFn:
    """Explicit host function exposed to PsychoScript programs."""

    fn: Callable[..., Any]
    name: str = ""
    mode: str = "sync"  # "sync" | "async"
    idempotent: bool = False


# ---------------------------------------------------------------------------
# Lexer
# ---------------------------------------------------------------------------

@dataclass
class Token:
    kind: str
    value: Any
    line: int
    col: int


_KEYWORDS = {
    "let", "const", "var", "function", "async", "await", "return",
    "if", "else", "while", "for", "of", "in", "break", "continue",
    "try", "catch", "finally", "throw", "true", "false", "null",
    "undefined", "typeof", "new", "void", "class",
}

_TWO_CHAR = {
    "==", "!=", "<=", ">=", "&&", "||", "??", "=>", "**", "++", "--",
    "+=", "-=", "*=", "/=", "%=", "?.",
}
_THREE_CHAR = {"===", "!==", "..."}


def tokenize(src: str) -> list[Token]:
    tokens: list[Token] = []
    i = 0
    n = len(src)
    line = 1
    col = 1

    def adv(count: int = 1) -> str:
        nonlocal i, line, col
        chunk = src[i : i + count]
        for ch in chunk:
            if ch == "\n":
                line += 1
                col = 1
            else:
                col += 1
        i += count
        return chunk

    def read_string(quote: str) -> str:
        start_line, start_col = line, col
        adv(1)
        out: list[str] = []
        while i < n:
            ch = src[i]
            if ch == quote:
                adv(1)
                return "".join(out)
            if ch == "\\":
                adv(1)
                if i >= n:
                    break
                esc = adv(1)
                mapping = {"n": "\n", "r": "\r", "t": "\t", "\\": "\\", "'": "'", '"': '"', "`": "`", "0": "\0"}
                out.append(mapping.get(esc, esc))
            else:
                out.append(adv(1))
        raise SyntaxErrorPS("Unterminated string literal", start_line, start_col)

    def read_template() -> list[tuple[str, Any]]:
        """Read a template literal into segments of ('str', s) or ('expr', tokens)."""
        start_line, start_col = line, col
        adv(1)  # opening `
        parts: list[tuple[str, Any]] = []
        buf: list[str] = []
        while i < n:
            ch = src[i]
            if ch == "`":
                adv(1)
                if buf:
                    parts.append(("str", "".join(buf)))
                return parts
            if ch == "\\":
                adv(1)
                if i < n:
                    esc = adv(1)
                    mapping = {"n": "\n", "r": "\r", "t": "\t", "\\": "\\", "`": "`", "$": "$"}
                    buf.append(mapping.get(esc, esc))
                continue
            if ch == "$" and i + 1 < n and src[i + 1] == "{":
                if buf:
                    parts.append(("str", "".join(buf)))
                    buf = []
                adv(2)
                depth = 1
                expr_start = i
                expr_line, expr_col = line, col
                while i < n and depth > 0:
                    c = src[i]
                    if c == "{":
                        depth += 1
                        adv(1)
                    elif c == "}":
                        depth -= 1
                        if depth == 0:
                            expr_src = src[expr_start:i]
                            adv(1)
                            parts.append(("expr", tokenize(expr_src)))
                            break
                        adv(1)
                    elif c in ("'", '"'):
                        read_string(c)
                    else:
                        adv(1)
                if depth != 0:
                    raise SyntaxErrorPS("Unterminated template expression", expr_line, expr_col)
                continue
            buf.append(adv(1))
        raise SyntaxErrorPS("Unterminated template literal", start_line, start_col)

    while i < n:
        ch = src[i]
        if ch in " \t\r\n":
            adv(1)
            continue
        if ch == "/" and i + 1 < n and src[i + 1] == "/":
            while i < n and src[i] != "\n":
                adv(1)
            continue
        if ch == "/" and i + 1 < n and src[i + 1] == "*":
            adv(2)
            while i + 1 < n and not (src[i] == "*" and src[i + 1] == "/"):
                adv(1)
            if i + 1 < n:
                adv(2)
            continue

        tl, tc = line, col
        if ch in ("'", '"'):
            tokens.append(Token("STR", read_string(ch), tl, tc))
            continue
        if ch == "`":
            tokens.append(Token("TPL", read_template(), tl, tc))
            continue
        if ch.isdigit() or (ch == "." and i + 1 < n and src[i + 1].isdigit()):
            start = i
            if ch == "0" and i + 1 < n and src[i + 1] in "xX":
                adv(2)
                while i < n and src[i] in "0123456789abcdefABCDEF_":
                    adv(1)
                tokens.append(Token("NUM", int(src[start:i].replace("_", ""), 16), tl, tc))
                continue
            has_dot = False
            while i < n and (src[i].isdigit() or src[i] == "_" or (src[i] == "." and not has_dot)):
                if src[i] == ".":
                    has_dot = True
                adv(1)
            if i < n and src[i] in "eE":
                has_dot = True
                adv(1)
                if i < n and src[i] in "+-":
                    adv(1)
                while i < n and src[i].isdigit():
                    adv(1)
            raw = src[start:i].replace("_", "")
            tokens.append(Token("NUM", float(raw) if has_dot else int(raw), tl, tc))
            continue

        if ch.isalpha() or ch in "_$":
            start = i
            while i < n and (src[i].isalnum() or src[i] in "_$"):
                adv(1)
            word = src[start:i]
            if word in _KEYWORDS:
                tokens.append(Token("KW", word, tl, tc))
            else:
                tokens.append(Token("ID", word, tl, tc))
            continue

        if i + 3 <= n and src[i : i + 3] in _THREE_CHAR:
            tokens.append(Token("OP", adv(3), tl, tc))
            continue
        if i + 2 <= n and src[i : i + 2] in _TWO_CHAR:
            tokens.append(Token("OP", adv(2), tl, tc))
            continue
        if ch in "(){}[],.;:+-*/%<>!=?&|~^":
            tokens.append(Token("OP", adv(1), tl, tc))
            continue

        raise SyntaxErrorPS(f"Unexpected character: {ch!r}", tl, tc)

    tokens.append(Token("EOF", None, line, col))
    return tokens


# ---------------------------------------------------------------------------
# Recursive-Descent Parser
# ---------------------------------------------------------------------------

class Parser:
    def __init__(self, tokens: list[Token]) -> None:
        self.tokens = tokens
        self.pos = 0

    def peek(self, offset: int = 0) -> Token:
        idx = self.pos + offset
        if idx >= len(self.tokens):
            return self.tokens[-1]
        return self.tokens[idx]

    def match(self, kind: str, value: Any = None) -> Optional[Token]:
        tok = self.peek()
        if tok.kind == kind and (value is None or tok.value == value):
            self.pos += 1
            return tok
        return None

    def expect(self, kind: str, value: Any = None) -> Token:
        tok = self.peek()
        if tok.kind == kind and (value is None or tok.value == value):
            self.pos += 1
            return tok
        want = f"{kind}({value!r})" if value is not None else kind
        raise SyntaxErrorPS(f"Expected {want}, got {tok.kind}({tok.value!r})", tok.line, tok.col)

    def eat_semi(self) -> None:
        self.match("OP", ";")

    def parse_program(self) -> dict[str, Any]:
        stmts: list[dict[str, Any]] = []
        while self.peek().kind != "EOF":
            stmts.append(self.parse_stmt())
        return {"t": "program", "body": stmts}

    def parse_block(self) -> list[dict[str, Any]]:
        self.expect("OP", "{")
        stmts: list[dict[str, Any]] = []
        while not self.match("OP", "}"):
            if self.peek().kind == "EOF":
                tok = self.peek()
                raise SyntaxErrorPS("Unclosed block '{'", tok.line, tok.col)
            stmts.append(self.parse_stmt())
        return stmts

    def parse_stmt(self) -> dict[str, Any]:
        tok = self.peek()
        if tok.kind == "OP" and tok.value == ";":
            self.pos += 1
            return {"t": "empty"}
        if tok.kind == "OP" and tok.value == "{":
            return {"t": "block", "body": self.parse_block()}
        if tok.kind == "KW":
            kw = tok.value
            if kw in ("let", "const", "var"):
                return self.parse_var_decl()
            if kw == "function" or (kw == "async" and self.peek(1).kind == "KW" and self.peek(1).value == "function"):
                return self.parse_fn_decl()
            if kw == "return":
                self.pos += 1
                if self.peek().kind in ("EOF",) or (self.peek().kind == "OP" and self.peek().value in (";", "}")):
                    self.eat_semi()
                    return {"t": "return", "value": None}
                val = self.parse_expr()
                self.eat_semi()
                return {"t": "return", "value": val}
            if kw == "if":
                return self.parse_if()
            if kw == "while":
                return self.parse_while()
            if kw == "for":
                return self.parse_for()
            if kw == "break":
                self.pos += 1
                self.eat_semi()
                return {"t": "break"}
            if kw == "continue":
                self.pos += 1
                self.eat_semi()
                return {"t": "continue"}
            if kw == "throw":
                self.pos += 1
                val = self.parse_expr()
                self.eat_semi()
                return {"t": "throw", "value": val}
            if kw == "try":
                return self.parse_try()
        expr = self.parse_expr()
        self.eat_semi()
        return {"t": "expr", "expr": expr}

    def parse_var_decl(self) -> dict[str, Any]:
        kind = self.expect("KW").value
        decls: list[dict[str, Any]] = []
        while True:
            name = self.expect("ID").value
            init = None
            if self.match("OP", "="):
                init = self.parse_assign()
            decls.append({"name": name, "init": init})
            if not self.match("OP", ","):
                break
        self.eat_semi()
        return {"t": "var", "kind": kind, "decls": decls}

    def parse_params(self) -> list[tuple[str, Optional[dict[str, Any]]]]:
        self.expect("OP", "(")
        params: list[tuple[str, Optional[dict[str, Any]]]] = []
        if not self.match("OP", ")"):
            while True:
                name = self.expect("ID").value
                default = None
                if self.match("OP", "="):
                    default = self.parse_assign()
                params.append((name, default))
                if not self.match("OP", ","):
                    break
            self.expect("OP", ")")
        return params

    def parse_fn_decl(self) -> dict[str, Any]:
        is_async = bool(self.match("KW", "async"))
        self.expect("KW", "function")
        name = self.expect("ID").value
        params = self.parse_params()
        body = self.parse_block()
        return {"t": "fn_decl", "name": name, "params": params, "body": body, "async": is_async}

    def parse_if(self) -> dict[str, Any]:
        self.expect("KW", "if")
        self.expect("OP", "(")
        test = self.parse_expr()
        self.expect("OP", ")")
        cons = self.parse_stmt()
        alt = None
        if self.match("KW", "else"):
            alt = self.parse_stmt()
        return {"t": "if", "test": test, "cons": cons, "alt": alt}

    def parse_while(self) -> dict[str, Any]:
        self.expect("KW", "while")
        self.expect("OP", "(")
        test = self.parse_expr()
        self.expect("OP", ")")
        body = self.parse_stmt()
        return {"t": "while", "test": test, "body": body}

    def parse_for(self) -> dict[str, Any]:
        self.expect("KW", "for")
        self.expect("OP", "(")
        # for (let x of/in iterable)
        if self.peek().kind == "KW" and self.peek().value in ("let", "const", "var"):
            saved = self.pos
            kind = self.expect("KW").value
            if self.peek().kind == "ID" and self.peek(1).kind == "KW" and self.peek(1).value in ("of", "in"):
                var_name = self.expect("ID").value
                loop_kw = self.expect("KW").value
                iterable = self.parse_expr()
                self.expect("OP", ")")
                body = self.parse_stmt()
                return {
                    "t": "for_of" if loop_kw == "of" else "for_in",
                    "kind": kind,
                    "name": var_name,
                    "iter": iterable,
                    "body": body,
                }
            self.pos = saved
            init = self.parse_var_decl()
        elif self.match("OP", ";"):
            init = None
        else:
            init = {"t": "expr", "expr": self.parse_expr()}
            self.expect("OP", ";")

        test = None
        if not self.match("OP", ";"):
            test = self.parse_expr()
            self.expect("OP", ";")
        update = None
        if not self.match("OP", ")"):
            update = self.parse_expr()
            self.expect("OP", ")")
        body = self.parse_stmt()
        return {"t": "for", "init": init, "test": test, "update": update, "body": body}

    def parse_try(self) -> dict[str, Any]:
        self.expect("KW", "try")
        body = self.parse_block()
        catch_param = None
        catch_body = None
        if self.match("KW", "catch"):
            if self.match("OP", "("):
                catch_param = self.expect("ID").value
                self.expect("OP", ")")
            catch_body = self.parse_block()
        finally_body = None
        if self.match("KW", "finally"):
            finally_body = self.parse_block()
        return {
            "t": "try",
            "body": body,
            "catch_param": catch_param,
            "catch_body": catch_body,
            "finally_body": finally_body,
        }

    # --- Expressions ---

    def parse_expr(self) -> dict[str, Any]:
        return self.parse_assign()

    def parse_assign(self) -> dict[str, Any]:
        # Arrow function check: x => ... or (a, b) => ...
        arrow = self._try_parse_arrow()
        if arrow is not None:
            return arrow

        expr = self.parse_ternary()
        tok = self.peek()
        if tok.kind == "OP" and tok.value in ("=", "+=", "-=", "*=", "/=", "%="):
            op = self.expect("OP").value
            val = self.parse_assign()
            return {"t": "assign", "op": op, "target": expr, "value": val}
        return expr

    def _try_parse_arrow(self) -> Optional[dict[str, Any]]:
        saved = self.pos
        is_async = bool(self.match("KW", "async"))
        params: list[tuple[str, Optional[dict[str, Any]]]] = []
        if self.peek().kind == "ID" and self.peek(1).kind == "OP" and self.peek(1).value == "=>":
            params.append((self.expect("ID").value, None))
            self.expect("OP", "=>")
        elif self.peek().kind == "OP" and self.peek().value == "(":
            try:
                params = self.parse_params()
            except SyntaxErrorPS:
                self.pos = saved
                return None
            if not self.match("OP", "=>"):
                self.pos = saved
                return None
        else:
            self.pos = saved
            return None

        if self.peek().kind == "OP" and self.peek().value == "{":
            body = self.parse_block()
        else:
            body = [{"t": "return", "value": self.parse_assign()}]
        return {"t": "fn_expr", "name": "", "params": params, "body": body, "async": is_async}

    def parse_ternary(self) -> dict[str, Any]:
        expr = self.parse_nullish()
        if self.match("OP", "?"):
            cons = self.parse_assign()
            self.expect("OP", ":")
            alt = self.parse_assign()
            return {"t": "ternary", "test": expr, "cons": cons, "alt": alt}
        return expr

    def parse_nullish(self) -> dict[str, Any]:
        expr = self.parse_or()
        while self.match("OP", "??"):
            expr = {"t": "bin", "op": "??", "left": expr, "right": self.parse_or()}
        return expr

    def parse_or(self) -> dict[str, Any]:
        expr = self.parse_and()
        while self.match("OP", "||"):
            expr = {"t": "bin", "op": "||", "left": expr, "right": self.parse_and()}
        return expr

    def parse_and(self) -> dict[str, Any]:
        expr = self.parse_eq()
        while self.match("OP", "&&"):
            expr = {"t": "bin", "op": "&&", "left": expr, "right": self.parse_eq()}
        return expr

    def parse_eq(self) -> dict[str, Any]:
        expr = self.parse_rel()
        while self.peek().kind == "OP" and self.peek().value in ("===", "!==", "==", "!="):
            op = self.expect("OP").value
            expr = {"t": "bin", "op": op, "left": expr, "right": self.parse_rel()}
        return expr

    def parse_rel(self) -> dict[str, Any]:
        expr = self.parse_add()
        while True:
            tok = self.peek()
            if tok.kind == "OP" and tok.value in ("<", "<=", ">", ">="):
                op = self.expect("OP").value
                expr = {"t": "bin", "op": op, "left": expr, "right": self.parse_add()}
            elif tok.kind == "KW" and tok.value == "in":
                self.pos += 1
                expr = {"t": "bin", "op": "in", "left": expr, "right": self.parse_add()}
            else:
                break
        return expr

    def parse_add(self) -> dict[str, Any]:
        expr = self.parse_mul()
        while self.peek().kind == "OP" and self.peek().value in ("+", "-"):
            op = self.expect("OP").value
            expr = {"t": "bin", "op": op, "left": expr, "right": self.parse_mul()}
        return expr

    def parse_mul(self) -> dict[str, Any]:
        expr = self.parse_pow()
        while self.peek().kind == "OP" and self.peek().value in ("*", "/", "%"):
            op = self.expect("OP").value
            expr = {"t": "bin", "op": op, "left": expr, "right": self.parse_pow()}
        return expr

    def parse_pow(self) -> dict[str, Any]:
        expr = self.parse_unary()
        if self.match("OP", "**"):
            expr = {"t": "bin", "op": "**", "left": expr, "right": self.parse_pow()}
        return expr

    def parse_unary(self) -> dict[str, Any]:
        tok = self.peek()
        if tok.kind == "OP" and tok.value in ("!", "-", "+"):
            op = self.expect("OP").value
            return {"t": "unary", "op": op, "arg": self.parse_unary()}
        if tok.kind == "OP" and tok.value in ("++", "--"):
            op = self.expect("OP").value
            return {"t": "update", "op": op, "prefix": True, "arg": self.parse_unary()}
        if tok.kind == "KW" and tok.value == "typeof":
            self.pos += 1
            return {"t": "unary", "op": "typeof", "arg": self.parse_unary()}
        if tok.kind == "KW" and tok.value == "await":
            self.pos += 1
            return {"t": "await", "arg": self.parse_unary()}
        if tok.kind == "KW" and tok.value == "void":
            self.pos += 1
            return {"t": "unary", "op": "void", "arg": self.parse_unary()}
        if tok.kind == "KW" and tok.value == "new":
            self.pos += 1
            callee = self.parse_member()
            args: list[dict[str, Any]] = []
            if self.peek().kind == "OP" and self.peek().value == "(":
                args = self.parse_args()
            return {"t": "new", "callee": callee, "args": args}
        return self.parse_postfix()

    def parse_args(self) -> list[dict[str, Any]]:
        self.expect("OP", "(")
        args: list[dict[str, Any]] = []
        if not self.match("OP", ")"):
            while True:
                if self.match("OP", "..."):
                    args.append({"t": "spread", "arg": self.parse_assign()})
                else:
                    args.append(self.parse_assign())
                if not self.match("OP", ","):
                    break
            self.expect("OP", ")")
        return args

    def parse_member(self) -> dict[str, Any]:
        expr = self.parse_primary()
        while True:
            if self.match("OP", "."):
                prop = self.expect("ID").value if self.peek().kind == "ID" else self.expect("KW").value
                expr = {"t": "prop", "obj": expr, "prop": prop, "opt": False}
            elif self.match("OP", "?."):
                if self.peek().kind == "OP" and self.peek().value == "[":
                    self.pos += 1
                    idx = self.parse_expr()
                    self.expect("OP", "]")
                    expr = {"t": "idx", "obj": expr, "idx": idx, "opt": True}
                else:
                    prop = self.expect("ID").value if self.peek().kind == "ID" else self.expect("KW").value
                    expr = {"t": "prop", "obj": expr, "prop": prop, "opt": True}
            elif self.match("OP", "["):
                idx = self.parse_expr()
                self.expect("OP", "]")
                expr = {"t": "idx", "obj": expr, "idx": idx, "opt": False}
            else:
                break
        return expr

    def parse_postfix(self) -> dict[str, Any]:
        expr = self.parse_primary()
        while True:
            if self.match("OP", "."):
                prop = self.expect("ID").value if self.peek().kind == "ID" else self.expect("KW").value
                expr = {"t": "prop", "obj": expr, "prop": prop, "opt": False}
            elif self.match("OP", "?."):
                if self.peek().kind == "OP" and self.peek().value == "[":
                    self.pos += 1
                    idx = self.parse_expr()
                    self.expect("OP", "]")
                    expr = {"t": "idx", "obj": expr, "idx": idx, "opt": True}
                else:
                    prop = self.expect("ID").value if self.peek().kind == "ID" else self.expect("KW").value
                    expr = {"t": "prop", "obj": expr, "prop": prop, "opt": True}
            elif self.match("OP", "["):
                idx = self.parse_expr()
                self.expect("OP", "]")
                expr = {"t": "idx", "obj": expr, "idx": idx, "opt": False}
            elif self.peek().kind == "OP" and self.peek().value == "(":
                args = self.parse_args()
                expr = {"t": "call", "callee": expr, "args": args}
            elif self.peek().kind == "OP" and self.peek().value in ("++", "--"):
                op = self.expect("OP").value
                expr = {"t": "update", "op": op, "prefix": False, "arg": expr}
            else:
                break
        return expr

    def parse_primary(self) -> dict[str, Any]:
        tok = self.peek()
        if tok.kind == "NUM":
            self.pos += 1
            return {"t": "lit", "v": tok.value}
        if tok.kind == "STR":
            self.pos += 1
            return {"t": "lit", "v": tok.value}
        if tok.kind == "TPL":
            self.pos += 1
            parts: list[dict[str, Any]] = []
            for kind, val in tok.value:
                if kind == "str":
                    parts.append({"t": "lit", "v": val})
                else:
                    parts.append(Parser(val).parse_expr())
            if not parts:
                return {"t": "lit", "v": ""}
            expr = parts[0]
            for p in parts[1:]:
                expr = {"t": "bin", "op": "+", "left": expr, "right": p}
            return expr
        if tok.kind == "KW":
            if tok.value == "true":
                self.pos += 1
                return {"t": "lit", "v": True}
            if tok.value == "false":
                self.pos += 1
                return {"t": "lit", "v": False}
            if tok.value == "null":
                self.pos += 1
                return {"t": "lit", "v": None}
            if tok.value == "undefined":
                self.pos += 1
                return {"t": "undef"}
            if tok.value == "function" or (tok.value == "async" and self.peek(1).kind == "KW" and self.peek(1).value == "function"):
                is_async = bool(self.match("KW", "async"))
                self.expect("KW", "function")
                name = self.expect("ID").value if self.peek().kind == "ID" else ""
                params = self.parse_params()
                body = self.parse_block()
                return {"t": "fn_expr", "name": name, "params": params, "body": body, "async": is_async}
        if tok.kind == "ID":
            self.pos += 1
            return {"t": "id", "name": tok.value}
        if tok.kind == "OP" and tok.value == "(":
            self.pos += 1
            expr = self.parse_expr()
            self.expect("OP", ")")
            return expr
        if tok.kind == "OP" and tok.value == "[":
            self.pos += 1
            items: list[dict[str, Any]] = []
            if not self.match("OP", "]"):
                while True:
                    if self.match("OP", "..."):
                        items.append({"t": "spread", "arg": self.parse_assign()})
                    else:
                        items.append(self.parse_assign())
                    if not self.match("OP", ","):
                        break
                    if self.peek().kind == "OP" and self.peek().value == "]":
                        break
                self.expect("OP", "]")
            return {"t": "arr", "items": items}
        if tok.kind == "OP" and tok.value == "{":
            self.pos += 1
            entries: list[tuple[Optional[str], dict[str, Any], bool]] = []
            if not self.match("OP", "}"):
                while True:
                    if self.match("OP", "..."):
                        entries.append((None, self.parse_assign(), True))
                    else:
                        k_tok = self.peek()
                        if k_tok.kind in ("ID", "KW"):
                            self.pos += 1
                            key = k_tok.value
                            if self.match("OP", ":"):
                                val = self.parse_assign()
                            else:
                                val = {"t": "id", "name": key}
                        elif k_tok.kind in ("STR", "NUM"):
                            self.pos += 1
                            key = str(k_tok.value)
                            self.expect("OP", ":")
                            val = self.parse_assign()
                        else:
                            raise SyntaxErrorPS(f"Invalid object key: {k_tok.value!r}", k_tok.line, k_tok.col)
                        entries.append((key, val, False))
                    if not self.match("OP", ","):
                        break
                    if self.peek().kind == "OP" and self.peek().value == "}":
                        break
                self.expect("OP", "}")
            return {"t": "obj", "entries": entries}

        raise SyntaxErrorPS(f"Unexpected token: {tok.kind}({tok.value!r})", tok.line, tok.col)


# ---------------------------------------------------------------------------
# Bytecode Compiler
# ---------------------------------------------------------------------------

class Compiler:
    def __init__(self) -> None:
        self.code: list[list[Any]] = []
        self.loops: list[tuple[list[int], list[int]]] = []  # (breaks, continues)

    def emit(self, op: str, arg: Any = None) -> int:
        idx = len(self.code)
        self.code.append([op, arg])
        return idx

    def patch(self, idx: int, target: Optional[int] = None) -> None:
        self.code[idx][1] = len(self.code) if target is None else target

    def compile_program(self, ast: dict[str, Any]) -> list[list[Any]]:
        body = ast["body"]
        for i, stmt in enumerate(body):
            is_last = i == len(body) - 1
            if is_last and stmt["t"] == "expr":
                self.compile_expr(stmt["expr"])
                self.emit("RETURN")
                return self.code
            self.compile_stmt(stmt)
        self.emit("UNDEF")
        self.emit("RETURN")
        return self.code

    def compile_stmt(self, stmt: dict[str, Any]) -> None:
        t = stmt["t"]
        if t == "empty":
            return
        if t == "block":
            for s in stmt["body"]:
                self.compile_stmt(s)
            return
        if t == "expr":
            self.compile_expr(stmt["expr"])
            self.emit("POP")
            return
        if t == "var":
            for d in stmt["decls"]:
                if d["init"] is not None:
                    self.compile_expr(d["init"])
                else:
                    self.emit("UNDEF")
                self.emit("DECL", d["name"])
            return
        if t == "fn_decl":
            sub = Compiler()
            fn_code = sub.compile_program({"body": stmt["body"]})
            self.emit("MAKE_FN", {
                "name": stmt["name"],
                "params": stmt["params"],
                "code": fn_code,
                "async": stmt.get("async", False),
            })
            self.emit("DECL", stmt["name"])
            return
        if t == "return":
            if stmt["value"] is None:
                self.emit("UNDEF")
            else:
                self.compile_expr(stmt["value"])
            self.emit("RETURN")
            return
        if t == "if":
            self.compile_expr(stmt["test"])
            j_false = self.emit("JUMP_IF_FALSE", 0)
            self.compile_stmt(stmt["cons"])
            if stmt["alt"] is not None:
                j_end = self.emit("JUMP", 0)
                self.patch(j_false)
                self.compile_stmt(stmt["alt"])
                self.patch(j_end)
            else:
                self.patch(j_false)
            return
        if t == "while":
            start = len(self.code)
            breaks: list[int] = []
            conts: list[int] = []
            self.loops.append((breaks, conts))
            self.compile_expr(stmt["test"])
            j_exit = self.emit("JUMP_IF_FALSE", 0)
            self.compile_stmt(stmt["body"])
            for c in conts:
                self.patch(c, start)
            self.emit("JUMP", start)
            self.patch(j_exit)
            for b in breaks:
                self.patch(b)
            self.loops.pop()
            return
        if t == "for":
            if stmt["init"] is not None:
                self.compile_stmt(stmt["init"])
            start = len(self.code)
            breaks = []
            conts = []
            self.loops.append((breaks, conts))
            j_exit = None
            if stmt["test"] is not None:
                self.compile_expr(stmt["test"])
                j_exit = self.emit("JUMP_IF_FALSE", 0)
            self.compile_stmt(stmt["body"])
            upd_pc = len(self.code)
            for c in conts:
                self.patch(c, upd_pc)
            if stmt["update"] is not None:
                self.compile_expr(stmt["update"])
                self.emit("POP")
            self.emit("JUMP", start)
            if j_exit is not None:
                self.patch(j_exit)
            for b in breaks:
                self.patch(b)
            self.loops.pop()
            return
        if t in ("for_of", "for_in"):
            self.compile_expr(stmt["iter"])
            if t == "for_in":
                self.emit("KEYS")
            self.emit("ITER_NEW")
            start = len(self.code)
            breaks = []
            conts = []
            self.loops.append((breaks, conts))
            j_done = self.emit("ITER_NEXT", 0)
            self.emit("DECL", stmt["name"])
            self.compile_stmt(stmt["body"])
            for c in conts:
                self.patch(c, start)
            self.emit("JUMP", start)
            self.patch(j_done)
            self.emit("POP")  # pop iterator
            for b in breaks:
                self.patch(b)
            self.loops.pop()
            return
        if t == "break":
            if not self.loops:
                raise SyntaxErrorPS("break outside loop")
            self.loops[-1][0].append(self.emit("JUMP", 0))
            return
        if t == "continue":
            if not self.loops:
                raise SyntaxErrorPS("continue outside loop")
            self.loops[-1][1].append(self.emit("JUMP", 0))
            return
        if t == "throw":
            self.compile_expr(stmt["value"])
            self.emit("THROW")
            return
        if t == "try":
            setup = self.emit("SETUP_TRY", 0)
            for s in stmt["body"]:
                self.compile_stmt(s)
            self.emit("POP_TRY")
            j_end = self.emit("JUMP", 0)
            self.patch(setup)
            if stmt["catch_body"] is not None:
                if stmt["catch_param"]:
                    self.emit("DECL", stmt["catch_param"])
                else:
                    self.emit("POP")
                for s in stmt["catch_body"]:
                    self.compile_stmt(s)
            else:
                self.emit("POP")
            self.patch(j_end)
            if stmt["finally_body"] is not None:
                for s in stmt["finally_body"]:
                    self.compile_stmt(s)
            return

    def compile_expr(self, expr: dict[str, Any]) -> None:
        t = expr["t"]
        if t == "lit":
            self.emit("CONST", expr["v"])
            return
        if t == "undef":
            self.emit("UNDEF")
            return
        if t == "id":
            self.emit("LOAD", expr["name"])
            return
        if t == "await":
            self.compile_expr(expr["arg"])
            self.emit("AWAIT")
            return
        if t == "arr":
            self.emit("BUILD_ARR", 0)
            for item in expr["items"]:
                if item["t"] == "spread":
                    self.compile_expr(item["arg"])
                    self.emit("SPREAD_ARR")
                else:
                    self.compile_expr(item)
                    self.emit("BUILD_ARR", -1)  # append to top array
            return
        if t == "obj":
            self.emit("BUILD_OBJ", 0)
            for key, val, is_spread in expr["entries"]:
                if is_spread:
                    self.compile_expr(val)
                    self.emit("SPREAD_OBJ")
                else:
                    self.emit("CONST", key)
                    self.compile_expr(val)
                    self.emit("BUILD_OBJ", -1)  # set key/val on top obj
            return
        if t == "prop":
            self.compile_expr(expr["obj"])
            self.emit("GET_PROP", [expr["prop"], expr.get("opt", False)])
            return
        if t == "idx":
            self.compile_expr(expr["obj"])
            self.compile_expr(expr["idx"])
            self.emit("GET_IDX", expr.get("opt", False))
            return
        if t == "fn_expr":
            sub = Compiler()
            fn_code = sub.compile_program({"body": expr["body"]})
            self.emit("MAKE_FN", {
                "name": expr.get("name", ""),
                "params": expr["params"],
                "code": fn_code,
                "async": expr.get("async", False),
            })
            return
        if t == "unary":
            op = expr["op"]
            if op == "void":
                self.compile_expr(expr["arg"])
                self.emit("POP")
                self.emit("UNDEF")
                return
            self.compile_expr(expr["arg"])
            op_map = {"!": "NOT", "-": "NEG", "+": "POS", "typeof": "TYPEOF"}
            self.emit(op_map[op])
            return
        if t == "bin":
            op = expr["op"]
            if op == "&&":
                self.compile_expr(expr["left"])
                self.emit("DUP")
                j = self.emit("JUMP_IF_FALSE", 0)
                self.emit("POP")
                self.compile_expr(expr["right"])
                self.patch(j)
                return
            if op == "||":
                self.compile_expr(expr["left"])
                self.emit("DUP")
                j = self.emit("JUMP_IF_TRUE", 0)
                self.emit("POP")
                self.compile_expr(expr["right"])
                self.patch(j)
                return
            if op == "??":
                self.compile_expr(expr["left"])
                self.emit("DUP")
                j = self.emit("JUMP_IF_NULLISH", 0)
                j_end = self.emit("JUMP", 0)
                self.patch(j)
                self.emit("POP")
                self.compile_expr(expr["right"])
                self.patch(j_end)
                return
            self.compile_expr(expr["left"])
            self.compile_expr(expr["right"])
            op_map = {
                "+": "ADD", "-": "SUB", "*": "MUL", "/": "DIV", "%": "MOD", "**": "POW",
                "==": "EQ", "!=": "NEQ", "===": "STRICT_EQ", "!==": "STRICT_NEQ",
                "<": "LT", "<=": "LTE", ">": "GT", ">=": "GTE", "in": "IN",
            }
            self.emit(op_map[op])
            return
        if t == "ternary":
            self.compile_expr(expr["test"])
            j_false = self.emit("JUMP_IF_FALSE", 0)
            self.compile_expr(expr["cons"])
            j_end = self.emit("JUMP", 0)
            self.patch(j_false)
            self.compile_expr(expr["alt"])
            self.patch(j_end)
            return
        if t == "assign":
            target = expr["target"]
            op = expr["op"]
            if target["t"] == "id":
                if op == "=":
                    self.compile_expr(expr["value"])
                else:
                    self.emit("LOAD", target["name"])
                    self.compile_expr(expr["value"])
                    self.emit({"": "", "+=": "ADD", "-=": "SUB", "*=": "MUL", "/=": "DIV", "%=": "MOD"}[op])
                self.emit("DUP")
                self.emit("STORE", target["name"])
                return
            if target["t"] == "prop":
                self.compile_expr(target["obj"])
                if op == "=":
                    self.compile_expr(expr["value"])
                else:
                    self.emit("DUP")
                    self.emit("GET_PROP", [target["prop"], False])
                    self.compile_expr(expr["value"])
                    self.emit({"+=": "ADD", "-=": "SUB", "*=": "MUL", "/=": "DIV", "%=": "MOD"}[op])
                self.emit("SET_PROP", target["prop"])
                return
            if target["t"] == "idx":
                self.compile_expr(target["obj"])
                self.compile_expr(target["idx"])
                if op == "=":
                    self.compile_expr(expr["value"])
                else:
                    self.compile_expr(target["obj"])
                    self.compile_expr(target["idx"])
                    self.emit("GET_IDX", False)
                    self.compile_expr(expr["value"])
                    self.emit({"+=": "ADD", "-=": "SUB", "*=": "MUL", "/=": "DIV", "%=": "MOD"}[op])
                self.emit("SET_IDX")
                return
            raise SyntaxErrorPS(f"Invalid assignment target: {target['t']}")
        if t == "update":
            target = expr["arg"]
            bin_op = "ADD" if expr["op"] == "++" else "SUB"
            if target["t"] != "id":
                raise SyntaxErrorPS("Only identifier update supported")
            self.emit("LOAD", target["name"])
            if not expr["prefix"]:
                self.emit("DUP")
            self.emit("CONST", 1)
            self.emit(bin_op)
            if expr["prefix"]:
                self.emit("DUP")
            self.emit("STORE", target["name"])
            return
        if t == "call":
            callee = expr["callee"]
            argc = len(expr["args"])
            if callee["t"] == "prop":
                self.compile_expr(callee["obj"])
                for a in expr["args"]:
                    self.compile_expr(a["arg"] if a["t"] == "spread" else a)
                self.emit("CALL_METHOD", [callee["prop"], argc, callee.get("opt", False)])
            else:
                self.compile_expr(callee)
                for a in expr["args"]:
                    self.compile_expr(a["arg"] if a["t"] == "spread" else a)
                self.emit("CALL", argc)
            return
        if t == "new":
            self.compile_expr(expr["callee"])
            for a in expr["args"]:
                self.compile_expr(a)
            self.emit("NEW", len(expr["args"]))
            return
        raise SyntaxErrorPS(f"Unsupported expression node: {t}")


def compile_source(source: str) -> list[list[Any]]:
    tokens = tokenize(source)
    ast = Parser(tokens).parse_program()
    return Compiler().compile_program(ast)


# ---------------------------------------------------------------------------
# Snapshot Encoding
# ---------------------------------------------------------------------------

def to_bytes(state: dict[str, Any]) -> bytes:
    """Serialize a suspended VM state into build-pinned compressed bytes."""
    envelope = {
        "format": SNAPSHOT_FORMAT,
        "build": BUILD_HASH,
        "state": state,
    }
    raw = json.dumps(envelope, separators=(",", ":")).encode("utf-8")
    return zlib.compress(raw, level=6)


def from_bytes(data: bytes) -> dict[str, Any]:
    """Deserialize and validate a PsychoScript snapshot."""
    try:
        raw = zlib.decompress(data).decode("utf-8")
        envelope = json.loads(raw)
    except Exception as exc:
        raise SnapshotError(f"Malformed snapshot bytes: {exc}") from exc
    if not isinstance(envelope, dict):
        raise SnapshotError("Snapshot envelope must be an object")
    if envelope.get("format") != SNAPSHOT_FORMAT:
        raise SnapshotError(f"Unsupported snapshot format: {envelope.get('format')!r}")
    if envelope.get("build") != BUILD_HASH:
        raise SnapshotError(
            f"Snapshot build mismatch: expected {BUILD_HASH}, got {envelope.get('build')!r}"
        )
    state = envelope.get("state")
    if not isinstance(state, dict):
        raise SnapshotError("Snapshot state missing or invalid")
    return state


# ---------------------------------------------------------------------------
# Truthiness & Value Helpers
# ---------------------------------------------------------------------------

def _is_truthy(v: Any) -> bool:
    if v is None or _IS_UNDEF(v) or v is False:
        return False
    if isinstance(v, (int, float)):
        return v != 0 and not (isinstance(v, float) and math.isnan(v))
    if isinstance(v, str):
        return len(v) > 0
    return True


def _js_str(v: Any) -> str:
    if _IS_UNDEF(v):
        return "undefined"
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, float) and v.is_integer():
        return str(int(v))
    if isinstance(v, (dict, list)):
        try:
            return json.dumps(v)
        except Exception:
            return str(v)
    return str(v)


def _js_num(v: Any) -> float | int:
    if v is None or v is False:
        return 0
    if v is True:
        return 1
    if _IS_UNDEF(v):
        return float("nan")
    if isinstance(v, (int, float)):
        return v
    if isinstance(v, str):
        s = v.strip()
        if not s:
            return 0
        try:
            return int(s)
        except ValueError:
            try:
                return float(s)
            except ValueError:
                return float("nan")
    return float("nan")


def _js_typeof(v: Any) -> str:
    if _IS_UNDEF(v):
        return "undefined"
    if v is None:
        return "object"
    if isinstance(v, bool):
        return "boolean"
    if isinstance(v, (int, float)):
        return "number"
    if isinstance(v, str):
        return "string"
    if isinstance(v, dict) and ("__ps_fn__" in v or "__ps_host__" in v):
        return "function"
    return "object"


# ---------------------------------------------------------------------------
# Resumable Stack VM
# ---------------------------------------------------------------------------

@dataclass
class Limits:
    timeout_ms: int = 30_000
    max_output_bytes: int = 128_000
    max_steps: int = 500_000


class ProgramRun:
    """A compiled, resumable PsychoScript execution."""

    def __init__(
        self,
        runtime: Runtime,
        code: list[list[Any]],
        *,
        state: Optional[dict[str, Any]] = None,
        metadata: Optional[dict[str, Any]] = None,
    ) -> None:
        self.runtime = runtime
        if state is not None:
            self.code = state["code"]
            self.stack: list[Any] = state["stack"]
            self.frames: list[dict[str, Any]] = state["frames"]
            self.envs: dict[str, dict[str, Any]] = state["envs"]
            self.next_env_id: int = state["next_env_id"]
            self.logs: list[dict[str, Any]] = state["logs"]
            self.metadata: Optional[dict[str, Any]] = state.get("metadata")
            self.steps: int = state.get("steps", 0)
            self.iterators: dict[str, dict[str, Any]] = state.get("iterators", {})
            self.next_iter_id: int = state.get("next_iter_id", 1)
        else:
            self.code = code
            self.stack = []
            self.envs = {"0": {"parent": None, "vars": {}}}
            self.next_env_id = 1
            self.frames = [{"code": code, "pc": 0, "env": "0", "handlers": [], "base_stack": 0}]
            self.logs = []
            self.metadata = metadata
            self.steps = 0
            self.iterators = {}
            self.next_iter_id = 1

    def snapshot(self) -> dict[str, Any]:
        """Capture the complete VM state as a JSON-serializable dict."""
        return {
            "code": self.code,
            "stack": self.stack,
            "frames": self.frames,
            "envs": self.envs,
            "next_env_id": self.next_env_id,
            "logs": self.logs,
            "metadata": self.metadata,
            "steps": self.steps,
            "iterators": self.iterators,
            "next_iter_id": self.next_iter_id,
        }

    def snapshot_bytes(self) -> bytes:
        return to_bytes(self.snapshot())

    def _new_env(self, parent: str) -> str:
        eid = str(self.next_env_id)
        self.next_env_id += 1
        self.envs[eid] = {"parent": parent, "vars": {}}
        return eid

    def _lookup(self, env_id: str, name: str) -> Any:
        cur: Optional[str] = env_id
        while cur is not None:
            env = self.envs[cur]
            if name in env["vars"]:
                return env["vars"][name]
            cur = env["parent"]
        if name in self.runtime._host_table:
            return {"__ps_host__": name}
        if name in self.runtime._global_objects:
            return self.runtime._global_objects[name]
        if name == "console":
            return {"__ps_builtin__": "console"}
        if name == "Math":
            return {"__ps_builtin__": "Math"}
        if name == "JSON":
            return {"__ps_builtin__": "JSON"}
        if name == "Object":
            return {"__ps_builtin__": "Object"}
        if name == "Array":
            return {"__ps_builtin__": "Array"}
        if name == "String":
            return {"__ps_builtin__": "String"}
        if name == "Number":
            return {"__ps_builtin__": "Number"}
        raise _ThrowSignal(f"ReferenceError: {name} is not defined")

    def _store(self, env_id: str, name: str, val: Any) -> None:
        cur: Optional[str] = env_id
        while cur is not None:
            env = self.envs[cur]
            if name in env["vars"]:
                env["vars"][name] = val
                return
            cur = env["parent"]
        self.envs[env_id]["vars"][name] = val

    def _call_closure(self, fn_obj: dict[str, Any], args: list[Any]) -> Any:
        """Run a JS closure synchronously using a nested frame boundary."""
        sub_env = self._new_env(fn_obj["env"])
        for idx, (pname, _default) in enumerate(fn_obj["params"]):
            self.envs[sub_env]["vars"][pname] = args[idx] if idx < len(args) else _UNDEFINED
        target_depth = len(self.frames)
        self.frames.append({
            "code": fn_obj["code"],
            "pc": 0,
            "env": sub_env,
            "handlers": [],
            "base_stack": len(self.stack),
        })
        while len(self.frames) > target_depth:
            res = self._step()
            if res is not _NO_RETURN:
                return res
        return _UNDEFINED

    def _invoke(self, callee: Any, args: list[Any]) -> Any:
        if isinstance(callee, dict):
            if "__ps_host__" in callee:
                hname = callee["__ps_host__"]
                hfn = self.runtime._host_table.get(hname)
                if hfn is None:
                    raise _ThrowSignal(f"Host function not found: {hname}")
                return hfn.fn(*args)
            if "__ps_fn__" in callee:
                return self._call_closure(callee["__ps_fn__"], args)
        raise _ThrowSignal(f"TypeError: value is not callable ({_js_typeof(callee)})")

    def _call_method(self, obj: Any, method: str, args: list[Any]) -> Any:
        # Host namespace object (dict of host function refs)
        if isinstance(obj, dict) and "__ps_builtin__" not in obj and method in obj:
            member = obj[method]
            if isinstance(member, dict) and ("__ps_host__" in member or "__ps_fn__" in member):
                return self._invoke(member, args)

        # Built-in namespaces
        if isinstance(obj, dict) and "__ps_builtin__" in obj:
            ns = obj["__ps_builtin__"]
            if ns == "console":
                msg = " ".join(_js_str(a) for a in args)
                self.logs.append({"level": method, "message": msg})
                return _UNDEFINED
            if ns == "Math":
                math_fns = {
                    "abs": abs, "floor": math.floor, "ceil": math.ceil, "round": round,
                    "sqrt": math.sqrt, "pow": pow, "min": min, "max": max,
                    "sin": math.sin, "cos": math.cos, "tan": math.tan, "log": math.log,
                }
                if method in math_fns:
                    return math_fns[method](*[_js_num(a) for a in args])
            if ns == "JSON":
                if method == "stringify":
                    return json.dumps(args[0] if args else None)
                if method == "parse":
                    return json.loads(str(args[0]))
            if ns == "Object":
                target = args[0] if args else {}
                if method == "keys":
                    return list(target.keys()) if isinstance(target, dict) else []
                if method == "values":
                    return list(target.values()) if isinstance(target, dict) else []
                if method == "entries":
                    return [[k, v] for k, v in target.items()] if isinstance(target, dict) else []
            if ns == "Array":
                if method == "isArray":
                    return isinstance(args[0] if args else None, list)
            if ns == "Number":
                if method == "isNaN":
                    v = args[0] if args else None
                    return isinstance(v, float) and math.isnan(v)
                if method == "isInteger":
                    v = args[0] if args else None
                    return isinstance(v, int) or (isinstance(v, float) and v.is_integer())
            raise _ThrowSignal(f"TypeError: {ns}.{method} is not a function")

        # Array methods
        if isinstance(obj, list):
            if method == "push":
                obj.extend(args)
                return len(obj)
            if method == "pop":
                return obj.pop() if obj else _UNDEFINED
            if method == "shift":
                return obj.pop(0) if obj else _UNDEFINED
            if method == "unshift":
                for i, a in enumerate(args):
                    obj.insert(i, a)
                return len(obj)
            if method == "join":
                sep = _js_str(args[0]) if args else ","
                return sep.join(_js_str(x) for x in obj)
            if method == "includes":
                return (args[0] if args else _UNDEFINED) in obj
            if method == "indexOf":
                target = args[0] if args else _UNDEFINED
                try:
                    return obj.index(target)
                except ValueError:
                    return -1
            if method == "slice":
                start = int(args[0]) if len(args) > 0 and args[0] is not None else None
                end = int(args[1]) if len(args) > 1 and args[1] is not None else None
                return obj[start:end]
            if method == "reverse":
                obj.reverse()
                return obj
            if method == "concat":
                res = list(obj)
                for a in args:
                    res.extend(a if isinstance(a, list) else [a])
                return res
            if method == "map":
                cb = args[0]
                return [self._invoke(cb, [item, idx, obj]) for idx, item in enumerate(obj)]
            if method == "filter":
                cb = args[0]
                return [item for idx, item in enumerate(obj) if _is_truthy(self._invoke(cb, [item, idx, obj]))]
            if method == "forEach":
                cb = args[0]
                for idx, item in enumerate(obj):
                    self._invoke(cb, [item, idx, obj])
                return _UNDEFINED
            if method == "find":
                cb = args[0]
                for idx, item in enumerate(obj):
                    if _is_truthy(self._invoke(cb, [item, idx, obj])):
                        return item
                return _UNDEFINED
            if method == "some":
                cb = args[0]
                return any(_is_truthy(self._invoke(cb, [item, idx, obj])) for idx, item in enumerate(obj))
            if method == "every":
                cb = args[0]
                return all(_is_truthy(self._invoke(cb, [item, idx, obj])) for idx, item in enumerate(obj))
            if method == "reduce":
                cb = args[0]
                if len(args) >= 2:
                    acc = args[1]
                    start_i = 0
                else:
                    if not obj:
                        raise _ThrowSignal("TypeError: Reduce of empty array with no initial value")
                    acc = obj[0]
                    start_i = 1
                for idx in range(start_i, len(obj)):
                    acc = self._invoke(cb, [acc, obj[idx], idx, obj])
                return acc
            if method == "sort":
                if args and isinstance(args[0], dict) and ("__ps_fn__" in args[0] or "__ps_host__" in args[0]):
                    from functools import cmp_to_key
                    cb = args[0]
                    obj.sort(key=cmp_to_key(lambda a, b: int(_js_num(self._invoke(cb, [a, b])))))
                else:
                    obj.sort(key=_js_str)
                return obj
            raise _ThrowSignal(f"TypeError: array.{method} is not a function")

        # String methods
        if isinstance(obj, str):
            if method == "trim":
                return obj.strip()
            if method == "toLowerCase":
                return obj.lower()
            if method == "toUpperCase":
                return obj.upper()
            if method == "split":
                sep = _js_str(args[0]) if args else None
                if sep == "":
                    return list(obj)
                return obj.split(sep) if sep is not None else [obj]
            if method == "includes":
                return (_js_str(args[0]) if args else "") in obj
            if method == "startsWith":
                return obj.startswith(_js_str(args[0]) if args else "")
            if method == "endsWith":
                return obj.endswith(_js_str(args[0]) if args else "")
            if method == "replace":
                return obj.replace(_js_str(args[0]), _js_str(args[1]) if len(args) > 1 else "", 1)
            if method == "replaceAll":
                return obj.replace(_js_str(args[0]), _js_str(args[1]) if len(args) > 1 else "")
            if method == "slice":
                start = int(args[0]) if len(args) > 0 else None
                end = int(args[1]) if len(args) > 1 else None
                return obj[start:end]
            if method == "indexOf":
                return obj.find(_js_str(args[0]) if args else "")
            if method == "repeat":
                return obj * int(args[0] if args else 0)
            raise _ThrowSignal(f"TypeError: string.{method} is not a function")

        # Number methods
        if isinstance(obj, (int, float)):
            if method == "toFixed":
                digits = int(args[0]) if args else 0
                return f"{obj:.{digits}f}"
            if method == "toString":
                return _js_str(obj)

        raise _ThrowSignal(f"TypeError: cannot call method '{method}' on {_js_typeof(obj)}")

    def _get_prop(self, obj: Any, prop: str, opt: bool = False) -> Any:
        if obj is None or _IS_UNDEF(obj):
            if opt:
                return _UNDEFINED
            raise _ThrowSignal(f"TypeError: Cannot read properties of {_js_str(obj)} (reading '{prop}')")
        if isinstance(obj, dict) and "__ps_builtin__" in obj:
            ns = obj["__ps_builtin__"]
            if ns == "Math":
                consts = {"PI": math.pi, "E": math.e, "SQRT2": math.sqrt(2)}
                if prop in consts:
                    return consts[prop]
            return obj
        if isinstance(obj, dict):
            return obj.get(prop, _UNDEFINED)
        if isinstance(obj, (list, str)) and prop == "length":
            return len(obj)
        return _UNDEFINED

    def _step(self) -> Any:
        frame = self.frames[-1]
        code = frame["code"]
        pc = frame["pc"]
        if pc >= len(code):
            self.frames.pop()
            return _UNDEFINED
        op, arg = code[pc]
        frame["pc"] = pc + 1
        self.steps += 1
        if self.steps > self.runtime.limits.max_steps:
            raise PsychoScriptError(f"Execution exceeded max_steps ({self.runtime.limits.max_steps})", "RangeError")

        st = self.stack
        if op == "CONST":
            st.append(arg)
        elif op == "UNDEF":
            st.append(_UNDEFINED)
        elif op == "POP":
            if st:
                st.pop()
        elif op == "DUP":
            st.append(st[-1])
        elif op == "LOAD":
            st.append(self._lookup(frame["env"], arg))
        elif op == "DECL":
            self.envs[frame["env"]]["vars"][arg] = st.pop()
        elif op == "STORE":
            self._store(frame["env"], arg, st.pop())
        elif op == "GET_PROP":
            prop, opt = arg
            st.append(self._get_prop(st.pop(), prop, opt))
        elif op == "SET_PROP":
            val = st.pop()
            obj = st.pop()
            if not isinstance(obj, dict):
                raise _ThrowSignal("TypeError: Cannot set property on non-object")
            obj[arg] = val
            st.append(val)
        elif op == "GET_IDX":
            idx = st.pop()
            obj = st.pop()
            if obj is None or _IS_UNDEF(obj):
                if arg:
                    st.append(_UNDEFINED)
                else:
                    raise _ThrowSignal(f"TypeError: Cannot read index of {_js_str(obj)}")
            elif isinstance(obj, (list, str)):
                i = int(idx)
                st.append(obj[i] if 0 <= i < len(obj) else _UNDEFINED)
            elif isinstance(obj, dict):
                st.append(obj.get(_js_str(idx), _UNDEFINED))
            else:
                st.append(_UNDEFINED)
        elif op == "SET_IDX":
            val = st.pop()
            idx = st.pop()
            obj = st.pop()
            if isinstance(obj, list):
                i = int(idx)
                if 0 <= i < len(obj):
                    obj[i] = val
                elif i == len(obj):
                    obj.append(val)
            elif isinstance(obj, dict):
                obj[_js_str(idx)] = val
            else:
                raise _ThrowSignal("TypeError: Cannot set index on value")
            st.append(val)
        elif op == "BUILD_ARR":
            if arg == 0:
                st.append([])
            else:
                val = st.pop()
                st[-1].append(val)
        elif op == "SPREAD_ARR":
            val = st.pop()
            if isinstance(val, list):
                st[-1].extend(val)
        elif op == "BUILD_OBJ":
            if arg == 0:
                st.append({})
            else:
                val = st.pop()
                key = st.pop()
                st[-1][key] = val
        elif op == "SPREAD_OBJ":
            val = st.pop()
            if isinstance(val, dict):
                st[-1].update(val)
        elif op == "ADD":
            b, a = st.pop(), st.pop()
            if isinstance(a, str) or isinstance(b, str):
                st.append(_js_str(a) + _js_str(b))
            else:
                st.append(_js_num(a) + _js_num(b))
        elif op == "SUB":
            b, a = st.pop(), st.pop()
            st.append(_js_num(a) - _js_num(b))
        elif op == "MUL":
            b, a = st.pop(), st.pop()
            st.append(_js_num(a) * _js_num(b))
        elif op == "DIV":
            b, a = st.pop(), st.pop()
            bn = _js_num(b)
            st.append(float("inf") if bn == 0 else _js_num(a) / bn)
        elif op == "MOD":
            b, a = st.pop(), st.pop()
            st.append(_js_num(a) % _js_num(b))
        elif op == "POW":
            b, a = st.pop(), st.pop()
            st.append(_js_num(a) ** _js_num(b))
        elif op == "EQ" or op == "STRICT_EQ":
            b, a = st.pop(), st.pop()
            st.append(a == b and type(a) is type(b) if op == "STRICT_EQ" else a == b)
        elif op == "NEQ" or op == "STRICT_NEQ":
            b, a = st.pop(), st.pop()
            st.append(not (a == b and type(a) is type(b)) if op == "STRICT_NEQ" else a != b)
        elif op == "LT":
            b, a = st.pop(), st.pop()
            st.append(a < b)
        elif op == "LTE":
            b, a = st.pop(), st.pop()
            st.append(a <= b)
        elif op == "GT":
            b, a = st.pop(), st.pop()
            st.append(a > b)
        elif op == "GTE":
            b, a = st.pop(), st.pop()
            st.append(a >= b)
        elif op == "IN":
            b, a = st.pop(), st.pop()
            st.append(_js_str(a) in b if isinstance(b, dict) else a in b if isinstance(b, list) else False)
        elif op == "NEG":
            st.append(-_js_num(st.pop()))
        elif op == "POS":
            st.append(+_js_num(st.pop()))
        elif op == "NOT":
            st.append(not _is_truthy(st.pop()))
        elif op == "TYPEOF":
            st.append(_js_typeof(st.pop()))
        elif op == "JUMP":
            frame["pc"] = arg
        elif op == "JUMP_IF_FALSE":
            if not _is_truthy(st.pop()):
                frame["pc"] = arg
        elif op == "JUMP_IF_TRUE":
            if _is_truthy(st.pop()):
                frame["pc"] = arg
        elif op == "JUMP_IF_NULLISH":
            v = st.pop()
            if v is None or _IS_UNDEF(v):
                frame["pc"] = arg
        elif op == "MAKE_FN":
            st.append({"__ps_fn__": {**arg, "env": frame["env"]}})
        elif op == "CALL":
            saved_pc = pc
            saved_stack = list(st)
            args = [st.pop() for _ in range(arg)][::-1]
            callee = st.pop()
            try:
                st.append(self._invoke(callee, args))
            except SuspendSignal:
                frame["pc"] = saved_pc
                self.stack = saved_stack
                raise
        elif op == "CALL_METHOD":
            method, argc, opt = arg
            saved_pc = pc
            saved_stack = list(st)
            args = [st.pop() for _ in range(argc)][::-1]
            obj = st.pop()
            if (obj is None or _IS_UNDEF(obj)) and opt:
                st.append(_UNDEFINED)
            else:
                try:
                    st.append(self._call_method(obj, method, args))
                except SuspendSignal:
                    frame["pc"] = saved_pc
                    self.stack = saved_stack
                    raise
        elif op == "AWAIT":
            # Host calls already resolve or raise SuspendSignal; pass through cleanly.
            pass
        elif op == "NEW":
            args = [st.pop() for _ in range(arg)][::-1]
            callee = st.pop()
            if isinstance(callee, dict) and callee.get("__ps_builtin__") == "Object":
                st.append({})
            elif isinstance(callee, dict) and callee.get("__ps_builtin__") == "Array":
                st.append(list(args))
            else:
                st.append(self._invoke(callee, args))
        elif op == "KEYS":
            obj = st.pop()
            st.append(list(obj.keys()) if isinstance(obj, dict) else [])
        elif op == "ITER_NEW":
            seq = st.pop()
            items = list(seq) if isinstance(seq, (list, str)) else list(seq.keys()) if isinstance(seq, dict) else []
            iid = str(self.next_iter_id)
            self.next_iter_id += 1
            self.iterators[iid] = {"items": items, "idx": 0}
            st.append(iid)
        elif op == "ITER_NEXT":
            iid = st[-1]
            it = self.iterators[iid]
            if it["idx"] >= len(it["items"]):
                frame["pc"] = arg
            else:
                val = it["items"][it["idx"]]
                it["idx"] += 1
                st.append(val)
        elif op == "SETUP_TRY":
            frame["handlers"].append({"catch_pc": arg, "stack_len": len(st)})
        elif op == "POP_TRY":
            if frame["handlers"]:
                frame["handlers"].pop()
        elif op == "THROW":
            raise _ThrowSignal(st.pop())
        elif op == "RETURN":
            val = st.pop() if st else _UNDEFINED
            self.frames.pop()
            return val
        else:
            raise PsychoScriptError(f"Unknown opcode: {op}", "InternalError")
        return _NO_RETURN

    def run(self) -> dict[str, Any]:
        """Run the VM until completion, error, timeout, or SuspendSignal."""
        deadline = time.monotonic() + (self.runtime.limits.timeout_ms / 1000.0)
        try:
            while self.frames:
                if time.monotonic() > deadline:
                    return {
                        "ok": False,
                        "error": {"kind": "TimeoutError", "message": f"Exceeded {self.runtime.limits.timeout_ms}ms"},
                        "logs": self.logs,
                        "metadata": self.metadata,
                    }
                try:
                    res = self._step()
                    if res is not _NO_RETURN and not self.frames:
                        out_val = None if _IS_UNDEF(res) else res
                        return {
                            "ok": True,
                            "value": out_val,
                            "logs": self.logs,
                            "metadata": self.metadata,
                        }
                except _ThrowSignal as sig:
                    handled = False
                    while self.frames:
                        f = self.frames[-1]
                        if f["handlers"]:
                            h = f["handlers"].pop()
                            del self.stack[h["stack_len"]:]
                            self.stack.append(sig.value)
                            f["pc"] = h["catch_pc"]
                            handled = True
                            break
                        self.frames.pop()
                    if not handled:
                        return {
                            "ok": False,
                            "error": {"kind": "Error", "message": _js_str(sig.value)},
                            "logs": self.logs,
                            "metadata": self.metadata,
                        }
            return {"ok": True, "value": None, "logs": self.logs, "metadata": self.metadata}
        except SuspendSignal as sig:
            snap_bytes = self.snapshot_bytes()
            return {
                "ok": False,
                "suspended": True,
                "reason": sig.reason,
                "snapshot": base64.b64encode(snap_bytes).decode("ascii"),
                "snapshot_bytes": len(snap_bytes),
                "logs": self.logs,
                "metadata": self.metadata,
            }
        except PsychoScriptError as exc:
            return {
                "ok": False,
                "error": {"kind": exc.kind, "message": str(exc)},
                "logs": self.logs,
                "metadata": self.metadata,
            }
        except Exception as exc:
            return {
                "ok": False,
                "error": {"kind": type(exc).__name__, "message": str(exc)},
                "logs": self.logs,
                "metadata": self.metadata,
            }


_NO_RETURN = object()


class Runtime:
    """Confined PsychoScript runtime that binds host functions and runs/resumes programs."""

    def __init__(
        self,
        globals_map: Optional[dict[str, Any]] = None,
        limits: Optional[Limits] = None,
    ) -> None:
        self.limits = limits or Limits()
        self._host_table: dict[str, HostFn] = {}
        self._global_objects: dict[str, Any] = {}
        if globals_map:
            self._register_globals(globals_map)

    def _register_globals(self, globals_map: dict[str, Any], prefix: str = "") -> None:
        for key, val in globals_map.items():
            full = f"{prefix}.{key}" if prefix else key
            if isinstance(val, HostFn):
                self._host_table[full] = val
                if not prefix:
                    self._global_objects[key] = {"__ps_host__": full}
            elif callable(val):
                self._host_table[full] = HostFn(fn=val, name=full)
                if not prefix:
                    self._global_objects[key] = {"__ps_host__": full}
            elif isinstance(val, dict):
                self._register_globals(val, prefix=full)
                if not prefix:
                    self._global_objects[key] = self._build_namespace_proxy(val, prefix=full)
            else:
                if not prefix:
                    self._global_objects[key] = val

    def _build_namespace_proxy(self, mapping: dict[str, Any], prefix: str) -> dict[str, Any]:
        proxy: dict[str, Any] = {}
        for k, v in mapping.items():
            full = f"{prefix}.{k}"
            if isinstance(v, HostFn) or callable(v):
                proxy[k] = {"__ps_host__": full}
            elif isinstance(v, dict):
                proxy[k] = self._build_namespace_proxy(v, prefix=full)
            else:
                proxy[k] = v
        return proxy

    def program(self, code: str, *, metadata: Optional[dict[str, Any]] = None) -> ProgramRun:
        bytecode = compile_source(code)
        return ProgramRun(self, bytecode, metadata=metadata)

    def execute(self, code: str, *, metadata: Optional[dict[str, Any]] = None) -> dict[str, Any]:
        try:
            run = self.program(code, metadata=metadata)
        except PsychoScriptError as exc:
            return {
                "ok": False,
                "error": {"kind": exc.kind, "message": str(exc)},
                "logs": [],
                "metadata": metadata,
            }
        return run.run()

    def resume(self, snapshot: bytes | str | dict[str, Any]) -> ProgramRun:
        if isinstance(snapshot, str):
            raw = base64.b64decode(snapshot.encode("ascii"))
            state = from_bytes(raw)
        elif isinstance(snapshot, (bytes, bytearray)):
            state = from_bytes(bytes(snapshot))
        elif isinstance(snapshot, dict):
            state = snapshot
        else:
            raise SnapshotError(f"Unsupported snapshot type: {type(snapshot).__name__}")
        return ProgramRun(self, [], state=state)
