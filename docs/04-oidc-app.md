# 4. An OIDC application

The equivalent of an Entra **app registration** for a web application with a backend (a confidential client).

## Create the realm

Admin console → realm drop-down (top left) → **Create realm** → name `azure-migration-test` → Create.
The `master` realm is only for administering Keycloak; never put applications or users there.

## Create the client

**Clients** → **Create client**:

1. *General settings*: Client type **OpenID Connect**, Client ID `oidc-test-app`, Name `OIDC test app`.
2. *Capability config*:
   - **Client authentication: On** (confidential client: it has a secret, like an app registration with a client secret)
   - Authentication flow: **Standard flow** only. Leave *Direct access grants* (resource owner password grant) and
     *Implicit flow* off: they are the "legacy authentication" that chapter 6 blocks anyway.
3. *Login settings*:
   - Valid redirect URIs: `http://LAB_HOST:8181/*` (Entra: "Redirect URIs" of the app registration)
   - Web origins: `http://LAB_HOST:8181`

Save, then:

- **Credentials** tab: copy the client secret into the application (in the lab the scripts set it to
  `OIDC_CLIENT_SECRET` from `.env`, so oauth2-proxy and Keycloak agree).
- **Advanced** tab → *Advanced settings* → **Proof Key for Code Exchange Code Challenge Method: S256** → Save.
  Keycloak now rejects authorization requests without PKCE for this client. oauth2-proxy sends it
  (`--code-challenge-method=S256`).

## The groups claim

By default a Keycloak token has no groups. Add a mapper to the client's own ("dedicated") scope:

**Clients** → `oidc-test-app` → **Client scopes** tab → `oidc-test-app-dedicated` → **Add mapper** → *By configuration* → **Group Membership**:

| Field | Value |
|---|---|
| Name | `groups` |
| Token Claim Name | `groups` |
| Full group path | **Off** (otherwise `/GG-Staff`) |
| Add to ID token / access token / userinfo | On |

Command line: see `lab/scripts/20-realm-clients.sh`.

## What the application receives

ID token for alice (lab, decoded payload, trimmed):

```json
{
  "iss": "http://LAB_HOST:8180/realms/azure-migration-test",
  "aud": "oidc-test-app",
  "typ": "ID",
  "azp": "oidc-test-app",
  "sub": "53e282aa-...",
  "preferred_username": "alice@example.org",
  "email": "alice@example.org",
  "email_verified": true,
  "name": "Alice Jansen",
  "given_name": "Alice",
  "family_name": "Jansen",
  "groups": ["GG-Everyone", "GG-HPC-Users", "GG-Staff"]
}
```

## Compared with an Entra ID token

| Entra claim | Keycloak | Action if an app uses it |
|---|---|---|
| `iss`, `aud` | different values | change in the app config (issuer / discovery URL, client ID) |
| `sub` | different value (Keycloak user ID) | apps that store `sub` need to re-link users, e.g. by email/UPN |
| `oid` | not present | add a mapper (e.g. user attribute `objectGUID`), or re-link users |
| `tid` | not present | hardcoded claim mapper if an app checks it |
| `upn` | `preferred_username` | user attribute mapper with claim name `upn` if the app reads `upn` |
| `email`, `name`, `given_name`, `family_name` | same | none |
| `preferred_username` | same (UPN in this setup) | none |
| `groups` (object IDs) | group **names** | apps that compare group GUIDs must be changed to names |
| `roles` (app roles) | not present by default | client roles + a *User Client Role* mapper with claim name `roles` |
| `amr`, `acr` | `acr` present; `amr` via mapper | only for apps that check MFA themselves |

An application that only uses the standard claims (`email`, `name`, `preferred_username`) usually needs
nothing more than a new issuer, client ID and secret.

## Endpoints

| | URL |
|---|---|
| Discovery | `http://LAB_HOST:8180/realms/azure-migration-test/.well-known/openid-configuration` |
| Authorize | `.../protocol/openid-connect/auth` |
| Token | `.../protocol/openid-connect/token` |
| UserInfo | `.../protocol/openid-connect/userinfo` |
| JWKS | `.../protocol/openid-connect/certs` |
| Logout | `.../protocol/openid-connect/logout` |

Most libraries only need the discovery URL.
