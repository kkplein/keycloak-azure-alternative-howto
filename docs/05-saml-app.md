# 5. A SAML application

The equivalent of an Entra **enterprise application** with SAML single sign-on.

## Create the client

**Clients** → **Create client**:

1. *General settings*: Client type **SAML**, Client ID **`saml-test-sp`**. For SAML the client ID *is* the SP's
   entity ID (Entra: "Identifier (Entity ID)"); it must match what the SP sends as Issuer.
2. *Login settings*: Valid redirect URIs `http://LAB_HOST:8182/*`.

Save, then on the **Settings** tab:

| Section / field | Value | Entra equivalent / why |
|---|---|---|
| SAML capabilities → Name ID format | **email** | "Unique User Identifier" = user.mail / UPN |
| SAML capabilities → Force name ID format | **On** | The SP requests `transient` in its AuthnRequest; without forcing, Keycloak follows the SP and sends a random ID ([problem 2](10-problems-and-solutions.md#2-saml-nameid-is-a-random-transient-id)) |
| Signature and Encryption → Sign documents | On | the response is signed |
| Signature and Encryption → Sign assertions | On | the assertion is signed (Entra signs the assertion by default) |
| Signature algorithm | RSA_SHA256 | |

**Keys** tab: *Client signature required* **Off**, because the test SP does not sign its requests.
If an SP signs AuthnRequests, import its certificate here and leave it on.

**Advanced** tab → *Fine Grain SAML Endpoint Configuration* → **Assertion Consumer Service POST Binding URL**:
`http://LAB_HOST:8182/saml/acs` (Entra: "Reply URL").

## Attributes with Entra names

An SP that was configured for Entra ID expects Entra's claim URIs. Use exactly the same names and the SP
needs no attribute-mapping changes.

**Client scopes** tab → `saml-test-sp-dedicated` → **Add mapper** → *By configuration* → **User Property**, four times:

| Mapper name | Property | SAML Attribute Name | NameFormat |
|---|---|---|---|
| emailaddress | `email` | `http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress` | URI Reference |
| givenname | `firstName` | `http://schemas.xmlsoap.org/ws/2005/05/identity/claims/givenname` | URI Reference |
| surname | `lastName` | `http://schemas.xmlsoap.org/ws/2005/05/identity/claims/surname` | URI Reference |
| name | `username` | `http://schemas.xmlsoap.org/ws/2005/05/identity/claims/name` | URI Reference |

And one **Group list** mapper: name `groups`, Group attribute name
`http://schemas.microsoft.com/ws/2008/06/identity/claims/groups`, NameFormat URI Reference,
Single Group Attribute **Off** (one `AttributeValue` per group), Full group path **Off**.

## Remove the role list

By default every SAML client gets the client scope `role_list`, which adds a `Role` attribute with all
Keycloak roles of the user (`default-roles-...`, `offline_access`, `uma_authorization`, `manage-account`, ...).
Entra sends nothing like that, and some SPs choke on unknown attributes.

**Client scopes** tab → `role_list` → **Remove**. ([problem 4](10-problems-and-solutions.md#4-saml-assertion-contains-a-long-role-list))

## What the SP receives

Bob's assertion (lab, decoded):

```
NameID (emailAddress): bob@example.org
Assertion signed: yes (RSA-SHA256)
http://schemas.xmlsoap.org/ws/2005/05/identity/claims/givenname    = Bob
http://schemas.xmlsoap.org/ws/2005/05/identity/claims/surname      = de Vries
http://schemas.xmlsoap.org/ws/2005/05/identity/claims/name         = bob@example.org
http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress = bob@example.org
http://schemas.microsoft.com/ws/2008/06/identity/claims/groups     = GG-Everyone, GG-Staff
```

Compared with Entra: same names, group **names** instead of object IDs, no `objectidentifier` and
`tenantid` claims (add hardcoded / user-attribute mappers if an SP needs them).

## Metadata and endpoints for the SP

| | Value |
|---|---|
| IdP metadata | `http://LAB_HOST:8180/realms/azure-migration-test/protocol/saml/descriptor` |
| IdP entity ID | `http://LAB_HOST:8180/realms/azure-migration-test` |
| SSO / SLO URL | `http://LAB_HOST:8180/realms/azure-migration-test/protocol/saml` |
| Signing certificate | in the metadata, or Realm settings → Keys → RS256 → Certificate |

Most SPs accept the metadata URL; others need the SSO URL, entity ID and certificate entered by hand
(Entra's "Login URL", "Microsoft Entra Identifier" and "Certificate (Base64)").
