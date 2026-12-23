"""Small Authentik admin calls for the e2e suite.

Runs inside the Authentik server container (stdlib only). The bootstrap
token is already in the container environment.

Usage:
  authentik_admin.py remove-group USER GROUP
  authentik_admin.py add-group USER GROUP
  authentik_admin.py set-active USER true|false
  authentik_admin.py user-active USER
  authentik_admin.py set-invalidation-flow SLUG
  authentik_admin.py show-invalidation
"""

import json
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = "http://127.0.0.1:9000"


def api(method, path, body=None):
    import os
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


def rows(payload):
    if isinstance(payload, dict) and "results" in payload:
        return payload["results"]
    if isinstance(payload, list):
        return payload
    return []


def find_user(username):
    query = urllib.parse.urlencode({"username": username, "page_size": "20"})
    code, payload = api("GET", "/api/v3/core/users/?" + query)
    if code != 200:
        raise SystemExit(f"list users failed ({code}): {payload}")
    for user in rows(payload):
        if user.get("username") == username:
            return user
    raise SystemExit(f"no authentik user {username}")


def find_group(name):
    code, payload = api("GET", "/api/v3/core/groups/?page_size=100")
    if code != 200:
        raise SystemExit(f"list groups failed ({code}): {payload}")
    for group in rows(payload):
        if group.get("name") == name:
            return group
    raise SystemExit(f"no authentik group {name}")


def find_flow(slug):
    query = urllib.parse.urlencode({"slug": slug, "page_size": "20"})
    code, payload = api("GET", "/api/v3/flows/instances/?" + query)
    if code != 200:
        raise SystemExit(f"list flows failed ({code}): {payload}")
    for flow in rows(payload):
        if flow.get("slug") == slug:
            return flow
    raise SystemExit(f"no authentik flow {slug}")


def providers():
    code, payload = api("GET", "/api/v3/providers/oauth2/?page_size=50")
    if code != 200:
        raise SystemExit(f"list providers failed ({code}): {payload}")
    return [item for item in rows(payload) if item.get("name") in ("oauth2-proxy", "forgejo")]


def flow_pk(value):
    if isinstance(value, dict):
        return value.get("pk")
    return value


def main(argv):
    if not argv:
        raise SystemExit(__doc__.strip())
    cmd = argv[0]
    if cmd in ("remove-group", "add-group"):
        user = find_user(argv[1])
        group = find_group(argv[2])
        action = "remove_user" if cmd == "remove-group" else "add_user"
        code, payload = api("POST", f"/api/v3/core/groups/{group['pk']}/{action}/", {"pk": user["pk"]})
        if code not in (200, 204) and "already" not in str(payload).lower() and code != 400:
            raise SystemExit(f"{cmd} failed ({code}): {payload}")
        print(f"{cmd} {argv[1]} {argv[2]}")
    elif cmd == "set-active":
        user = find_user(argv[1])
        active = argv[2].lower() == "true"
        code, payload = api("PATCH", f"/api/v3/core/users/{user['pk']}/", {"is_active": active})
        if code not in (200, 204):
            raise SystemExit(f"set-active failed ({code}): {payload}")
        print(f"set-active {argv[1]} {str(active).lower()}")
    elif cmd == "user-active":
        user = find_user(argv[1])
        print("true" if user.get("is_active") else "false")
    elif cmd == "set-invalidation-flow":
        flow = find_flow(argv[1])
        for provider in providers():
            code, payload = api(
                "PATCH",
                f"/api/v3/providers/oauth2/{provider['pk']}/",
                {"invalidation_flow": flow["pk"]},
            )
            if code not in (200, 204):
                raise SystemExit(f"set flow for {provider['name']} failed ({code}): {payload}")
            print(f"{provider['name']} {argv[1]}")
    elif cmd == "show-invalidation":
        wanted = find_flow("default-invalidation-flow")
        other = find_flow("default-provider-invalidation-flow")
        names = {wanted["pk"]: wanted["slug"], other["pk"]: other["slug"]}
        for provider in providers():
            pk = flow_pk(provider.get("invalidation_flow"))
            print(f"{provider['name']} {names.get(pk, pk)}")
    else:
        raise SystemExit(f"unknown command {cmd}")


if __name__ == "__main__":
    main(sys.argv[1:])
