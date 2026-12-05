"""oauth2_flow.py - drive the OAuth2 login flow like a browser would.

oauth2-proxy (Authentik):
  app -> /oauth2/start -> Authentik flow executor -> callback -> app.
Woodpecker still logs in through Forgejo's own HTML form.
forgejo-oidc signs into Forgejo itself with Authentik, and also checks
the local root break-glass form.

Browser navigations send Sec-Fetch-Mode: navigate so they take the login
redirect; API-shaped requests are checked for a raw 401. Prints one line
per check:

    CHECK <name> <PASS|FAIL> <detail>

Passwords come from the environment so they never appear in a process
listing. Run with:

    uv run --no-project --with requests python3 -I oauth2_flow.py --help
"""

import argparse
import os
import re
import socket
import sys
from html.parser import HTMLParser
from http.cookiejar import MozillaCookieJar
from urllib.parse import quote, urljoin, urlparse

import requests


## A document navigation. The oauth2 browser router matches Sec-Fetch-Mode
## navigate (or Accept: text/html with no Sec-Fetch-Mode). requests' default
## Accept: */* does not, and gets forward-auth's 401.
BROWSER_HEADERS = {
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    "Sec-Fetch-Mode": "navigate",
    "Sec-Fetch-Dest": "document",
    "Sec-Fetch-Site": "none",
}


class FormParser(HTMLParser):
    """Collect every <form> with its action, method and input/button values."""

    def __init__(self):
        super().__init__()
        self.forms = []
        self._form = None

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "form":
            self._form = {
                "action": attrs.get("action", ""),
                "method": attrs.get("method", "get").lower(),
                "fields": {},
                "buttons": [],
            }
            self.forms.append(self._form)
        elif self._form is not None and tag == "input" and attrs.get("name"):
            if attrs.get("type") in ("checkbox", "radio") and "checked" not in attrs:
                return
            self._form["fields"][attrs["name"]] = attrs.get("value", "")
        elif self._form is not None and tag == "button" and attrs.get("name"):
            self._form["buttons"].append((attrs["name"], attrs.get("value", "")))

    def handle_endtag(self, tag):
        if tag == "form":
            self._form = None


def find_form(html, predicate):
    parser = FormParser()
    parser.feed(html)
    for form in parser.forms:
        if predicate(form):
            return form
    return None


def pin_dns(root_domain, ip):
    """Resolve every *.<root_domain> name to the droplet IP (a stale local DNS
    cache from an earlier droplet must not misdirect the test). TLS still
    uses the real hostname for SNI and certificate checks."""
    original = socket.getaddrinfo

    def getaddrinfo(host, *args, **kwargs):
        if host == root_domain or str(host).endswith("." + root_domain):
            host = ip
        return original(host, *args, **kwargs)

    socket.getaddrinfo = getaddrinfo


class Checks:
    def __init__(self):
        self.failed = False

    def record(self, name, ok, detail):
        detail = " ".join(str(detail).split())[:80]
        print(f"CHECK {name} {'PASS' if ok else 'FAIL'} {detail}", flush=True)
        if not ok:
            self.failed = True


class AuthentikDenied(Exception):
    """Authentik refused the application (policy), not a transport error."""


AUTHORIZE_TIMEOUT = 90
AUTHORIZE_ATTEMPTS = 3


def _get_with_retry(session, url, log, headers=None, timeout=AUTHORIZE_TIMEOUT, attempts=AUTHORIZE_ATTEMPTS):
    """GET with a long timeout. The Authentik authorize redirect is slow
    right after a group change; one 30s read is not enough."""
    last = None
    path = urlparse(url).path or url
    for i in range(attempts):
        try:
            return session.get(url, headers=headers, timeout=timeout)
        except (requests.Timeout, requests.ConnectionError) as exc:
            last = exc
            if i + 1 >= attempts:
                break
            log(f"retry GET {path} after {type(exc).__name__} ({i + 1}/{attempts})")
    raise last


def authentik_login(session, app_url, username, password, log, headers=None):
    """Complete Authentik's flow executor, then follow its redirect.

    The browser lands on https://id.<root>/if/flow/<slug>/. The executor
    is the JSON API at /api/v3/flows/executor/<slug>/. Authentik reads only
    the `query` parameter (the page's query string, encoded once) and stores
    it as the post-login `next`. Passing the OAuth params as top-level
    arguments drops `next`, and the flow ends at /if/user/.
    Stages used here: ak-stage-identification, ak-stage-password, then
    xak-flow-redirect. An access-denied stage raises AuthentikDenied.
    """
    ## The first GET follows Forgejo to Authentik's authorize endpoint.
    r = _get_with_retry(session, app_url, log, headers=headers)
    log(f"{username}: landed {r.status_code} {r.url}")
    parsed = urlparse(r.url)
    if not (parsed.hostname or "").startswith("id."):
        return r, r
    dest = _drive_authentik(session, r.url, username, password, log)
    final = _get_with_retry(session, dest, log, headers=headers)
    log(f"{username}: back {final.status_code} {final.url}")
    return r, final


