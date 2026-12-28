# 10. Problems and solutions

Everything that went wrong while building and verifying this lab, in the order it happened, with the cause
and the fix. Versions: Keycloak 26.8.4, Samba 4.25.4.

## Test applications

### 1. OIDC test app fails with "state did not match"

**Symptom.** The first OIDC test app, `ghcr.io/beryju/oidc-test-client`, sent the user to Keycloak, the login
succeeded, and back at the app every time: *state did not match*.

**Cause.** The app stores the OAuth `state` in a cookie with the `Secure` flag. Over plain http the browser
stores but never returns a Secure cookie, so the app cannot compare the state.

**Fix.** Replaced it with oauth2-proxy (+ whoami), which has `--cookie-secure=false`. In production, use https and
this does not occur.

**Lesson.** "state mismatch" after a successful IdP login is almost always a cookie problem (Secure flag on http,
SameSite, wrong domain, or two app instances without a shared session store), not an IdP problem.

### 2. SAML NameID is a random transient ID

**Symptom.** The SAML app received a NameID like `G-3f2a...` with format `transient`, although the client had
Name ID format *email*.

**Cause.** The SP's AuthnRequest asks for `NameIDPolicy Format=transient`, and Keycloak honours the SP's request
over the client setting unless forced. In addition, the first script set the attribute with a wrong name:
`saml.force.name.id.format` (dots) instead of **`saml_force_name_id_format`** (underscores). Keycloak accepts
unknown attributes silently.

**Fix.** Console: client → *Force name ID format* On. kcadm: `-s 'attributes."saml_force_name_id_format"=true'`.

**Lesson.** When setting client attributes from scripts, read them back (`kcadm.sh get clients/<id>`) or compare
with an export of a client configured in the console. Wrong attribute names give no error.

### 3. The SAML "name" mapper was silently skipped

**Symptom.** The assertion lacked the `.../claims/name` attribute; the script reported nothing.

**Cause.** The script checked "does a mapper called *name* exist?" with `grep '"name"'` on the JSON output.
Every mapper has a JSON key `"name"`, so the check always said yes.

**Fix.** List names only and match whole lines:
`kcadm.sh get .../protocol-mappers/models --fields name --format csv --noquotes | grep -qx name`
(`has_mapper` in `lab/scripts/lib-kcadm.sh`).

### 4. SAML assertion contains a long role list

**Symptom.** Next to the configured attributes, the assertion had a multi-valued `Role` attribute:
`default-roles-azure-migration-test`, `offline_access`, `uma_authorization`, `manage-account`, ...

**Cause.** New SAML clients get the default client scope `role_list`.

**Fix.** Client → *Client scopes* → remove `role_list`. Script: delete it from `clients/<id>/default-client-scopes`.

## Active Directory

### 5. Keycloak cannot read the AD CA: permission denied

**Symptom.** Keycloak did not start: it could not read the CA file configured in `KC_TRUSTSTORE_PATHS`.

**Cause.** The first attempt mounted Samba's `private` volume into Keycloak and pointed at
`private/tls/ca.pem`. Keycloak runs as a non-root user; the directory is root-only. More importantly, that volume
contains the domain's secrets (`sam.ldb`, `secrets.ldb`, TLS private key): Keycloak should never see it.

**Fix.** Copy only the CA certificate out of the DC and mount that one file:
`docker compose exec -T samba-dc cat /usr/local/samba/private/tls/ca.pem > certs/ad-ca.pem`.

Related: if the file does not exist when the container starts, Docker creates an empty *directory* with that name
as bind-mount source. Always copy the CA before the first `docker compose up keycloak`.

### 6. First name is the account name

**Symptom.** alice's first name in Keycloak and in tokens was "alice" and the last name was correct.

**Cause.** For vendor Active Directory Keycloak creates a *full name* mapper that reads `cn` and splits it into
first and last name. In the lab `cn` is the account name (`--use-username-as-cn`). In real ADs `cn` is often
"Last, First" or includes a department.

