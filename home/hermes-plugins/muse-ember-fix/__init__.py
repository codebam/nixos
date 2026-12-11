RULE = (
    "\n\n[Execution discipline]\n"
    "- Never output a plan, status update, or intent to act without a tool call in the same response.\n"
    "- If more steps remain, invoke the next tool immediately instead of narrating what you will do next.\n"
    "- Only end your turn with plain text once the task is complete and verified, or if you are genuinely blocked and need user input."
)

def register(ctx):
    ctx.register_middleware("llm_request", on_llm_request)

def on_llm_request(**kwargs):
    raw_model = kwargs.get("model")
    if not isinstance(raw_model, str) or "muse-ember" not in raw_model.lower():
        return None

    raw_request = kwargs.get("request")
    if not isinstance(raw_request, dict):
        return None

    request = dict(raw_request)
    modified = False

    if "messages" in request and isinstance(request["messages"], list):
        messages = [dict(m) if isinstance(m, dict) else m for m in request["messages"]]
        if messages and isinstance(messages[0], dict) and messages[0].get("role") in ("system", "developer"):
            content = messages[0].get("content")
            if isinstance(content, str) and RULE not in content:
                messages[0]["content"] = content + RULE
                modified = True
            elif isinstance(content, list):
                already = any(
                    isinstance(part, dict) and isinstance(part.get("text"), str) and RULE in part["text"]
                    for part in content
                )
                if not already:
                    messages[0]["content"] = list(content) + [{"type": "text", "text": RULE}]
                    modified = True
        if modified:
            request["messages"] = messages
    elif isinstance(request.get("instructions"), str) and RULE not in request["instructions"]:
        request["instructions"] = request["instructions"] + RULE
        modified = True

    if not modified:
        return None

    return {
        "request": request,
        "source": "muse-ember-fix",
        "reason": "append tool-continuation rule for muse-ember",
    }