def _flow_referer(page_url):
    """Same-origin Referer for a flow-executor request.

    Django rejects an HTTPS POST with no Referer
    ("CSRF Failed: Referer checking failed - no Referer"). The flow page
    is the one a browser would send, for example
    https://id.<root>/if/flow/default-provider-invalidation-flow/.
    """
    parsed = urlparse(page_url)
    if not parsed.scheme or not parsed.netloc:
        return ""
    path = parsed.path or "/"
    if "/if/flow/" in path:
        slug = path.split("/if/flow/", 1)[1].strip("/").split("/")[0]
        if slug:
            path = f"/if/flow/{slug}/"
    return f"{parsed.scheme}://{parsed.netloc}{path}"


def _flow_headers(session, page_url):
    headers = {"Accept": "application/json"}
    referer = _flow_referer(page_url)
    if referer:
        headers["Referer"] = referer
    csrf = session.cookies.get("authentik_csrf")
    if csrf:
        headers["X-Authentik-CSRF"] = csrf
    return headers


def _executor_url(page_url):
    """Flow executor URL. `query` is the page query string, encoded once.

    FlowExecutorView does QueryDict(request.GET['query']) and saves that as
    the session's `next`. Every GET and POST must send it: each request
    overwrites the saved query, and an empty one redirects to /if/user/.
    """
    parsed = urlparse(page_url)
    base = f"{parsed.scheme}://{parsed.netloc}"
    slug = "default-authentication-flow"
    if "/if/flow/" in parsed.path:
        rest = parsed.path.split("/if/flow/", 1)[1].strip("/")
        if rest:
            slug = rest.split("/")[0]
    exec_url = f"{base}/api/v3/flows/executor/{slug}/"
    if parsed.query:
        exec_url += "?query=" + quote(parsed.query, safe="")
    return exec_url


def session_end_follow(data, page_url):
    """Where to go after a display-only session-end challenge.

    Returns "" when the stage is terminal (no invalidation_flow_url).
    Returns None when this payload is not ak-stage-session-end.
    """
    if data.get("component") != "ak-stage-session-end":
        return None
    nxt = str(data.get("invalidation_flow_url") or "").strip()
    if not nxt:
        return ""
    return urljoin(page_url, nxt)


def flow_slug(url):
    """Slug from /if/flow/<slug>/, or "" when url is not a flow page."""
    path = urlparse(url).path or ""
    if "/if/flow/" not in path:
        return ""
    rest = path.split("/if/flow/", 1)[1].strip("/")
    return rest.split("/")[0] if rest else ""


def sign_out_keep_driving(url):
    """True only while sign-out is still inside an invalidation flow.

    User logout redirects to `/`. A logged-out GET of `/` bounces to
    default-authentication-flow. Driving that login flow with an empty
    password fails before the app is requested again.
    """
    slug = flow_slug(url)
    return bool(slug) and "invalidation" in slug


def _request_retry(session, method, url, log, **kwargs):
    """One retry when the flow executor times out or the connection drops."""
    try:
        return session.request(method, url, **kwargs)
    except (requests.Timeout, requests.ConnectionError) as exc:
        log(f"retry {method} {urlparse(url).path} after {type(exc).__name__}")
        return session.request(method, url, **kwargs)


def _drive_authentik(session, page_url, username, password, log):
    exec_url = _executor_url(page_url)
    headers = _flow_headers(session, page_url)
    resp = _request_retry(session, "GET", exec_url, log, headers=headers, timeout=30)
    try:
        data = resp.json()
    except ValueError as exc:
        raise RuntimeError(
            f"authentik flow was not JSON at {exec_url} (HTTP {resp.status_code})"
        ) from exc
    for _ in range(8):
        component = data.get("component", "")
        log(f"{username}: flow {component}")
        if component == "xak-flow-redirect":
            dest = urljoin(exec_url, data.get("to") or "/")
            log(f"{username}: redirect to {dest}")
            return dest
        if component == "ak-stage-session-end":
            ## Display only. SessionEndStage.challenge_valid() returns
            ## executor.cancel(), which is None; POSTing {} then 500s
            ## (AttributeError: 'NoneType' has no attribute 'status_code').
            follow = session_end_follow(data, page_url)
            log(f"{username}: session-end display only, follow={follow or '-'}")
            return follow
        if component in ("ak-stage-access-denied", "ak-stage-flow-error"):
            raise AuthentikDenied(data.get("error_message") or component)
        if component == "ak-stage-identification":
            payload = {"uid_field": username}
        elif component == "ak-stage-password":
            payload = {"password": password}
        elif component.startswith("ak-stage-"):
            ## User logout usually finishes inside the GET. Any other
            ## interactive stage still needs an answer.
            payload = {}
        else:
            raise RuntimeError(f"unexpected authentik stage {component} for {username}")
        resp = _request_retry(
            session, "POST", exec_url, log, json=payload, headers=headers, timeout=30,
        )
        try:
            data = resp.json()
        except ValueError as exc:
            raise RuntimeError(
                f"authentik flow POST was not JSON (HTTP {resp.status_code})"
            ) from exc
        if data.get("response_errors"):
            raise RuntimeError(f"authentik rejected {username}: {data['response_errors']}")
    raise RuntimeError(f"authentik flow did not finish for {username}")


