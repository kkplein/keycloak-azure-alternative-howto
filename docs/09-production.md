# 9. Towards production

The lab cuts corners on purpose. This chapter lists what to change; it was not tested in the lab.

## Keycloak itself

| Lab | Production |
|---|---|
| `start-dev`, built-in H2 database | `start` (optimized build), **PostgreSQL** (`KC_DB=postgres`, `KC_DB_URL`, `KC_DB_USERNAME`, `KC_DB_PASSWORD`) |
| http | **https** end to end, or TLS at the reverse proxy with `KC_PROXY_HEADERS` and a trusted proxy |
| `KC_HOSTNAME=http://ip:port` | `KC_HOSTNAME=https://login.example.org`; optionally `KC_HOSTNAME_ADMIN=https://kc-admin.internal...` so the admin console is not reachable from the internet |
| one container | two or more nodes behind a load balancer, same database; nodes share caches (Keycloak 26 default: JDBC-PING discovery through the database) |
| bootstrap admin from env | create a named admin, delete the temporary bootstrap admin; MFA for admins in the **master** realm too |

Health and metrics: `KC_HEALTH_ENABLED=true`, `KC_METRICS_ENABLED=true`, served on the management port 9000
(`/health/ready`, `/metrics`). Do not expose port 9000 publicly.

## Reverse proxy

- Pass `X-Forwarded-For`, `-Proto`, `-Host`, `-Port`, and **overwrite** `X-Forwarded-For` with the client
  address (not append): the trusted-network policy (CA2) depends on it.
- `KC_PROXY_TRUSTED_ADDRESSES` = the proxy's address(es) only.
- Expose only `/realms/`, `/resources/` and (if needed) `/js/` to the internet; keep `/admin/` internal.

## Active Directory

- LDAPS to **at least two DCs** (space-separated URLs in *Connection URL*).
- Your AD CS root/intermediate CA in `KC_TRUSTSTORE_PATHS`; watch the DC certificate renewals.
- Dedicated bind account: least privilege, long random password, documented rotation.
- Align lockout: Keycloak's brute-force threshold lower than AD's lockout threshold.
- Firewall: Keycloak nodes → DCs on 636 only.
- Optional: Kerberos/SPNEGO for seamless SSO on domain-joined PCs (SPN `HTTP/login.example.org`, keytab).

## Realm

- **Events**: save user and admin events, set expiration; ship the logs to your SIEM.
- **SMTP** (Realm settings → Email): needed for e-mails such as OTP reset notifications.
- **Themes / login page**: your logo and texts (users notice the change from the Microsoft page).
- **Token lifetimes and sessions** (Realm settings → Sessions, Tokens): SSO session idle/max, remember-me.
- **Keys**: RS256 is the default; plan key rotation (add a new key, keep the old one active for verification).

## Backups and change management

- Back up the **database** (all config, users cache, OTP credentials, sessions are in it).
- A realm **partial export** (`lab/realm/` is one) is a readable record of the configuration but **not** a
  backup: secrets are masked (`**********`) and users and credentials are not included. A full export
  (`kc.sh export`) needs a stopped node.
- Keep the configuration as code: `kcadm.sh` scripts like the ones in `lab/scripts/`, or a tool such as
  keycloak-config-cli or the Terraform provider, and apply changes in a test realm first.

## Upgrades

Keycloak releases often (a major version roughly every few months). Read the upgrade notes, test with a copy of
the production database, upgrade nodes one by one. Pin image versions (`26.8.4`, not `latest`), as the lab does.
