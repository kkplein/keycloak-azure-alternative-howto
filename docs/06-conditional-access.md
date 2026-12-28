# 6. Conditional Access

Keycloak has no single "Conditional Access" screen. The same results come from three places:

| Mechanism | Where | Decides |
|---|---|---|
| **Authentication flows** | Authentication | *how* a user logs in: which steps, MFA or not, deny access |
| **Client policies** | Realm settings → Client policies | what clients and requests are allowed (grant types, PKCE, ...) |
| **Realm / client settings** | Realm settings, client Advanced tab | lockout, session lifetimes |

Policies target **roles** rather than groups in flow conditions, so each policy gets a realm role that is
assigned to an AD group. That mirrors "Include: group X" in an Entra CA policy, and you can still change
membership in AD.

The six samples:

| # | Entra CA policy | Keycloak |
|---|---|---|
| CA1 | Require MFA for administrators | Conditional OTP Form: `forceOtpRole` |
| CA2 | Require MFA except from trusted locations | Conditional OTP Form: header pattern + trusted reverse proxy |
| CA3 | App: user assignment required | Client flow override: role condition + Deny access |
| CA4 | Sign-in frequency | Client session lifetimes |
| CA5 | Block legacy authentication | Client policy: no password grant, no implicit, PKCE |
| CA6 | Smart lockout | Brute force detection |

Reference script: `lab/scripts/40-conditional-access.sh`. Below: the console steps.

## Preparation: roles linked to AD groups

**Realm roles** → **Create role**: `ca-mfa-admins` ("CA1: MFA always required"). Again: `app-oidc-test`.

**Groups** → `GG-Admins` → **Role mapping** → *Assign role* → `ca-mfa-admins`.
**Groups** → `GG-HPC-Users` → **Role mapping** → *Assign role* → `app-oidc-test`.

The groups come from AD (read-only), but role mappings are stored in Keycloak, so this works.

## CA1 + CA2: MFA for admins, and outside the trusted network

Both are done by one step: **Conditional OTP Form**. It decides per login whether to ask for an OTP, by
checking in this order (the first rule that gives an answer wins):

1. a user attribute (skip/force) - not used here
2. **role**: *skip* role, then **force** role → CA1
3. **HTTP request header**: *skip* pattern, then *force* pattern → CA2
4. the **default outcome** → force (MFA unless one of the rules above said skip)

Because the role is checked before the header, admins always get OTP, even from the trusted network.

### Build the flow

**Authentication** → **Create flow**: name `browser-ca`, type *Basic flow*. Then:

1. **Add execution** → *Cookie* → requirement **Alternative**.
2. **Add sub-flow** → `browser-ca-forms`, *Generic* → requirement **Alternative**.
3. In `browser-ca-forms`: **+** → *Add execution* → **Username Password Form** → **Required**.
4. In `browser-ca-forms`: *Add execution* → **Conditional OTP Form** → **Required**.
5. The gear icon next to *Conditional OTP Form* → configuration:

| Field | Value |
|---|---|
| Alias | `ca-mfa-browser` |
| Force OTP for Role | `ca-mfa-admins` |
| Skip OTP for Header | `X-Forwarded-For: 10\.20\..*` |
| Fallback OTP handling | **force** |

6. Action menu (top right) → **Bind flow** → *Browser flow*.

Result:

```
browser-ca
├── Cookie                         ALTERNATIVE   (existing SSO session)
└── browser-ca-forms               ALTERNATIVE
    ├── Username Password Form     REQUIRED
    └── Conditional OTP Form       REQUIRED      (force for ca-mfa-admins; skip from 10.20.x.x; else force)
```

