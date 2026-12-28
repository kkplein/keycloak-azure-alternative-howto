# Keycloak as an alternative to Azure (Entra ID) federation

A hands-on howto: replace Entra ID as the identity provider for your web applications with
[Keycloak](https://www.keycloak.org), while users and groups stay in your on-premises Active Directory.

Everything here was built and tested in a small Docker lab: Keycloak, a Samba AD domain controller
standing in for "your AD", an OIDC test application and a SAML test application. The documentation
explains every step (admin console and command line), why it is needed, and the problems that came up
along the way and how they were solved.

> Lab only: Keycloak runs in development mode over plain http with test users and passwords.
> [Chapter 9](docs/09-production.md) covers what changes for a real deployment.

## The starting point and the goal

```
Today                                         Goal
-----                                         ----
 AD  --(Entra Connect)-->  Entra ID            AD  --(LDAPS)-->  Keycloak
                             |  OIDC / SAML                        |  OIDC / SAML
                           apps                                  apps
 MFA, Conditional Access in Entra             MFA, "Conditional Access" in Keycloak
```

Users keep their AD account, UPN and password. Applications get the same kind of tokens and
SAML assertions, from a different issuer.

## Chapters

| # | Chapter | What you learn |
|---|---|---|
| 1 | [Concepts: Entra ID vs Keycloak](docs/01-concepts.md) | Tenant, app registration, enterprise app, Entra Connect, CA, MFA: what each one is called in Keycloak |
| 2 | [The lab](docs/02-lab.md) | The Docker setup, the test applications, starting it step by step |
| 3 | [Active Directory as user source](docs/03-active-directory.md) | LDAP user federation: users, nested groups, disabled accounts, passwords |
| 4 | [An OIDC application](docs/04-oidc-app.md) | Confidential client, PKCE, groups claim, comparing with Entra tokens |
| 5 | [A SAML application](docs/05-saml-app.md) | SAML client, NameID, signing, Entra-compatible attribute names |
| 6 | [Conditional Access](docs/06-conditional-access.md) | Six sample policies: MFA for admins, trusted network, app assignment, sign-in frequency, legacy auth, lockout |
| 7 | [Testing](docs/07-testing.md) | Logging in by hand, reading tokens and assertions, the automated test script |
| 8 | [Migrating applications and effort](docs/08-migration.md) | Per-app checklist, what is easy and what is not, a phased plan |
| 9 | [Towards production](docs/09-production.md) | Database, HTTPS, reverse proxy, real AD, HA, backups, upgrades |
| 10 | [Problems and solutions](docs/10-problems-and-solutions.md) | Every issue hit while building this, with cause and fix |

## Repository layout

```
docs/                      the howto
lab/compose.yaml           Keycloak, Samba AD, oauth2-proxy + whoami (OIDC app), saml-test-sp (SAML app)
lab/init-env.sh            writes lab/.env with random secrets
lab/scripts/               the configuration steps as kcadm / samba-tool scripts (reference for chapters 3-6)
lab/ca_test.py             end-to-end login tests (stdlib Python)
lab/realm/                 export of the finished realm (secrets masked)
```

The scripts are there so you can see exactly what was configured and reproduce it; the chapters walk
through the same steps one by one, including how to do them in the admin console.

## Tested with

| Component | Version |
|---|---|
| Keycloak | 26.8.4 (`quay.io/keycloak/keycloak`) |
| Samba AD DC | 4.25.4 (`diegogslomp/samba-ad-dc`) |
| oauth2-proxy | 7.15.6 |
| saml-test-sp | 1.4 (`ghcr.io/beryju/saml-test-sp`) |
| traefik/whoami | 1.12.0 |

Built and tested in December 2026. The lab was set up twice from scratch with the scripts in this repository;
all tests in [chapter 7](docs/07-testing.md) passed.

## License

MIT, see [LICENSE](LICENSE).