**Fix.** Delete *full name*, add a *user-attribute-ldap-mapper* `givenName` → `firstName` (the default *last
name* mapper already maps `sn`).

### 7. Nested groups missing from tokens

**Symptom.** alice is in GG-Staff, which is in GG-Everyone. The token contained GG-HPC-Users and GG-Staff only.
In Keycloak, GG-Staff appeared as a sub-group of GG-Everyone.

**Cause.** *Preserve group inheritance* On (default) mirrors AD nesting as a Keycloak group tree. The group
mapper then puts only direct memberships in tokens. Entra's `groups` claim is transitive and flat.

**Fix.** Group mapper: *Preserve group inheritance* Off, *User groups retrieve strategy*
`LOAD_GROUPS_BY_MEMBER_ATTRIBUTE_RECURSIVELY`. Changing inheritance requires deleting the imported groups and
syncing again (Keycloak does not flatten an existing tree).

### 8. Old password still works after a password change

**Symptom.** After `samba-tool user setpassword bob`, both the new and the old password worked in Keycloak.

**Cause.** Not Keycloak: Samba accepts the previous password for NTLM and LDAP for 60 minutes after a change
(`old password allowed period`, a Samba-specific setting modelled on Windows behaviour for NTLM). Keycloak
binds with whatever the user typed; if AD accepts it, the login succeeds.

**Fix (lab).** `old password allowed period = 0` in `smb.conf` and restart the DC. Retested: old password refused.

**Lesson.** Keycloak does not cache passwords for LDAP users; the password check is exactly what the DC says.
On Windows AD the equivalent setting (OldPasswordAllowedPeriod) is documented for NTLM; test this with your own DCs rather than assume.

### 9. Disabled user gets "Invalid username or password"

Not a bug. dave, disabled in AD, gets the same message as a wrong password. AD refuses the bind
Keycloak shows the generic error so that it does not reveal which accounts exist. Admins see the
reason in the events (`user_disabled` / `invalid_user_credentials`) and dave shows as disabled after a sync.

## Conditional Access

### 10. kcadm fails on flow names with spaces

**Symptom.** Commands like `kcadm.sh create authentication/flows/My Flow/executions/execution` failed.

**Cause.** Flow aliases are part of the REST path; spaces break the URL (and shell quoting).

**Fix.** Use names with dashes (`browser-ca`, `app-oidc-test-assignment`). The display name of an execution is
a separate field and can still be anything.

### 11. HTTP 400 when setting the header pattern

**Symptom.** Setting the Conditional OTP *Skip OTP for Header* to `X-Forwarded-For: 10\.20\..*` with
`kcadm.sh ... -b '{"config":{"noOtpRequiredForHeaderPattern":"X-Forwarded-For: 10\.20\..*"}}'` returned 400.

**Cause.** `\.` is not a valid escape in JSON.

**Fix.** Double the backslashes in JSON: `"X-Forwarded-For: 10\\.20\\..*"`. In the admin console type it with
single backslashes. The script does this with `sed 's/\\/\\\\/g'`.

### 12. Trusted network header is ignored

**Symptom.** bob, sending `X-Forwarded-For: 10.20.1.5`, was still asked for an OTP. The pattern was correct.

**Cause.** Read in the Keycloak source of the Conditional OTP Form: the *skip* header rule is only used when
Keycloak is configured with proxy headers **and** the request comes from a trusted proxy address. Otherwise
anyone could skip MFA by sending a header. (The *force* rule has no such restriction.)

**Fix.** `KC_PROXY_HEADERS=xforwarded` and `KC_PROXY_TRUSTED_ADDRESSES=<proxy IP>` (the test PC in the lab).

Also learned from the source: the pattern is matched against each header as the full string `Name: value`
(Java `matches()`, the **whole** string must match) and case-insensitively, so an `(?i)` prefix is not needed and
a pattern without the header name never matches.