def login(session, app_url, username, password, log, headers=None):
    """Run the whole flow as <username>. Returns (login page, final response)."""
    r = session.get(app_url, headers=headers, timeout=30)
    login_page = r
    form = find_form(r.text, lambda f: "user_name" in f["fields"])
    if form is None:
        raise RuntimeError(f"no Forgejo login form at {r.url} (HTTP {r.status_code})")
    data = dict(form["fields"])
    data.update({"user_name": username, "password": password})
    r = session.post(urljoin(r.url, form["action"] or r.url), data=data, timeout=30)
    log(f"{username}: login POST -> {r.status_code} {r.url}")
    ## First authorization of the app shows Forgejo's grant page:
    grant = find_form(r.text, lambda f: "/login/oauth/grant" in f["action"])
    if grant is not None:
        data = dict(grant["fields"])
        data["granted"] = "true"
        r = session.post(urljoin(r.url, grant["action"]), data=data, timeout=30)
        log(f"{username}: grant POST -> {r.status_code} {r.url}")
    return login_page, r


def woodpecker_checks(args, checks, session, log, member_pw, outsider_pw):
    """Woodpecker logs users in with Forgejo itself (no oauth2-proxy). Only
    members of WOODPECKER_ORGS (the e2e org) may log in."""
    base = args.app_url.rstrip("/")

    def api_user(s):
        r = s.get(f"{base}/api/user", timeout=30)
        try:
            return r.status_code, r.json().get("login", "")
        except ValueError:
            return r.status_code, ""

    ## 1. Signed out: the API refuses:
    code, _ = api_user(session())
    checks.record("signed-out-api", code == 401, f"/api/user HTTP {code}")

    ## 2. An org member logs in through Forgejo and gets an API session:
    s = session()
    try:
        login(s, f"{base}/authorize", args.member, member_pw, log)
        code, user = api_user(s)
        checks.record("member-login", code == 200 and user == args.member,
                      f"/api/user HTTP {code} login={user or '-'}")
    except Exception as e:  # noqa: BLE001
        checks.record("member-login", False, e)

    ## 3. A Forgejo user outside the org can't log in:
    s = session()
    try:
        login(s, f"{base}/authorize", args.outsider, outsider_pw, log)
        code, user = api_user(s)
        checks.record("outsider-refused", code == 401 and not user,
                      f"/api/user HTTP {code} login={user or '-'}")
    except Exception as e:  # noqa: BLE001
        checks.record("outsider-refused", False, e)


def forgejo_signed_in_name(html):
    """Username from Forgejo's navbar. The markup is `Signed in as <strong>name</strong>`."""
    marker = html.find("Signed in as")
    if marker < 0:
        return ""
    window = html[marker:marker + 400]
    strong = re.search(r"<strong>\s*([^<]+?)\s*</strong>", window)
    if strong:
        return strong.group(1).strip()
    plain = re.sub(r"<[^>]+>", " ", window)
    plain = plain.replace("Signed in as", " ", 1)
    parts = plain.split()
    return parts[0] if parts else ""


def forgejo_home(session, base, headers):
    """Who the browser session is, from the navbar, not /api/v1/user.

    A cookie from POST /user/login is a real session (the response is 303),
    but GET /api/v1/user then returns 403: verifyAuthWithOptions requires a
    CSRF token for cookie auth. The navbar says "Signed in as <strong>name</strong>"
    and links /admin only for a site admin.
    """
    headers = dict(headers or {})
    headers.setdefault("Accept-Language", "en")
    page = session.get(base + "/", headers=headers, timeout=30)
    text = page.text or ""
    return page, forgejo_signed_in_name(text), 'href="/admin"' in text


def finish_authentik_flows(session, page, log, label, headers=None):
    """Run the invalidation flow executor, then stop.

    `/if/flow/<slug>/` is only the page. The browser calls
    `/api/v3/flows/executor/<slug>/`. A session-end challenge is not
    POSTed; if it names invalidation_flow_url, that flow is driven next
    (User Logout lives on default-invalidation-flow). A redirect out of
    the invalidation flow, including the login page a logged-out `/`
    bounces to, is not driven.
    """
    current = page.url if hasattr(page, "url") else page
    last = page
    for _ in range(4):
        if not sign_out_keep_driving(current):
            log(f"{label}: stop at {urlparse(current).path or current}")
            return last
        dest = _drive_authentik(session, current, label, "", log)
        if not dest or not sign_out_keep_driving(dest):
            log(f"{label}: invalidation finished ({dest or '-'})")
            return last
        last = _request_retry(session, "GET", dest, log, headers=headers, timeout=30)
        log(f"{label}: flow back {last.status_code} {last.url}")
        current = last.url
    return last