Use dashes in flow names: names with spaces break `kcadm.sh` URLs
([problem 10](10-problems-and-solutions.md#10-kcadm-fails-on-flow-names-with-spaces)).

### The trusted network needs a trusted proxy

The header rule only **skips** OTP when the request came through a proxy Keycloak trusts. Keycloak must be
started with:

```
KC_PROXY_HEADERS=xforwarded
KC_PROXY_TRUSTED_ADDRESSES=<IP of your reverse proxy>
```

Without that, any client could send `X-Forwarded-For: 10.20.1.1` and skip MFA, so Keycloak ignores the
skip pattern; everyone gets OTP. This cost some debugging
([problem 12](10-problems-and-solutions.md#12-trusted-network-header-is-ignored)). The *force* pattern is not
restricted this way (forcing MFA is never a security risk).

Other details of the header rule:
- It is matched against each header line as `Name: value`, the **whole** line (`matches()`), case-insensitive.
  So `10\.20\..*` alone would never match; it must start with the header name.
- In JSON (REST, kcadm `-b`) the backslashes must be doubled: `"X-Forwarded-For: 10\\.20\\..*"`
  ([problem 11](10-problems-and-solutions.md#11-http-400-when-setting-the-header-pattern)).
- Your reverse proxy must **overwrite** `X-Forwarded-For` with the real client address, not append to what the client sent.
- In the lab there is no reverse proxy: the PC running the tests is configured as trusted proxy and sends the header itself.

### MFA registration comes for free

When OTP is required and the user has no OTP credential yet, Conditional OTP Form adds the *Configure OTP*
required action: the user sees a QR code, scans it with an authenticator app (FreeOTP, Google Authenticator,
Microsoft Authenticator, ...), enters a code, and continues. Same as Entra's "register for MFA" on first sign-in.
Reset a user's OTP: **Users** → user → **Credentials** → delete the OTP credential.

### Tested

| Who / from where | Result |
|---|---|
| bob, trusted network (XFF 10.20.1.5) | password only |
| bob, elsewhere, first time | password → OTP enrolment → logged in |
| bob, elsewhere, again | password → OTP → logged in |
| carol (GG-Admins), trusted network | password → OTP enrolment, then OTP every time |

## CA3: only assigned users may use an application

Entra: Enterprise app → Properties → *Assignment required* = Yes, plus the users/groups assigned.
Keycloak: a separate login flow for that client, which denies users without the role.

A client flow override cannot *reference* another top-level flow, so the login steps of `browser-ca` are
repeated inside it.

**Authentication** → **Create flow** `app-oidc-test-assignment` (Basic flow):

```
app-oidc-test-assignment
├── app-oidc-test-authenticate          REQUIRED     (sub-flow, Generic)
│   ├── Cookie                          ALTERNATIVE
│   └── app-oidc-test-forms             ALTERNATIVE  (sub-flow)
│       ├── Username Password Form      REQUIRED
│       └── Conditional OTP Form        REQUIRED     (same config as browser-ca, alias ca-mfa-app-oidc-test)
└── app-oidc-test-not-assigned          CONDITIONAL  (sub-flow)
    ├── Condition - user role           REQUIRED     role app-oidc-test, Negate output ON
    └── Deny access                     REQUIRED     error message "You are not assigned to this application."
```

The conditional sub-flow runs only when its condition is true: "user does **not** have role `app-oidc-test`".
Then *Deny access* stops the login with the message.

Bind it to the client: **Clients** → `oidc-test-app` → **Advanced** tab → *Authentication flow overrides* →
**Browser Flow** = `app-oidc-test-assignment` → Save.

Tested: alice (GG-HPC-Users) gets in; bob and carol see "You are not assigned to this application." (carol
after her OTP, because the authentication part runs first).

Alternative with less duplication: put the not-assigned sub-flow in the realm browser flow and add a
*Condition - client scope* (a client scope that only this client has) next to the role condition.

## CA4: sign-in frequency

**Clients** → `oidc-test-app` → **Advanced** tab → *Advanced settings*:
**Client Session Max** 1 hour, **Client Session Idle** 30 minutes.

This limits how long tokens for this client can be refreshed; after that the application has to send the
user to Keycloak again. If the realm SSO session is still valid, that is silent (no password prompt), like
Entra's sign-in frequency with a valid session... except that Entra forces re-authentication. For a real
"re-enter password every N hours" for one application, give that client its own flow without the *Cookie*
step, or use the `max_age` parameter in the application's authorization request.

Configured only; not tested by the scripts.

## CA5: block legacy authentication

Entra blocks "legacy authentication" (basic auth protocols). The OIDC equivalent is: no resource owner
password grant (the app collects the password), no implicit flow, and PKCE for every code flow.

**Realm settings** → **Client policies** tab:

1. **Profiles** → *Create client profile* `ca-block-legacy`, add executors:
   - `reject-ropc-grant` with **Auto-configure off** - must be set explicitly, see below
   - `reject-implicit-grant`, Auto-configure off
   - `pkce-enforcer`, Auto-configure off
2. **Policies** → *Create client policy* `ca-block-legacy-all-clients`: condition **any-client**, profile `ca-block-legacy`, enabled.

Or with the JSON editor on both tabs (this is what the script uses):

```json
{"profiles":[{"name":"ca-block-legacy","executors":[
  {"executor":"reject-ropc-grant","configuration":{"auto-configure":"false"}},
  {"executor":"reject-implicit-grant","configuration":{"auto-configure":"false"}},
  {"executor":"pkce-enforcer","configuration":{"auto-configure":"false"}}]}]}
```
```json
{"policies":[{"name":"ca-block-legacy-all-clients","enabled":true,
  "conditions":[{"condition":"any-client","configuration":{}}],"profiles":["ca-block-legacy"]}]}
```

"Auto-configure" would silently change client settings to comply; off means non-compliant changes and
requests are refused.

Tested:

| Attempt | Result |
|---|---|
| An admin enables *Direct access grants* on a client | refused: `Invalid client metadata: resource owner password credentials grant enabled` |
| Authorization request without `code_challenge` | `error=invalid_request`, *Missing parameter: code_challenge_method* |
| Implicit flow (`response_type=token`) | `unauthorized_client`, implicit flow disabled |

Two Keycloak 26.8.4 bugs showed up here:
- `reject-ropc-grant` without an explicit `auto-configure` value makes **every client update** fail with a
  NullPointerException ([problem 13](10-problems-and-solutions.md#13-every-client-update-fails-after-adding-the-client-policy)).
- `reject-implicit-grant` crashes on a **partial** client update through the REST API (only the changed field sent).
  The script therefore switches the policies off while it reconfigures clients and on again at the end
  ([problem 14](10-problems-and-solutions.md#14-client-update-fails-with-a-nullpointerexception-in-rejectimplicitgrantexecutor)).

## CA6: smart lockout

**Realm settings** → **Security defenses** → **Brute force detection**: *Lockout temporarily*.

| Field | Value |
|---|---|
| Max login failures | 5 |
| Wait increment | 1 minute |
| Max wait | 15 minutes |
| Failure reset time | 12 hours |
| Quick login check milliseconds / minimum quick login wait | 1000 ms / 1 minute |

Tested: after 5 wrong passwords bob's correct password is refused as well, with the same message
("Invalid username or password."), so an attacker cannot tell that the account is locked. Unlock: **Users** →
bob → toggle *Brute force: locked* off, or `kcadm.sh delete attack-detection/brute-force/users/<id>`.

AD has its own lockout policy. Make Keycloak's lockout trigger **before** AD's (fewer attempts), otherwise
password spraying through Keycloak can lock accounts in AD for everything else.

With trusted proxy headers configured, the failure is logged with the real client IP (`lastIPFailure`).

## What has no built-in equivalent

| Entra CA feature | Status in Keycloak |
|---|---|
| Device compliance / hybrid joined (Intune) | none; needs an extension or a client-certificate based approach |
| Sign-in risk, user risk (Identity Protection) | none built in |
| Named locations by country | none; possible with a reverse proxy (GeoIP) that sets a header, combined with the header rule |
| Terms of use | *Terms and Conditions* required action (once, not per app) |
| Authentication strengths (phishing-resistant MFA) | step-up authentication with LoA levels (`acr`), *Condition - Level of Authentication*, WebAuthn |
| Report-only mode | none; test in a separate realm or flow |
