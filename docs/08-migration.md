# 8. Migrating applications and effort

## Before you start: inventory

Export from Entra ID (portal or Graph) for every enterprise application / app registration:

| Item | Where in Entra | Needed for |
|---|---|---|
| Protocol (OIDC, SAML, WS-Fed, password SSO, app proxy) | Enterprise app → Single sign-on | OIDC and SAML move; password SSO and App Proxy have no Keycloak equivalent |
| Redirect / reply URLs | App registration → Authentication / SAML config | client redirect URIs / ACS URL |
| Entity ID (SAML) | Basic SAML configuration | client ID |
| Claims / attributes | Attributes & Claims, Token configuration | protocol mappers |
| Group claims (and as IDs or names) | Token configuration | group mapper; app config if it compares GUIDs |
| App roles | App registration → App roles | client roles |
| Users and groups assigned, "Assignment required" | Enterprise app → Users and groups / Properties | CA3-style flow override |
| CA policies that include the app | Conditional Access | chapter 6 |
| API permissions (Graph, other APIs) | API permissions | apps that call Microsoft Graph keep needing Entra |
| Certificates and secrets, expiry | Certificates & secrets | new secrets from Keycloak |

## Per application

1. **Create the client** in Keycloak (chapter 4 or 5) with the same redirect URIs / ACS URL.
2. **Mappers**: reproduce the claims the app reads. For SAML, use Entra's attribute names (chapter 5) and the SP
   needs no mapping changes.
3. **Access**: if "Assignment required" was on, add a role and flow override (CA3).
4. **Change the app**: issuer / metadata URL, client ID, secret or IdP certificate.
5. **User matching**: check how the app links a login to its local user. By email / UPN: nothing to do.
   By `sub` or `oid` (stored in the app's database): plan a re-link (most apps can match on email at first login,
   or update the stored IDs with a script; `objectGUID` is available as attribute).
6. **Groups**: if the app compares group object IDs, change its configuration to group names.
7. **Test** with a test user, then a pilot group, then everyone.
8. **Rollback**: keep the Entra app registration until the switch is proven; switching back is reverting step 4.

### What to expect per kind of application

| Application | Effort | Notes |
|---|---|---|
| Generic OIDC (most open source and modern SaaS) | low | new issuer, client ID, secret |
| SAML SP configured with metadata | low | new metadata URL; Entra attribute names keep mappings valid |
| App that stores `oid`/`sub` | medium | user re-link |
| App that compares group GUIDs | medium | group names in config |
| App using app roles | medium | client roles + `roles` mapper |
| App calling Microsoft Graph / Azure APIs with the user's token | high / no | needs Entra tokens; keep it on Entra, or broker |
| Microsoft 365, Azure portal, Intune, Teams | n/a | stay on Entra ID (see below) |
| Apps using Entra App Proxy or password-based SSO | high | different solution needed (reverse proxy + OIDC) |
| Desktop / mobile apps with MSAL | medium | public client + PKCE; MSAL works with generic OIDC only partly |

## Microsoft 365 stays on Entra ID

Microsoft 365, Teams, Exchange Online and the Azure portal only accept Entra ID. If you use them, Entra ID
remains and AD → Entra sync stays. Keycloak then replaces Entra **for your other applications**. Federating
the M365 domain to Keycloak (Entra → SAML IdP) is technically possible but not supported by Microsoft for
Keycloak and moves MFA/CA for Microsoft 365 into Keycloak; not covered here.

## Users and the AD sync type

Whether Entra Connect uses password hash sync, pass-through authentication or ADFS does not matter for
Keycloak: Keycloak binds directly to AD. What matters:

- Users that **only exist in Entra** (cloud-only, guests) are not in AD. They need local Keycloak accounts or
  another identity provider (brokering).
- **MFA**: users register OTP or WebAuthn again in Keycloak (on first required login; chapter 6). Plan
  communication and helpdesk time. Methods registered in Entra cannot be exported.
- **Self-service password reset**: Entra SSPR with writeback does not exist in Keycloak with a READ_ONLY
  AD. Users keep changing passwords in Windows; or use a separate tool.

## Phased approach

1. **Keycloak next to Entra.** Production Keycloak (chapter 9), AD federation, MFA policy.
2. **Optional: Entra as upstream IdP.** Add Entra ID as an *Identity provider* (OpenID Connect v1.0) in
   Keycloak. Apps move to Keycloak one by one while users still log in at Microsoft with their existing MFA;
   when all apps have moved, switch users to the AD login and Keycloak MFA. This separates "app moves" from
   "users change their login experience". Not tested in this lab.
3. **Move apps** in order of effort (table above), with a pilot group per app.
4. **Switch MFA** to Keycloak for all users, remove the brokering.
5. **Clean up** the Entra app registrations.

## Effort estimate (lab experience)

| Task | Effort |
|---|---|
| Keycloak production install (HA, DB, proxy, TLS, monitoring, backups) | 3-5 days |
| AD federation incl. groups, testing | 1 day |
| CA policies (flows, roles, client policies) | 1-2 days |
| Per simple OIDC / SAML app | 1-4 hours |
| Per app with ID re-linking or roles | 1-3 days |
| MFA rollout and communication | depends on user count |

These are rough estimates for someone new to Keycloak. In the lab most of the time went into the issues in
[chapter 10](10-problems-and-solutions.md); with this howto they should cost no time.