def authentik_session_value(cookie_jar, host):
    """Value of authentik_session for host, or None when the cookie is absent."""
    found = None
    for cookie in cookie_jar:
        if cookie.name != "authentik_session":
            continue
        domain = (cookie.domain or "").lstrip(".")
        if domain and host != domain and not host.endswith("." + domain):
            continue
        found = cookie.value or ""
    return found


def forgejo_oidc_checks(args, checks, session, log, member_pw, outsider_pw):
    """Forgejo as an Authentik OIDC client, plus the local root login."""
    base = args.app_url.rstrip("/")
    start = f"{base}/user/oauth2/authentik"
    nav = dict(BROWSER_HEADERS)
    admin = args.admin
    admin_pw = os.environ.get("E2E_ADMIN_PASSWORD", "")
    root_pw = os.environ.get("E2E_ROOT_PASSWORD", "")
    forgejo_host = urlparse(base).hostname

    s = session()
    try:
        _, final = authentik_login(s, start, args.member, member_pw, log, headers=nav)
        _, user, is_admin = forgejo_home(s, base, nav)
        ok = (urlparse(final.url).hostname == forgejo_host and user == args.member
              and not is_admin)
        checks.record(
            "member-registered",
            ok,
            f"login={user or '-'} admin={is_admin} at {urlparse(final.url).hostname}{urlparse(final.url).path}",
        )
    except Exception as e:  # noqa: BLE001
        checks.record("member-registered", False, e)

    s = session()
    try:
        _, final = authentik_login(s, start, admin, admin_pw, log, headers=nav)
        _, user, is_admin = forgejo_home(s, base, nav)
        ok = urlparse(final.url).hostname == forgejo_host and user == admin and is_admin
        checks.record(
            "admin-group",
            ok,
            f"login={user or '-'} admin={is_admin} at {urlparse(final.url).path}",
        )
    except Exception as e:  # noqa: BLE001
        checks.record("admin-group", False, e)

    s = session()
    try:
        _, final = authentik_login(s, start, args.outsider, outsider_pw, log, headers=nav)
        final_path = urlparse(final.url).path.rstrip("/")
        _, user, _ = forgejo_home(s, base, nav)
        ## /if/user/ means the OAuth `next` was dropped, not that the policy ran.
        if final_path == "/if/user" or user == args.outsider:
            checks.record(
                "outsider-denied",
                False,
                f"login={user or '-'} at {urlparse(final.url).hostname}{final_path}",
            )
        else:
            checks.record(
                "outsider-denied",
                True,
                f"login={user or '-'} at {urlparse(final.url).hostname}{final_path}",
            )
    except AuthentikDenied as e:
        checks.record("outsider-denied", True, e)
    except Exception as e:  # noqa: BLE001
        checks.record("outsider-denied", False, e)

    s = session()
    try:
        _, final = login(s, f"{base}/user/login", "root", root_pw, log, headers=nav)
        _, user, is_admin = forgejo_home(s, base, nav)
        ok = user == "root" and is_admin
        checks.record(
            "root-break-glass",
            ok,
            f"login={user or '-'} admin={is_admin} after {urlparse(final.url).path}",
        )
    except Exception as e:  # noqa: BLE001
        checks.record("root-break-glass", False, e)


def save_cookie_jar(session, path):
    jar = MozillaCookieJar(path)
    for cookie in session.cookies:
        jar.set_cookie(cookie)
    jar.save(ignore_discard=True, ignore_expires=True)


def load_cookie_jar(session, path):
    jar = MozillaCookieJar(path)
    jar.load(ignore_discard=True, ignore_expires=True)
    session.cookies.update(jar)


def oauth_sign_out(session, args, checks, log, nav, member_email, name="signed-out-again"):
    """End oauth2-proxy and Authentik, then require a fresh login."""
    id_host = f"id.{args.root_domain}"
    end = f"https://{id_host}/application/o/oauth2-proxy/end-session/"
    signout = (
        f"https://oauth2-proxy.{args.root_domain}/oauth2/sign_out?rd="
        + quote(end, safe="")
    )
    before = authentik_session_value(session.cookies, id_host)
    gone = session.get(signout, headers=nav, timeout=30)
    log(f"sign_out -> {gone.status_code} {gone.url}")
    finish_authentik_flows(session, gone, log, "sign-out", headers=nav)
    after = authentik_session_value(session.cookies, id_host)
    again = session.get(args.app_url, headers=nav, timeout=30)
    path = urlparse(again.url).path
    fresh = "/if/flow/default-authentication-flow" in path
    gone_cookie = after in (None, "") or (before is not None and after != before)
    checks.record(
        name,
        fresh and gone_cookie,
        f"{path} session={'absent' if after in (None, '') else 'changed' if after != before else 'kept'}",
    )


