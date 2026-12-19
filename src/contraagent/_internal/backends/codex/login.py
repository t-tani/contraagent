"""A Codex login: the file Codex keeps it in (`auth.json` in `CODEX_HOME`), which a confined launch
gets a copy of, and what such a file names."""

from __future__ import annotations

import base64
import json
import re
from datetime import UTC, datetime

from contraagent._internal.backends.launch import Login

#: The file of a login in `CODEX_HOME` (with `cli_auth_credentials_store = "file"`, the default).
AUTH = "auth.json"

#: `last_refresh` as Codex writes it: RFC 3339 in UTC, with up to nine digits of a second.
_STAMP = re.compile(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,9}))?Z")


def _claims(token: str) -> dict:
    """The claims of a JSON Web Token, read without checking its signature; empty when it is not
    one."""
    try:
        body = token.split(".")[1]
        found = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))
    except (IndexError, ValueError):
        return {}
    return found if isinstance(found, dict) else {}


def _millis(stamp: object) -> int | None:
    """`last_refresh` in milliseconds since the epoch; None when it is not one."""
    found = _STAMP.fullmatch(stamp) if isinstance(stamp, str) else None
    if found is None:
        return None
    try:
        at = datetime.strptime(found[1], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=UTC)
    except ValueError:
        return None
    return int(at.timestamp()) * 1000 + int((found[2] or "0").ljust(3, "0")[:3])


def read_auth(data: bytes) -> Login | None:
    """What an `auth.json` of a ChatGPT login names: its account, the `account_id` of its tokens
    with the `email` of its ID token (a workspace's account id is its members' alike), None when
    either is missing; and its `last_refresh`, which a refresh moves on. None when `data` is not
    such a file: JSON whose `tokens` hold an ID token, an access token and a refresh token, with a
    `last_refresh` time."""
    try:
        found = json.loads(data)
    except ValueError:
        return None
    tokens = found.get("tokens") if isinstance(found, dict) else None
    if not isinstance(tokens, dict):
        return None
    if not all(isinstance(tokens.get(k), str) and tokens[k] for k in ("id_token", "access_token", "refresh_token")):
        return None
    fresh = _millis(found.get("last_refresh"))
    if fresh is None:
        return None
    account, email = tokens.get("account_id"), _claims(tokens["id_token"]).get("email")
    named = isinstance(account, str) and account and isinstance(email, str) and email
    return Login(f"{account} {email}" if named else None, fresh)