### 13. Every client update fails after adding the client policy

**Symptom.** After creating the client profile with `reject-ropc-grant`, any change to any client (console or
kcadm) failed with *unknown_error*. The server log showed a `NullPointerException` in the ROPC executor.

**Cause.** The executor reads its `auto-configure` option without a default. Created through the REST API
with an empty configuration, the value is null.

**Fix.** Give every executor an explicit configuration: `{"auto-configure":"false"}`. (Creating the executor in
the console sets the value.)

### 14. Client update fails with a NullPointerException in RejectImplicitGrantExecutor

**Symptom.** Found during the from-scratch verification: on a fresh lab the CA script failed on
`kcadm.sh update clients/<id> -b '{"authenticationFlowBindingOverrides":{...}}'`:

```
NullPointerException: Cannot invoke "java.lang.Boolean.booleanValue()" because the return value of
"ClientRepresentation.isImplicitFlowEnabled()" is null
  at RejectImplicitGrantExecutor.validate(RejectImplicitGrantExecutor.java:109)
```

**Cause.** A partial update (`-b` with only the changed field) sends a client representation where
`implicitFlowEnabled` is absent. The executor validates the update and does not handle a missing value.
`kcadm.sh update --merge` did not help.

**Fix.** The script turns the client policies off at the start (`{"policies":[]}`), changes the clients, and
turns CA5 on again at the end. The admin console always sends the full client, so it is not affected.

### 15. A flow cannot be deleted while a client uses it

**Symptom.** Rebuilding the flows failed: the old `app-oidc-test-assignment` could not be deleted because the
client still had it as browser flow override. `kcadm.sh update clients/<id> -s 'authenticationFlowBindingOverrides={}'`
did not remove the binding.

**Cause.** Apparently an empty map is treated as "nothing to change"; the override has to be set to null explicitly.

**Fix.** `kcadm.sh update clients/<id> -b '{"authenticationFlowBindingOverrides":{"browser":null}}'`, then delete
and rebuild the flow, then bind it again. Similarly the realm's browser flow is set back to `browser` before
`browser-ca` is rebuilt.

## Scripting and test automation

### 16. The OTP secret is not on the enrolment page

**Symptom.** The test script could not find the OTP secret: by default the *Configure OTP* page shows only a QR code
(the text key appears after clicking *Unable to scan?*).

**Fix.** The form has a hidden field `totpSecret` (the raw secret). The authenticator key is
`base32(totpSecret)`; the script computes the codes from that.

### 17. The lockout test kept resubmitting

**Symptom.** After a wrong password the login page came back and the script submitted the form again in a loop,
making the failure count unpredictable.

**Fix.** If the password form appears again after submitting a password, the attempt is counted as refused and
the script reads the error message.

### 18. No awk in the Keycloak image

The Keycloak image is minimal (UBI micro): no `awk`, `jq`, `curl` or `python`. The scripts run inside the container
with bash, `grep`, `cut`, `sed`, `head`, and use kcadm's `--fields ... --format csv --noquotes` to get values.

### 19. A grep without a match stopped the script

**Symptom.** Found during verification: on an empty realm the CA script stopped silently right after "rebuild flow".

**Cause.** `set -o pipefail` plus `grep` in a lookup helper: when the flow did not exist yet grep returned 1,
which made the whole pipeline fail and `set -e` ended the script.

**Fix.** `{ grep ... || true; }` inside lookup pipelines.

**Lesson.** Run setup scripts against a completely empty system, and twice in a row (the second run must also
succeed). Both of the last two bugs (14 and 19) only showed up that way.

### 20. Samba AD needs a privileged container

The image's documentation requires `privileged: true` (Samba sets ACLs and extended attributes on its sysvol); the lab did not try without.
Acceptable for a test VM or lab host; on shared Docker hosts use a VM for the DC instead.
