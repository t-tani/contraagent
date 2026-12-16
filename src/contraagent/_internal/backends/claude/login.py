"""A Claude Code /login: its account, read from the file Claude Code keeps it in, and its
tokens' file (`.credentials.json`), which a confined launch gets a copy of."""

from __future__ import annotations

import json
from pathlib import Path

from contraagent._internal.backends.launch import ACCOUNT_UUID, Login, account_digest

#: The file of a /login's tokens in Claude Code's config directory, on Linux (macOS keeps them in
#: the keychain, and a worker that confines runs on Linux).
CREDENTIALS = ".credentials.json"


def login_account(config_dir: str | None) -> str:
    """The account of the /login in `config_dir` (Claude Code keeps it in `.claude.json`
    there, or in `~/.claude.json` with none), as `account_digest` of its `accountUuid`; ''
    with no login."""
    path = Path(config_dir) / ".claude.json" if config_dir else Path.home() / ".claude.json"
    try:
        found = json.loads(path.read_text(encoding="utf-8")).get("oauthAccount") or {}
    except (OSError, ValueError, AttributeError):
        return ""
    return account_digest(ACCOUNT_UUID, str(found.get("accountUuid") or "")) if isinstance(found, dict) else ""


def read_credentials(data: bytes) -> Login | None:
    """What a `.credentials.json` names: the account of its `claudeAiOauth` (its `accountUuid`,
    None when it holds none) and its `expiresAt`, which a refresh moves on. None when `data` is not
    such a file: JSON whose `claudeAiOauth` holds an access token, a refresh token and an expiry."""
    try:
        found = json.loads(data).get("claudeAiOauth")
    except (ValueError, AttributeError):
        return None
    if not isinstance(found, dict):
        return None
    access, refresh, expires = found.get("accessToken"), found.get("refreshToken"), found.get("expiresAt")
    if not (isinstance(access, str) and access and isinstance(refresh, str) and refresh):
        return None
    if not isinstance(expires, int) or isinstance(expires, bool):
        return None
    account = found.get("accountUuid")
    return Login(account if isinstance(account, str) and account else None, expires)
