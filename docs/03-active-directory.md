# 3. Active Directory as user source

In the Azure setup, Entra Connect copies users and groups from AD to Entra ID and either syncs password
hashes, passes logins through to AD, or federates to ADFS. Keycloak replaces all of that with one thing:
an **LDAP user federation provider** pointing at AD.

- Users and groups are read from AD (and cached in Keycloak's database, linked by `objectGUID`).
- Every password check is an LDAP bind against AD. Keycloak stores no AD passwords. A password change
  in AD is effective immediately.
- A user disabled in AD cannot log in.
- Edit mode `READ_ONLY`: Keycloak never writes to AD.

> The realm `azure-migration-test` must exist first: see the first section of [chapter 4](04-oidc-app.md#create-the-realm).

## The test directory

`lab/scripts/10-ad-populate.sh` (runs inside the Samba container) creates:

```
DC=ad,DC=example,DC=org
└── OU=Corp
    ├── OU=Users     alice, bob, carol, dave (disabled)
    ├── OU=Groups    GG-Staff, GG-HPC-Users, GG-Admins, GG-Everyone
    └── OU=Service   svc-keycloak
```

Details worth knowing:

- **UPN = email.** Users have `userPrincipalName` and `mail` = `name@example.org`, like most Entra tenants.
  The domain is `ad.example.org`, so `example.org` is added as an extra UPN suffix
  (`uPNSuffixes` on `CN=Partitions,CN=Configuration,...`), the same as you would in *Active Directory Domains and Trusts*.
  `samba-tool user create` sets the UPN to `name@ad.example.org`; the script replaces it with `ldbmodify`.
- **Nested groups.** GG-Everyone has GG-Staff and GG-Admins as members, so alice is a member of GG-Everyone
  through GG-Staff.
- **Disabled account.** dave has `userAccountControl` 514 (512 normal + 2 disabled).
- **Bind account.** `svc-keycloak` is a normal domain user with a non-expiring password. Any authenticated
  user can read users and groups in AD, so no extra rights are needed for a read-only setup.

The equivalent commands, if you want to type them yourself:

```bash
docker compose exec samba-dc bash
samba-tool ou create "OU=Corp,DC=ad,DC=example,DC=org"          # and OU=Users,OU=Corp ... etc.
samba-tool user create alice 'Test1234!' --given-name=Alice --surname=Jansen \
    --mail-address=alice@example.org --userou="OU=Users,OU=Corp" --use-username-as-cn
samba-tool group add GG-Staff --groupou="OU=Groups,OU=Corp"
samba-tool group addmembers GG-Staff alice
samba-tool group addmembers GG-Everyone GG-Staff,GG-Admins      # nesting
samba-tool user disable dave
samba-tool user show alice                                      # check
```

## Configuring the LDAP provider

### Admin console

Realm `azure-migration-test` → **User federation** → **Add Ldap providers**.

| Field | Value | Why |
|---|---|---|
| UI display name | `corp-ad` | |
| Vendor | **Active Directory** | Pre-fills AD defaults and creates AD-specific mappers (account controls) |
| Connection URL | `ldaps://dc1.ad.example.org:636` | LDAPS. The host name must match the DC certificate. For a real AD list several DCs separated by spaces |
| Use Truststore SPI | Always | Use Keycloak's truststore, which contains the DC's CA (`KC_TRUSTSTORE_PATHS`) |
| Connection pooling | On | |
| Bind type | simple | |
| Bind DN | `CN=svc-keycloak,OU=Service,OU=Corp,DC=ad,DC=example,DC=org` | A UPN (`svc-keycloak@ad.example.org`) also works against AD |
| Bind credentials | the `LDAP_BIND_PASS` from `.env` | |
| Edit mode | **READ_ONLY** | Keycloak never writes to AD; users cannot change profile fields that come from AD |
| Users DN | `OU=Users,OU=Corp,DC=ad,DC=example,DC=org` | Limit to where your users are |
| Username LDAP attribute | **`userPrincipalName`** | Users log in with their UPN, as in Azure. (`sAMAccountName` is the AD default) |
| RDN LDAP attribute | `cn` | |
| UUID LDAP attribute | `objectGUID` | Stable link between the Keycloak user and the AD object |
| User object classes | `person, organizationalPerson, user` | |
| Search scope | Subtree | Include sub-OUs |
| Pagination | On | AD returns at most 1000 objects per page |
| Import users | On | Users are cached in Keycloak (needed for role mappings, OTP credentials, sessions) |
| Sync registrations | Off | No user creation in AD from Keycloak |
| Trust email | On | `email_verified=true` for AD addresses |
| Periodic full sync | On, 86400 s | Picks up new and deleted users |
| Periodic changed users sync | On, 3600 s | |

Click **Test connection** and **Test authentication** before saving. Save.

### Mappers

Open the provider → **Mappers** tab. With vendor Active Directory Keycloak creates: `username`, `email`,
`last name`, `full name`, `MSAD account controls`, `Kerberos principal attribute mapper`,
`creation date`, `modify date`. Two changes and two additions:

1. **Delete `full name`, add `first name`.** For AD, Keycloak's default *full name* mapper takes `cn` and splits it
   into first and last name. That only works when `cn` happens to be "First Last" (in the lab `cn` is the
   account name, so alice's first name became "alice").
   Add mapper → type **user-attribute-ldap-mapper**: name `first name`, User model attribute `firstName`,
   LDAP attribute `givenName`, Read only on, Always read value from LDAP on.
   ([problem 6](10-problems-and-solutions.md#6-first-name-is-the-account-name))
2. **Add `objectGUID`** (user-attribute-ldap-mapper): User model attribute `objectGUID`, LDAP attribute `objectGUID`,
   Read only on, **Is binary attribute** on. This keeps the AD object's GUID on the Keycloak user. Entra's
   `onPremisesImmutableId` is the same GUID, base64 encoded, so this is the bridge for applications that
   identify users by an Azure-side ID.
3. **Add `ad-groups`**, type **group-ldap-mapper**:

| Field | Value |
|---|---|
| LDAP Groups DN | `OU=Groups,OU=Corp,DC=ad,DC=example,DC=org` |
| Group name LDAP attribute | `cn` |
| Group object classes | `group` |
| Preserve group inheritance | **Off** |
| Ignore missing groups | Off |
| Membership LDAP attribute | `member` |
| Membership attribute type | DN |
| Mode | READ_ONLY |
| User groups retrieve strategy | **LOAD_GROUPS_BY_MEMBER_ATTRIBUTE_RECURSIVELY** |
| Member-of LDAP attribute | `memberOf` |
| Drop non-existing groups during sync | Off |

**Why inheritance off and the recursive strategy:** Entra's `groups` claim contains all groups a user is a
member of, directly *or through nesting*. The recursive strategy asks AD for transitive membership
(the `LDAP_MATCHING_RULE_IN_CHAIN` query), so alice is a member of GG-Everyone. With *Preserve group inheritance*
on, Keycloak instead builds a group tree (GG-Everyone with sub-groups GG-Staff and GG-Admins) and a token
only lists the user's direct groups. ([problem 7](10-problems-and-solutions.md#7-nested-groups-missing-from-tokens))

If you change *Preserve group inheritance* after groups were imported, delete the imported groups first and sync again.

### Sync

Provider → **Action** → *Sync all users*; then Mappers → `ad-groups` → *Sync LDAP groups to Keycloak*.
Users are also imported on their first login, but groups must be synced for role mappings (chapter 6).

### Command line

The same with `kcadm.sh` is in `lab/scripts/30-ldap-ad.sh`. The core:

```bash
kcadm.sh create components -r azure-migration-test -s name=corp-ad -s providerId=ldap \
  -s providerType=org.keycloak.storage.UserStorageProvider -s parentId=<realm id> \
  -s 'config.vendor=["ad"]' -s 'config.editMode=["READ_ONLY"]' \
  -s 'config.connectionUrl=["ldaps://dc1.ad.example.org:636"]' -s 'config.useTruststoreSpi=["always"]' \
  -s 'config.usernameLDAPAttribute=["userPrincipalName"]' -s 'config.uuidLDAPAttribute=["objectGUID"]' ...
kcadm.sh create user-storage/<provider id>/sync?action=triggerFullSync -r azure-migration-test
```

Note the format: every `config` value of a component is a JSON **array** of strings.

## Checking the result

**Users** list: `alice@example.org` etc., with a link icon (federated). Open alice → **Groups**:
GG-Everyone, GG-HPC-Users, GG-Staff. dave shows as disabled.

What was tested:

| Test | Result |
|---|---|
| Login with UPN and AD password (OIDC and SAML app) | works, names and groups from AD |
| Disabled AD account | refused ("Invalid username or password.") |
| Wrong password | refused |
| Password changed in AD | new password works immediately, old one refused |

A disabled account gets the same generic message as a wrong password: AD refuses the bind and Keycloak does
not reveal whether the account exists ([problem 9](10-problems-and-solutions.md#9-disabled-user-gets-invalid-username-or-password)).

## For your real AD

- **Connection URL**: several DCs, e.g. `ldaps://dc1.corp.example:636 ldaps://dc2.corp.example:636`, or a DNS name that load-balances.
- **CA**: export your AD CS root (and intermediate) CA as PEM and add it to `KC_TRUSTSTORE_PATHS`
  (comma separated paths or a directory).
- **Bind account**: a dedicated, non-privileged service account with a long random password; exclude it from
  password expiry or rotate it with a procedure. Keycloak only needs read access.
- **Users DN / filter**: point at the OUs that hold real users; use *Custom user LDAP filter* to exclude service
  accounts, e.g. `(!(sAMAccountName=svc-*))`, or include only members of a group:
  `(memberOf:1.2.840.113556.1.4.1941:=CN=GG-Keycloak-Users,OU=Groups,DC=corp,DC=example)`.
- **Groups**: only the groups that applications use. Large directories: limit *LDAP Groups DN* or add an LDAP filter on the group mapper.
- **Seamless SSO**: Kerberos/SPNEGO can be enabled on the LDAP provider (*Allow Kerberos authentication*, keytab for an HTTP SPN). Not tested here.
- **Password changes**: with READ_ONLY users change their password as they do today (Windows, AD tools). Expired passwords: AD refuses the bind; Keycloak cannot offer a "change password" screen in READ_ONLY mode.
