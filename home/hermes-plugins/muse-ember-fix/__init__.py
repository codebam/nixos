RULE = (
    "\n\n[Execution discipline]\n"
    "- Never output a plan, status update, or intent to act without a tool call in the same response.\n"
    "- If more steps remain, invoke the next tool immediately instead of narrating what you will do next.\n"
    "- Only end your turn with plain text once the task is complete and verified, or if you are genuinely blocked and need user input."
)

def register(ctx):
    ctx.register_middleware("llm_request", on_llm_request)

def on_llm_request(**kwargs):
    model = (kwargs.get("model") or "").lower()
    if "muse-ember" not in model:
        return None

    request = dict(kwargs["request"])

    if "messages" in request and isinstance(request["messages"], list):
        messages = [dict(m) for m in request["messages"]]
        if messages and messages[0].get("role") in ("system", "developer"):
            content = messages[0].get("content")
            if isinstance(content, str) and RULE not in content:
                messages[0]["content"] = content + RULE
            elif isinstance(content, list):
                messages[0]["content"] = list(content) + [{"type": "text", "text": RULE}]
        request["messages"] = messages
    elif isinstance(request.get("instructions"), str) and RULE not in request["instructions"]:
        request["instructions"] = request["instructions"] + RULE

    return {
        "request": request,
        "source": "muse-ember-fix",
        "reason": "append tool-continuation rule for muse-ember",
    }