def forgejo_role_check(args, checks, session, log, password, expect_admin):
    """One Forgejo OIDC login. expect_admin is True or False."""
    base = args.app_url.rstrip("/")
    nav = dict(BROWSER_HEADERS)
    s = session()
    _, final = authentik_login(
        s, f"{base}/user/oauth2/authentik", args.member, password, log, headers=nav,
    )
    _, user, is_admin = forgejo_home(s, base, nav)
    ok = user == args.member and bool(is_admin) is expect_admin
    checks.record(
        "admin-flag",
        ok,
        f"login={user or '-'} admin={is_admin} expect={expect_admin} at {urlparse(final.url).path}",
    )


def login_refused_check(args, checks, session, log, password):
    """An inactive Authentik user must not land signed-in."""
    nav = dict(BROWSER_HEADERS)
    s = session()
    host = urlparse(args.app_url).hostname or ""
    email = f"{args.member}@{args.root_domain}"
    try:
        if "forgejo" in host:
            base = args.app_url.rstrip("/")
            authentik_login(
                s, f"{base}/user/oauth2/authentik", args.member, password, log, headers=nav,
            )
            _, user, _ = forgejo_home(s, base, nav)
            refused = user != args.member
            detail = f"login={user or '-'}"
        else:
            _, final = authentik_login(s, args.app_url, args.member, password, log, headers=nav)
            on_app = urlparse(final.url).hostname == host and email in (final.text or "")
            refused = not on_app
            detail = f"{urlparse(final.url).hostname}{urlparse(final.url).path}"
        checks.record("refused", refused, detail)
    except (AuthentikDenied, RuntimeError) as exc:
        checks.record("refused", True, exc)


def _set_cookie_parts(header):
    """Name and attributes from one Set-Cookie. The value is not returned."""
    bits = [part.strip() for part in header.split(";") if part.strip()]
    if not bits or "=" not in bits[0]:
        return "", {}
    name = bits[0].split("=", 1)[0].strip()
    attrs = {}
    for part in bits[1:]:
        if "=" in part:
            key, value = part.split("=", 1)
            attrs[key.strip().lower()] = value.strip().strip('"')
        else:
            attrs[part.strip().lower()] = ""
    return name, attrs


def _set_cookie_is_clear(attrs):
    """True when Set-Cookie asks the client to drop the cookie."""
    if "max-age" in attrs:
        try:
            return int(attrs["max-age"]) <= 0
        except ValueError:
            return False
    expires = attrs.get("expires", "")
    if not expires:
        return False
    ## A deletion uses a date in 1970, or any date cookiejar would treat as past.
    return "1970" in expires or expires.startswith("Thu, 01 Jan 1970")


def _domain_forms(domain):
    bare = (domain or "").lower().lstrip(".")
    if not bare:
        return set()
    return {bare, "." + bare}


def _session_cookie_names(name):
    return name == "_oauth2_proxy" or name.startswith("_oauth2_proxy_")


def drop_cleared_session_cookies(cookie_jar, set_cookies):
    """Remove session cookies a clearing Set-Cookie should have dropped.

    cookiejar only deletes when domain and path match exactly. Sign-out
    often clears Path=/ while the stored cookie's path differs, or the
    domain is stored with a leading dot and the Set-Cookie without one.
    A browser drops that cookie. set_cookies is (response host, header).
    """
    for host, header in set_cookies:
        name, attrs = _set_cookie_parts(header)
        if not _session_cookie_names(name) or not _set_cookie_is_clear(attrs):
            continue
        wanted = _domain_forms(attrs["domain"]) if "domain" in attrs else _domain_forms(host)
        path = attrs.get("path", "")
        doomed = []
        for cookie in cookie_jar:
            if cookie.name != name:
                continue
            if _domain_forms(cookie.domain).isdisjoint(wanted):
                continue
            if path and path != "/" and cookie.path != path:
                continue
            doomed.append(cookie)
        for cookie in doomed:
            try:
                cookie_jar.clear(cookie.domain, cookie.path, cookie.name)
            except KeyError:
                pass


def iter_set_cookies(response):
    """(host, header) for every Set-Cookie on the response and its redirects."""
    for resp in list(getattr(response, "history", []) or []) + [response]:
        host = urlparse(getattr(resp, "url", "") or "").hostname or ""
        raw = getattr(resp, "raw", None)
        headers = getattr(raw, "headers", None)
        values = []
        if headers is not None and hasattr(headers, "getlist"):
            values = list(headers.getlist("Set-Cookie") or [])
        if not values:
            one = resp.headers.get("Set-Cookie") if getattr(resp, "headers", None) else None
            if one:
                values = [one]
        for header in values:
            yield host, header


