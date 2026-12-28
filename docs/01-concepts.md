# 1. Concepts: Entra ID vs Keycloak

Most of the work in a migration is translating concepts. This table is the map used in the rest of the howto.

| Entra ID | Keycloak | Notes |
|---|---|---|
| Tenant | **Realm** | An isolated set of users, clients, flows and settings. The `master` realm is only for administering Keycloak itself; create your own realm (here `azure-migration-test`). |
| Issuer `https://login.microsoftonline.com/<tenant>/v2.0` | `https://<keycloak>/realms/<realm>` | Discovery: `<issuer>/.well-known/openid-configuration` |
| App registration (OIDC) | **Client** (OpenID Connect) | Client ID, secret, redirect URIs, token settings |
| Enterprise application (SAML) | **Client** (SAML) | The client ID is the SP's entity ID |
| Entra Connect (sync / PTA / ADFS) | **User federation → LDAP** | Keycloak reads users and groups from AD and checks passwords against AD on every login. Nothing is synchronised back. |
| Synced users and groups | Federated users and groups | Imported into Keycloak's database as a cache, linked by `objectGUID` |
| UPN | Username | Configure `userPrincipalName` as the username attribute and users log in exactly as before |
| `oid` (object ID) | `sub` | Different values. `objectGUID` from AD (= Entra `onPremisesImmutableId`) can be added as a claim |
| `groups` claim (object IDs) | Group membership mapper | Keycloak sends group **names** (or paths) |
| App roles (`roles` claim) | Client roles + role mapper | Roles can be assigned to groups |
| Claims mapping / optional claims | **Protocol mappers** and **client scopes** | Per client ("dedicated scope") or shared |
| MFA (Authenticator, FIDO2) | OTP (TOTP apps) and WebAuthn | Users register again; registrations in Entra cannot be exported |
| Conditional Access | **Authentication flows** + **client policies** | See chapter 6. Device compliance and risk-based policies have no built-in equivalent |
| Named locations | Header condition behind a trusted reverse proxy | Conditional OTP Form; see chapter 6 |
| Smart lockout | **Brute force detection** | Realm settings → Security defenses |
| User assignment required | Flow override with role condition + "Deny access" | Per client |
| Sign-in logs, audit logs | **Events** (login events, admin events) | Realm settings → Events; enable and set retention |
| Seamless SSO on domain PCs | Kerberos / SPNEGO in the LDAP provider | Not covered in this lab |
| B2B guests, external IdPs | **Identity providers** (brokering) | Also used to keep Entra as an upstream IdP during a phased migration |

## How a login works in Keycloak

An application redirects the browser to Keycloak. Keycloak runs the realm's **browser flow** (or the
flow the client overrides it with): a tree of steps such as "cookie", "username and password", "OTP".
Each step has a requirement:

- **REQUIRED**: must succeed.
- **ALTERNATIVE**: one of the alternatives at the same level must succeed (for example: an existing SSO cookie, *or* the login form).
- **CONDITIONAL**: a sub-flow that only runs when its *condition* steps are true (for example "user has role X").
- **DISABLED**: skipped.

After the flow, Keycloak builds the token (OIDC) or assertion (SAML). Which claims or attributes end up in it is decided
by the client's **protocol mappers** and **client scopes**.

**Client policies** are a separate mechanism: rules that apply to clients and their requests regardless of
the login flow (for example "no password grant", "PKCE required"). They also validate changes made by administrators.

## Where users come from

Three options, from simplest to most work:

1. **LDAP user federation against AD** (this howto). Same accounts, same passwords, same groups. Keycloak needs network access to the domain controllers over LDAPS.
2. **Identity brokering with Entra ID as upstream IdP.** Users keep logging in at Microsoft; applications already talk to Keycloak. Useful as an intermediate step, not as the end state.
3. **Local Keycloak users.** Only for users that are not in AD. Passwords from Entra ID cannot be exported.
