# 7. Testing

## By hand

Use a private browser window for each user, so SSO sessions do not mix.

### OIDC app: http://LAB_HOST:8181

1. You are sent to Keycloak's login page (realm *Azure alternative lab*).
2. Log in as `alice@example.org` / `Test1234!`.
3. From outside the trusted network: OTP enrolment (QR code) the first time, OTP code after that.
4. Back at the app, whoami prints the request. Look for:

```
X-Forwarded-Email: alice@example.org
X-Forwarded-Groups: GG-Everyone,GG-HPC-Users,GG-Staff
X-Forwarded-Preferred-Username: alice@example.org
Authorization: Bearer eyJhbGciOi...
```

Decode the token payload (chapter 2) to see all claims. Log out: http://LAB_HOST:8181/oauth2/sign_out
(this ends the app session only; the Keycloak SSO session stays, so you are logged in again silently).
To end the Keycloak session too: Admin console → Sessions, or the account console
(http://LAB_HOST:8180/realms/azure-migration-test/account) → sign out.

bob and carol get *You are not assigned to this application.* (CA3).

### SAML app: http://LAB_HOST:8182

Log in as `bob@example.org`. The page shows JSON with the NameID and the attributes (chapter 5).
Use the browser's developer tools (Network tab, the POST to `/saml/acs`, form field `SAMLResponse`,
base64-decode it) to see the raw signed XML.

### Keycloak side

- **Users** → user → **Sessions**: active sessions per client.
- **Realm settings** → **Events** → *User events settings*: switch on *Save events*. Then **Events** shows
  logins, failures (with reason: `invalid_user_credentials`, `user_disabled`, `user_temporarily_disabled`,
  `access_denied`) and IP addresses. This is the equivalent of Entra's sign-in log; enable it in production.
- Log of the container: `docker compose logs -f keycloak`.

## The test script

`lab/ca_test.py` logs in the way a browser does: it follows redirects, keeps cookies, fills in the
login form, computes OTP codes, and submits SAML/OIDC responses to the apps. Only the Python standard
library is needed.

```bash
cd lab
LAB_HOST=192.0.2.10 python3 ca_test.py basic      # AD logins
LAB_HOST=192.0.2.10 python3 ca_test.py ca         # CA1-CA3
LAB_HOST=192.0.2.10 python3 ca_test.py lockout    # CA6 (locks bob!)
LAB_HOST=192.0.2.10 python3 ca_test.py            # everything
```

Requirements: run it from the address in `TRUSTED_PROXY` (it sends `X-Forwarded-For: 10.20.1.5` to
simulate the trusted network), and with fresh users (no OTP registered yet), because it can only produce
codes for OTP secrets it enrolled itself. To reset: delete bob's and carol's OTP credentials and unlock bob
(chapter 6, CA6).

How it gets OTP codes: on the *Configure OTP* page the secret is in a hidden form field `totpSecret`.
The authenticator app's key is that value base32-encoded; with it the script computes TOTP (RFC 6238, SHA-1,
6 digits, 30 s) like a phone app would. It waits for a new 30-second window before every code, because
Keycloak refuses a code that was already used.

### Results

Output from the verification run (lab rebuilt from scratch with the scripts in this repository):

```
AD alice, OIDC app (groups from AD, nested)          OIDC ok, user=alice@example.org groups=['GG-Everyone', 'GG-HPC-Users', 'GG-Staff']   [password > oidc-app]
AD bob, SAML app (NameID email, Entra attributes)    SAML ok, NameID=['bob@example.org']   [password > saml-post]
AD dave (disabled in AD), SAML app                   refused: Invalid username or password.   [password > password]
AD alice, wrong password                             refused: Invalid username or password.   [password > password]
CA2 bob, SAML app, from trusted network              SAML ok, NameID=['bob@example.org']   [password > saml-post]
CA2 bob, SAML app, from outside (OTP enrolment)      SAML ok, NameID=['bob@example.org']   [password > configure-otp > saml-post]
CA2 bob, SAML app, from outside again (OTP)          SAML ok, NameID=['bob@example.org']   [password > otp > saml-post]
CA1 carol (admin), SAML app, trusted network (enrol) SAML ok, NameID=['carol@example.org']   [password > configure-otp > saml-post]
CA1 carol (admin), SAML app, trusted network again   SAML ok, NameID=['carol@example.org']   [password > otp > saml-post]
CA3 alice (GG-HPC-Users), OIDC app, trusted network  OIDC ok, user=alice@example.org groups=['GG-Everyone', 'GG-HPC-Users', 'GG-Staff']   [password > oidc-app]
CA3 bob (not assigned), OIDC app, trusted network    refused: You are not assigned to this application.   [password > other]
CA3 carol (not assigned), OIDC app, trusted network  refused: You are not assigned to this application.   [password > otp > other]
CA6 bob, wrong password #1 .. #5                     refused: Invalid username or password.
CA6 bob, correct password after 5 failures           refused: Invalid username or password.
```

The part in brackets is the sequence of pages the script went through.

## Tests done by hand (not in the script)

| Test | How | Result |
|---|---|---|
| Password change in AD | `samba-tool user setpassword bob`, log in with old and new password | new works, old refused (after [problem 8](10-problems-and-solutions.md#8-old-password-still-works-after-a-password-change)) |
| CA5: enable direct access grants | `kcadm.sh update clients/<id> -s directAccessGrantsEnabled=true` | refused: invalid client metadata |
| CA5: login without PKCE | authorization URL without `code_challenge` | `invalid_request`, missing code_challenge_method |
| CA5: implicit flow | `response_type=token` | refused |
| CA6: lockout details | `kcadm.sh get attack-detection/brute-force/users/<id>` | `numFailures` 5, `disabled` true |