def log_cookie_diag(log, label, cookie_jar, response=None):
    """Set-Cookie attributes and jar cookies. Values are never logged."""
    if response is not None:
        for host, header in iter_set_cookies(response):
            name, attrs = _set_cookie_parts(header)
            log(
                f"{label} set-cookie host={host or '-'} name={name or '-'} "
                f"domain={attrs.get('domain', '-')} path={attrs.get('path', '-')} "
                f"max-age={attrs.get('max-age', '-')} expires={attrs.get('expires', '-')}"
            )
    for cookie in cookie_jar:
        if not _session_cookie_names(cookie.name):
            continue
        expired = "yes" if cookie.is_expired() else "no"
        log(
            f"{label} jar name={cookie.name} domain={cookie.domain or '-'} "
            f"path={cookie.path or '-'} expired={expired}"
        )


def session_cookie_live(cookie_jar):
    """True when a non-expired oauth2-proxy session cookie still has a value."""
    for cookie in cookie_jar:
        if not _session_cookie_names(cookie.name):
            continue
        if cookie.is_expired():
            continue
        if cookie.value:
            return True
    return False


def forgejo_idp_checks(args, checks, session, log, member_pw, outsider_pw):
    """oauth2-proxy with Forgejo as the OIDC provider.

    Sign-in is Forgejo's own login form. The group-gated app allows a
    team member and refuses a user outside the org. Sign-out clears the
    oauth2-proxy cookie and does not send the browser to Authentik.
    """
    nav = dict(BROWSER_HEADERS)
    app_host = urlparse(args.app_url).hostname
    forgejo_host = f"forgejo.{args.root_domain}"
    auth_host = f"oauth2-proxy.{args.root_domain}"
    member_email = f"{args.member}@{args.root_domain}"

    s = session()
    try:
        _, final = login(s, args.app_url, args.member, member_pw, log, headers=nav)
        on_app = urlparse(final.url).hostname == app_host
        ok = final.status_code == 200 and on_app and member_email in (final.text or "")
        checks.record("member-allowed", ok, f"HTTP {final.status_code} {urlparse(final.url).path}")
        log_cookie_diag(log, "sign-out before", s.cookies)
        signout = s.get(f"https://{auth_host}/oauth2/sign_out", headers=nav, timeout=AUTHORIZE_TIMEOUT)
        log_cookie_diag(log, "sign-out response", s.cookies, signout)
        drop_cleared_session_cookies(s.cookies, list(iter_set_cookies(signout)))
        try:
            s.cookies.clear_expired_cookies()
        except Exception:  # noqa: BLE001
            pass
        log_cookie_diag(log, "sign-out after", s.cookies)
        no_end_session = "end-session" not in (signout.url or "")
        gone = not session_cookie_live(s.cookies)
        checks.record(
            "signed-out",
            gone and no_end_session,
            f"cookie={'gone' if gone else 'kept'} {urlparse(signout.url).hostname}{urlparse(signout.url).path}",
        )
    except Exception as exc:  # noqa: BLE001
        checks.record("member-allowed", False, exc)
        checks.record("signed-out", False, exc)

    fresh = session()
    try:
        landing = fresh.get(args.app_url, headers=nav, timeout=30)
        host = urlparse(landing.url).hostname or ""
        checks.record(
            "signed-out-login",
            host == forgejo_host,
            f"{host}{urlparse(landing.url).path}",
        )
    except Exception as exc:  # noqa: BLE001
        checks.record("signed-out-login", False, exc)

    s = session()
    try:
        _, final = login(s, args.app_url, args.outsider, outsider_pw, log, headers=nav)
        on_app = urlparse(final.url).hostname == app_host
        checks.record(
            "outsider-denied",
            final.status_code == 403 and on_app,
            f"HTTP {final.status_code} {urlparse(final.url).path}",
        )
    except Exception as exc:  # noqa: BLE001
        checks.record("outsider-denied", False, exc)


