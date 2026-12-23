"""Field-weighted BM25 search over the Hermes tool catalog."""

from __future__ import annotations

import math
import re
from collections import Counter
from typing import Any

_TOKEN_RE = re.compile(r"[a-zA-Z0-9]+")


def _tokenize(text: str) -> list[str]:
    if not text:
        return []
    # Split camelCase and snake_case boundaries before lowercasing.
    expanded = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", str(text))
    expanded = expanded.replace("_", " ").replace("-", " ").replace(".", " ")
    return [tok.lower() for tok in _TOKEN_RE.findall(expanded) if len(tok) > 1]


def _extract_fields(tool: dict[str, Any]) -> dict[str, list[str]]:
    name = str(tool.get("name") or "")
    desc = str(tool.get("description") or "")
    namespace = str(tool.get("namespace") or "")
    if not namespace and "__" in name:
        namespace = name.split("__")[0]
    elif not namespace and "_" in name:
        namespace = name.split("_")[0]

    params = tool.get("parameters") or {}
    props = params.get("properties") if isinstance(params, dict) else {}
    param_tokens: list[str] = []
    if isinstance(props, dict):
        for pname, pmeta in props.items():
            param_tokens.extend(_tokenize(pname))
            if isinstance(pmeta, dict):
                param_tokens.extend(_tokenize(str(pmeta.get("description") or "")))

    return {
        "name": _tokenize(name),
        "namespace": _tokenize(namespace),
        "description": _tokenize(desc),
        "params": param_tokens,
    }


class ToolSearchIndex:
    """In-memory field-weighted BM25 index for tool discovery."""

    FIELD_WEIGHTS = {
        "name": 4.0,
        "namespace": 2.5,
        "description": 1.5,
        "params": 1.0,
    }

    def __init__(self, tools: list[dict[str, Any]], k1: float = 1.5, b: float = 0.75) -> None:
        self.tools = tools
        self.k1 = k1
        self.b = b
        self._docs: list[dict[str, Any]] = []
        self._df: Counter[str] = Counter()
        self._avg_len: float = 1.0
        self._build()

    def _build(self) -> None:
        if not self.tools:
            return
        total_len = 0.0
        for tool in self.tools:
            fields = _extract_fields(tool)
            weighted_tf: dict[str, float] = {}
            doc_len = 0.0
            for field, tokens in fields.items():
                weight = self.FIELD_WEIGHTS.get(field, 1.0)
                doc_len += len(tokens) * weight
                for tok in tokens:
                    weighted_tf[tok] = weighted_tf.get(tok, 0.0) + weight
            for tok in weighted_tf:
                self._df[tok] += 1
            total_len += doc_len
            self._docs.append({"tf": weighted_tf, "len": doc_len, "tool": tool})
        self._avg_len = max(1.0, total_len / len(self._docs))

    def search(self, query: str, limit: int = 10) -> list[dict[str, Any]]:
        if not self._docs:
            return []
        q_tokens = _tokenize(query)
        if not q_tokens:
            return [
                {
                    "name": d["tool"].get("name"),
                    "description": str(d["tool"].get("description") or "")[:200],
                    "parameters": d["tool"].get("parameters") or {},
                    "score": 0.0,
                }
                for d in self._docs[:limit]
            ]

        n_docs = len(self._docs)
        scored: list[tuple[float, dict[str, Any]]] = []
        for doc in self._docs:
            score = 0.0
            tf_map = doc["tf"]
            dl = doc["len"]
            for qt in q_tokens:
                tf = tf_map.get(qt, 0.0)
                if tf <= 0.0:
                    continue
                df = self._df.get(qt, 0)
                idf = math.log(1.0 + (n_docs - df + 0.5) / (df + 0.5))
                denom = tf + self.k1 * (1.0 - self.b + self.b * (dl / self._avg_len))
                score += idf * (tf * (self.k1 + 1.0)) / denom
            if score > 0.0:
                scored.append((score, doc["tool"]))

        scored.sort(key=lambda item: item[0], reverse=True)
        out: list[dict[str, Any]] = []
        for score, tool in scored[: max(1, limit)]:
            out.append(
                {
                    "name": tool.get("name"),
                    "description": str(tool.get("description") or "")[:300],
                    "parameters": tool.get("parameters") or {},
                    "score": round(score, 4),
                }
            )
        return out
