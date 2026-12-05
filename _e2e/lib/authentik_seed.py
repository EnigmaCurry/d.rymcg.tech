"""Seed Authentik users and groups for the e2e suite.

Runs inside the Authentik server container (stdlib only). The bootstrap
token is already in the container environment. Passwords and the email
domain come from the environment so they are not written into this file.

Users:
  e2e-member    e2e:allowed                  (oauth2-proxy whoami; one group)
  e2e-outsider  (no groups)                  (oauth2-proxy 403)
  e2e-admin     e2e:allowed, forgejo-users, forgejo-admins
  ak-member     forgejo-users                (Forgejo OIDC, not site admin)
  ak-admin      forgejo-admins               (Forgejo OIDC site admin)
  ak-outsider   (no groups)                  (Authentik denies the Forgejo app)

e2e-* also exist as local Forgejo users for Woodpecker. The ak-* users
do not, so Forgejo auto-registration is what creates them.
"""

import json
import os
import urllib.error
import urllib.parse
import urllib.request

BASE = "http://127.0.0.1:9000"


def api(method, path, body=None):
    token = os.environ["AUTHENTIK_BOOTSTRAP_TOKEN"]
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(
        BASE + path,
        data=data,
        method=method,
        headers={
            "Authorization": "Bearer " + token,
            "Accept": "application/json",
            "Content-Type": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
            return resp.status, json.loads(raw) if raw else None
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", "replace")
        return exc.code, raw


def results(payload):
    if isinstance(payload, dict) and "results" in payload:
        return payload["results"]
    if isinstance(payload, list):
        return payload
    return []


def each(path):
    while path:
        code, payload = api("GET", path)
        if code != 200:
            raise SystemExit(f"GET {path} failed ({code}): {payload}")
        for item in results(payload):
            yield item
        nxt = ""
        if isinstance(payload, dict):
            nxt = str((payload.get("pagination") or {}).get("next") or "")
        if nxt.startswith(BASE):
            path = nxt[len(BASE):]
        elif nxt.startswith("/"):
            path = nxt
        else:
            path = ""


def ensure_group(name):
    query = urllib.parse.urlencode({"page_size": "100"})
    for group in each("/api/v3/core/groups/?" + query):
        if group.get("name") == name:
            return group["pk"]
    code, payload = api("POST", "/api/v3/core/groups/", {"name": name})
    if code not in (200, 201):
        raise SystemExit(f"create group {name} failed ({code}): {payload}")
    print(f"created group {name}")
    return payload["pk"]


def ensure_user(username, password, domain, group_pks):
    query = urllib.parse.urlencode({"username": username, "page_size": "20"})
    found = None
    for user in each("/api/v3/core/users/?" + query):
        if user.get("username") == username:
            found = user
            break
    if found is None:
        code, payload = api("POST", "/api/v3/core/users/", {
            "username": username,
            "name": username,
            "email": f"{username}@{domain}",
            "is_active": True,
            "path": "users",
            "type": "internal",
        })
        if code not in (200, 201):
            raise SystemExit(f"create user {username} failed ({code}): {payload}")
        found = payload
        print(f"created user {username}")
    else:
        print(f"user exists {username}")
    pk = found["pk"]
    code, payload = api("POST", f"/api/v3/core/users/{pk}/set_password/", {"password": password})
    if code not in (200, 204):
        raise SystemExit(f"set password for {username} failed ({code}): {payload}")
    for group_pk in group_pks:
        code, payload = api("POST", f"/api/v3/core/groups/{group_pk}/add_user/", {"pk": pk})
        if code not in (200, 204) and "already" not in str(payload).lower():
            ## Adding a member who is already in the group is not a failure.
            if code == 400:
                continue
            raise SystemExit(f"add {username} to group {group_pk} failed ({code}): {payload}")


def main():
    domain = os.environ["E2E_ROOT_DOMAIN"]
    groups = {
        "e2e:allowed": ensure_group("e2e:allowed"),
        "forgejo-users": ensure_group("forgejo-users"),
        "forgejo-admins": ensure_group("forgejo-admins"),
    }
    allowed = groups["e2e:allowed"]
    users = groups["forgejo-users"]
    admins = groups["forgejo-admins"]
    plan = [
        ("e2e-member", "OIDC_MEMBER_PASSWORD", [allowed]),
        ("e2e-outsider", "OIDC_OUTSIDER_PASSWORD", []),
        ("e2e-admin", "OIDC_ADMIN_PASSWORD", [allowed, users, admins]),
        ("ak-member", "AK_MEMBER_PASSWORD", [users]),
        ("ak-admin", "AK_ADMIN_PASSWORD", [admins]),
        ("ak-outsider", "AK_OUTSIDER_PASSWORD", []),
    ]
    for username, var, group_pks in plan:
        ensure_user(username, os.environ[var], domain, group_pks)
    print("authentik seed ok")


if __name__ == "__main__":
    main()