def member_signin_check(args, checks, session, log, password):
    """One oauth2-proxy login, nothing else."""
    nav = dict(BROWSER_HEADERS)
    s = session()
    _, final = authentik_login(s, args.app_url, args.member, password, log, headers=nav)
    email = f"{args.member}@{args.root_domain}"
    host = urlparse(args.app_url).hostname
    ok = (final.status_code == 200 and urlparse(final.url).hostname == host
          and email in (final.text or ""))
    checks.record("member-allowed", ok, f"HTTP {final.status_code} {urlparse(final.url).path}")
    if args.cookie_jar:
        save_cookie_jar(s, args.cookie_jar)
        checks.record("session-kept", ok, "cookie jar saved" if ok else "login failed")


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--target", choices=[
                       "oauth2-proxy", "woodpecker", "forgejo-oidc",
                       "forgejo-role", "login-refused", "member-signin",
                       "resume-sign-out", "forgejo-idp",
                   ],
                   default="oauth2-proxy",
                   help="which login flow to drive")
    p.add_argument("--app-url", required=True)
    p.add_argument("--root-domain", required=True)
    p.add_argument("--ip", required=True, help="droplet IP to pin DNS to")
    p.add_argument("--member", required=True, help="user in the authorized group")
    p.add_argument("--outsider", required=True, help="user not in the group")
    p.add_argument("--admin", default="ak-admin", help="Authentik user in forgejo-admins")
    p.add_argument("--insecure", action="store_true", help="accept staging certs")
    p.add_argument("--blank-group", action="store_true",
                   help="authorized group is blank: any logged-in user is allowed")
    p.add_argument("--expect-admin", choices=["yes", "no"], default="no",
                   help="for forgejo-role: site admin flag after this login")
    p.add_argument("--cookie-jar", default="",
                   help="save or load the browser cookies (member-signin / resume-sign-out)")
    args = p.parse_args()

    member_pw = os.environ.get("E2E_MEMBER_PASSWORD", "")
    outsider_pw = os.environ.get("E2E_OUTSIDER_PASSWORD", "")
    if not member_pw or not outsider_pw:
        sys.exit("E2E_MEMBER_PASSWORD and E2E_OUTSIDER_PASSWORD must be set")

    pin_dns(args.root_domain, args.ip)
    if args.insecure:
        requests.packages.urllib3.disable_warnings()
    app_host = urlparse(args.app_url).hostname
    member_email = f"{args.member}@{args.root_domain}"

    def session():
        s = requests.Session()
        s.verify = not args.insecure
        return s

    def log(msg):
        print(msg, file=sys.stderr, flush=True)

    checks = Checks()
    nav = dict(BROWSER_HEADERS)
    if args.target == "forgejo-role":
        if not member_pw:
            sys.exit("E2E_MEMBER_PASSWORD must be set")
        try:
            forgejo_role_check(args, checks, session, log, member_pw, args.expect_admin == "yes")
        except Exception as exc:  # noqa: BLE001
            checks.record("admin-flag", False, exc)
        sys.exit(1 if checks.failed else 0)
    if args.target == "login-refused":
        if not member_pw:
            sys.exit("E2E_MEMBER_PASSWORD must be set")
        login_refused_check(args, checks, session, log, member_pw)
        sys.exit(1 if checks.failed else 0)
    if args.target == "member-signin":
        if not member_pw:
            sys.exit("E2E_MEMBER_PASSWORD must be set")
        try:
            member_signin_check(args, checks, session, log, member_pw)
        except Exception as exc:  # noqa: BLE001
            checks.record("member-allowed", False, exc)
        sys.exit(1 if checks.failed else 0)
    if args.target == "forgejo-idp":
        forgejo_idp_checks(args, checks, session, log, member_pw, outsider_pw)
        sys.exit(1 if checks.failed else 0)
    if args.target == "resume-sign-out":
        if not args.cookie_jar:
            sys.exit("--cookie-jar is required")
        s = session()
        load_cookie_jar(s, args.cookie_jar)
        try:
            oauth_sign_out(s, args, checks, log, nav, member_email)
        except Exception as exc:  # noqa: BLE001
            checks.record("signed-out-again", False, exc)
        sys.exit(1 if checks.failed else 0)
    if args.target == "woodpecker":
        woodpecker_checks(args, checks, session, log, member_pw, outsider_pw)
        sys.exit(1 if checks.failed else 0)
    if args.target == "forgejo-oidc":
        if not os.environ.get("E2E_ADMIN_PASSWORD") or not os.environ.get("E2E_ROOT_PASSWORD"):
            sys.exit("E2E_ADMIN_PASSWORD and E2E_ROOT_PASSWORD must be set")
        forgejo_oidc_checks(args, checks, session, log, member_pw, outsider_pw)
        sys.exit(1 if checks.failed else 0)

    return_url = args.app_url.rstrip("/") + "/return?x=1&y=two"

    def unauth():
        return session()

    def auth_redirect(response):
        loc = response.headers.get("Location", "")
        return response.status_code in (301, 302, 303, 307, 308) and (
            "oauth2" in loc or "/login" in loc or "rd=" in loc
        )

    ## 1. Signed out, as a browser: redirect through oauth2-proxy to Authentik.
    id_host = f"id.{args.root_domain}"
    s = session()
    r = s.get(args.app_url, headers=nav, timeout=30)
    hops = " -> ".join(f"{h.status_code}:{urlparse(h.url).hostname}" for h in r.history)
    checks.record(
        "signed-out-redirect",
        urlparse(r.url).hostname == id_host,
        f"{hops} -> {r.status_code} {urlparse(r.url).path}",
    )

    ## 2. API clients get forward-auth's 401, not the browser login redirect.
    r = unauth().get(args.app_url, headers={"Accept": "application/json"},
                     allow_redirects=False, timeout=30)
    checks.record(
        "api-json-401",
        r.status_code == 401 and not auth_redirect(r),
        f"HTTP {r.status_code} location={r.headers.get('Location', '')[:50]}",
    )
    r = unauth().get(return_url, headers={"Accept": "*/*"},
                     allow_redirects=False, timeout=30)
    checks.record(
        "api-star-401",
        r.status_code == 401 and not auth_redirect(r),
        f"HTTP {r.status_code}",
    )
    r = unauth().get(return_url, headers={"Accept": "text/html"},
                     allow_redirects=False, timeout=30)
    checks.record(
        "browser-accept-html-302",
        auth_redirect(r),
        f"HTTP {r.status_code} {r.headers.get('Location', '')[:60]}",
    )
    r = unauth().get(return_url, headers=nav, allow_redirects=False, timeout=30)
    checks.record(
        "browser-navigate-302",
        auth_redirect(r),
        f"HTTP {r.status_code} {urlparse(r.headers.get('Location', '')).hostname}",
    )

    ## 3. Spoofed identity headers without a session must not get through.
    ##    No Sec-Fetch headers, so this is the API router (401, not a redirect).
    spoof = {
        "Accept": "*/*",
        "X-Auth-Request-Email": member_email,
        "X-Auth-Request-Groups": "e2e:allowed",
        "X_Auth_Request_Email": member_email,
        "X-Forwarded-User": member_email,
    }
    r = unauth().get(args.app_url, headers=spoof, allow_redirects=False, timeout=30)
    checks.record("spoofed-headers-rejected", r.status_code == 401,
                  f"HTTP {r.status_code}")

    ## 4. CORS preflight (Origin and Access-Control-Request-Method) reaches
    ##    the app. Any other OPTIONS stays behind forward-auth and is 401.
    preflight = {
        "Accept": "*/*",
        "Origin": "https://example.com",
        "Access-Control-Request-Method": "POST",
        "Access-Control-Request-Headers": "authorization,content-type",
    }
    r = unauth().options(args.app_url, headers=preflight, allow_redirects=False, timeout=30)
    checks.record("options-preflight", r.status_code == 200,
                  f"HTTP {r.status_code} location={r.headers.get('Location', '')[:40]}")
    r = unauth().options(args.app_url, headers={"Accept": "*/*"},
                         allow_redirects=False, timeout=30)
    checks.record("options-non-preflight", r.status_code == 401,
                  f"HTTP {r.status_code}")

    ## 5. A member logs in through Authentik. The return URL keeps path and query.
    s = session()
    try:
        _, r = authentik_login(s, return_url, args.member, member_pw, log, headers=nav)
        final = urlparse(r.url)
        ok = (r.status_code == 200 and final.hostname == app_host
              and f"X-Auth-Request-Email: {member_email}" in r.text)
        checks.record("member-allowed", ok, f"HTTP {r.status_code} {r.url}")
        if not ok:
            log(r.text[:2000])
        returned = (final.hostname == app_host and final.path.rstrip("/").endswith("/return")
                    and "x=1" in final.query and "y=two" in final.query)
        checks.record("browser-return-url", returned, f"{final.path}?{final.query}")
        ## 6. With a session, a spoofed email is replaced. The client Bearer
        ##    token is not: Authorization is not an authResponseHeader by default.
        token = "Bearer e2e-client-token"
        r = s.get(args.app_url, headers={
            "Accept": "application/json",
            "Authorization": token,
            "X-Auth-Request-Email": "attacker@example.com",
            "X-Auth-Request-User": "attacker",
            "X-Forwarded-User": "attacker",
            "X-Forwarded-Email": "attacker@example.com",
        }, timeout=30)
        checks.record(
            "session-header-not-spoofable",
            r.status_code == 200 and "attacker@example.com" not in r.text
            and member_email in r.text,
            f"HTTP {r.status_code}",
        )
        checks.record(
            "authorization-passthrough",
            r.status_code == 200 and token in r.text and "attacker@example.com" not in r.text,
            f"HTTP {r.status_code} bearer={'yes' if token in r.text else 'no'}",
        )
    except Exception as e:  # noqa: BLE001 - report any failure as a check
        checks.record("member-allowed", False, e)
        s = None

    ## 6b. sign_out?rd=Authentik end-session must force a new login.
    if s is not None:
        try:
            oauth_sign_out(s, args, checks, log, nav, member_email)
        except Exception as e:  # noqa: BLE001
            checks.record("signed-out-again", False, e)

    ## 7. An Authentik user outside the group. A set group is 403. A blank
    ##    group admits them.
    outsider_email = f"{args.outsider}@{args.root_domain}"
    s = session()
    try:
        _, r = authentik_login(s, args.app_url, args.outsider, outsider_pw, log, headers=nav)
        on_app = urlparse(r.url).hostname == app_host
        if args.blank_group:
            checks.record(
                "outsider-allowed",
                r.status_code == 200 and on_app and outsider_email in r.text,
                f"HTTP {r.status_code} {r.url}",
            )
        else:
            checks.record(
                "outsider-forbidden",
                r.status_code == 403 and on_app,
                f"HTTP {r.status_code} {r.url}",
            )
    except Exception as e:  # noqa: BLE001
        checks.record("outsider-allowed" if args.blank_group else "outsider-forbidden", False, e)

    sys.exit(1 if checks.failed else 0)


if __name__ == "__main__":
    main()
