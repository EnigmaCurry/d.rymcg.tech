# Authentication and Authorization

Running `make config` for an app will ask whether or not you want to configure
authentication for your app (on top of any authentication your app provides).
You can configure OpenID/OAuth2, mTLS, or HTTP Basic Authentication (or you
can opt to not install any authentication on top of your app).

OAuth2 uses [oauth2-proxy](https://github.com/EnigmaCurry/d.rymcg.tech/tree/master/oauth2-proxy)
to delegate authentication via OIDC to an external identity provider
(eg. a self-deployed Forgejo instance). Accessing an app through OAuth2
will require all users to login through that external service first.
Once authenticated, access can be limited to one OIDC group
(`<APPNAME>_OAUTH2_AUTHORIZED_GROUP`). Leave that value blank to allow
any authenticated IdP user. The group name is whatever the OIDC
provider puts in the `groups` claim (a Forgejo team name, a GitHub
org/team, etc.); membership is managed at the provider (no Traefik-side
config, and no Traefik restart needed to add/remove users).

The authenticated user's email address is forwarded to the app in the
`X-Auth-Request-Email` header (and basic-auth / mTLS users end up in the
same header, so apps can trust one header regardless of the auth method).
A client `Authorization` header, such as a Bearer API token, is forwarded
to the app as well. oauth2-proxy replaces that header only when
`OAUTH2_PROXY_SET_AUTHORIZATION_HEADER` or `OAUTH2_PROXY_SET_BASIC_AUTH`
is enabled. See
[oauth2-proxy](oauth2-proxy/README.md#client-authorization-headers).

mTLS (Mutual TLS) is an extension of standard TLS where both the client and
server authenticate each other using certificates. Accessing an app through
mTLS will require all users to have a client mTLS certificate installed in
their browser, and the app must be configured to accept that certificate. You
will be prompted to enter one or more CN (Common Name) in a comma-separated
list (a CN is a field in a certificate that typically represents the domain
name of the server or the person/organization to which the certificate is
issued). Only certificates matching one of these CNs will be allowed access to
the app, and users with a valid mTLS certificate will be ensured secure,
two-way encrypted communication, providing enhanced security by verifying both
parties' identities.

For HTTP Basic Authentication, you will be prompted to enter one or more
username/password logins which are stored in that app's `.env_{CONTEXT}_{INSTANCE}`
file. Accessing an app through HTTP Basic Authentication will require all
users to enter a login name and password in their browser, and they may be
authorized access to the app only if their login name and password match one
that you configured for the app. *Note:* Browsers themselves prompt the user
for their login credentials, not a web page; so if someone is using a password
manager, it likely won't be able to automate this type of login.

## Upgrade

Two auth changes from the forward-auth work need a reinstall before they
take effect. `make restart` does not rewrite Traefik labels.

- In `oauth2-proxy/`, run `make install`. That regenerates the
  `authResponseHeaders` label on the `forward-auth` middleware so a
  client `Authorization` header is preserved. See
  [Client Authorization headers](oauth2-proxy/README.md#client-authorization-headers).
- A blank `<APPNAME>_OAUTH2_AUTHORIZED_GROUP` allows any authenticated
  IdP user. The previous templates attached a group check with an empty
  allow list, which denied everyone. Run `make install` in each app that
  leaves the group blank so its router drops that check.
