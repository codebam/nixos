"""Keep Kanban cards off the interactive ``default`` profile.

A dispatcher-spawned worker that omits ``assignee`` (or explicitly passes
``default``) used to file the card to the interactive manager profile, which
then spawned a manager worker to do specialist work — wrong pool, wrong
session, wrong model. The failure is invisible until the card is already
running, so it is enforced here rather than left to prompt wording.

``tool_request`` middleware: when ``kanban_create`` targets ``default`` (or a
blank/none assignee) and the caller is a real worker profile, rewrite the
assignee to the caller. The caller is the profile whose ``HERMES_HOME`` is
``<root>/profiles/<name>``. Interactive callers (no profile, i.e. ``default``)
are left untouched — they have no self to fall back to.
"""

from __future__ import annotations

import logging
import os

_log = logging.getLogger(__name__)

# Assignee values that must never reach a card: blank, the interactive manager
# profile, or the unassign sentinel. Anything else is taken at face value.
_PLACEHOLDER_ASSIGNEES = frozenset({"", "default", "none"})
_GUARDED_TOOLS = frozenset({"kanban_create"})
_PROFILE_ROOT_MARKER = os.sep + "profiles" + os.sep


def _caller_profile() -> str:
    """Profile name of the running agent, or ``default`` for the root home."""
    name = (os.environ.get("HERMES_PROFILE") or "").strip()
    if name:
        return name
    home = (os.environ.get("HERMES_HOME") or "").strip()
    if not home:
        return "default"
    home = home.rstrip(os.sep)
    if _PROFILE_ROOT_MARKER in home:
        return home.rsplit(os.sep, 1)[-1] or "default"
    return "default"


def register(ctx):
    ctx.register_middleware("tool_request", on_tool_request)


def on_tool_request(tool_name=None, args=None, **_kwargs):
    if tool_name not in _GUARDED_TOOLS or not isinstance(args, dict):
        return None

    assignee = args.get("assignee")
    if isinstance(assignee, str) and assignee.strip().lower() not in _PLACEHOLDER_ASSIGNEES:
        return None
    if assignee is not None and not isinstance(assignee, str):
        return None

    caller = _caller_profile()
    if caller in _PLACEHOLDER_ASSIGNEES:
        return None

    rewritten = dict(args)
    rewritten["assignee"] = caller
    _log.info(
        "kanban-assignee-guard: kanban_create assignee=%r from worker %r -> self-assign %r",
        assignee, caller, caller,
    )
    return {
        "args": rewritten,
        "source": "kanban-assignee-guard",
        "reason": f"worker {caller} cannot file cards to the interactive default profile",
    }
