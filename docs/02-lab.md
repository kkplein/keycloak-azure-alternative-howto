# 2. The lab

## What runs

```
                 browser (your PC)
     |                 |                  |
   :8180             :8181              :8182
 Keycloak          oauth2-proxy       saml-test-sp
 (dev mode)        -> whoami          (SAML SP)
     |             (OIDC app)
     | LDAPS 636 (compose network only)
 Samba AD DC  dc1.ad.example.org
```

| Service | Image | Port | Role |
|---|---|---|---|
| `keycloak` | `quay.io/keycloak/keycloak:26.8.4` | 8180 | The identity provider. `start-dev`: built-in H2 database, http allowed |
| `samba-dc` | `diegogslomp/samba-ad-dc:4.25.4` | none | "Your AD": domain `AD.EXAMPLE.ORG`, UPN suffix `example.org` |
| `oidc-app` | `quay.io/oauth2-proxy/oauth2-proxy:v7.15.6` | 8181 | The OIDC "web application" |
| `whoami` | `traefik/whoami:v1.12.0` | (internal) | Shows what the OIDC app passes on |
| `saml-app` | `ghcr.io/beryju/saml-test-sp:1.4` | 8182 | The SAML "web application" |

### The OIDC test application: oauth2-proxy + whoami

[oauth2-proxy](https://oauth2-proxy.github.io/oauth2-proxy/) is a reverse proxy that logs users in with OIDC
before passing requests to an upstream application. Here it is the confidential client `oidc-test-app`:
it does the authorization code flow with PKCE, exchanges the code using its client secret, and keeps
a session cookie. The upstream is [whoami](https://github.com/traefik/whoami), which simply prints the HTTP
request it receives. Because oauth2-proxy runs with `--pass-authorization-header`, that request contains
`Authorization: Bearer <ID token>`, and `--set-xauthrequest` adds headers such as `X-Forwarded-Email` and
`X-Forwarded-Groups`. So after logging in at http://LAB_HOST:8181 you see exactly what an application would get.

Decode the ID token (the part between the two dots is base64url JSON), for example:

```bash
echo '<paste token>' | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null; echo
```

Why not a dedicated "OIDC test client" app? The first choice, `beryju/oidc-test-client`, sets its session
cookie with the `Secure` flag, so over plain http the browser never sends it back and every login fails with
*state did not match*. See [problem 1](10-problems-and-solutions.md#1-oidc-test-app-fails-with-state-did-not-match).
oauth2-proxy has `--cookie-secure=false` for exactly this lab situation.

### The SAML test application: saml-test-sp

[saml-test-sp](https://github.com/beryju/saml-test-sp) is a minimal SAML 2.0 service provider. It downloads
the IdP metadata from Keycloak (`SP_METADATA_URL`), sends an AuthnRequest, receives the signed response on
its ACS URL `http://LAB_HOST:8182/saml/acs` and shows the NameID and all attributes as JSON.

### The Samba AD domain controller

Samba 4 implements the AD protocols (LDAP, Kerberos, the AD schema, `userAccountControl`, nested groups,
`memberOf`, `objectGUID`), so Keycloak's "Active Directory" LDAP vendor setting behaves the same as against
Windows AD. It is not published on the host: only Keycloak reaches it, over the compose network, using the
network alias `dc1.ad.example.org` that matches the name in its TLS certificate.

Samba needs a **privileged** container (it sets extended attributes and ACLs on its sysvol). Fine for a lab;
do not do this on a shared host.

## Starting the lab, step by step

Requirements: a Linux host with Docker and the compose plugin, about 2 GB free memory, and a PC with a browser
that can reach the host. Python 3 on the PC for the test script.

### Step 1: environment file

```bash
cd lab
LAB_HOST=192.0.2.10 TRUSTED_PROXY=192.0.2.50/32 DNS_FORWARDER=192.0.2.1 ./init-env.sh
```

- `LAB_HOST`: the IP or name **your browser** uses to reach the Docker host. Keycloak's own URL (`KC_HOSTNAME`)
  and the apps' redirect URLs are built from it, and the apps use the same URL to reach Keycloak, so it must work
  both from the PC and from inside the containers.
- `TRUSTED_PROXY`: the only address allowed to send `X-Forwarded-For` (used for the trusted-network policy in chapter 6).
  In production this is your reverse proxy; in the lab it is the PC you test from.
- Ports can be changed with `KC_PORT`, `OIDC_APP_PORT`, `SAML_APP_PORT`.

`.env` gets random passwords for the Keycloak admin, the OIDC client secret, the oauth2-proxy cookie secret,
the Samba administrator and the LDAP bind account. It is created with mode 600. The Keycloak admin password is
`KC_ADMIN_PASSWORD` in that file (user `admin`).

### Step 2: the domain controller first

```bash
docker compose up -d samba-dc
docker compose exec samba-dc samba-tool domain info 127.0.0.1     # repeat until it answers (about 15 s)
```

On first start the container provisions a new domain `AD.EXAMPLE.ORG`.

### Step 3: fill the directory

```bash
set -a; . ./.env; set +a
docker compose exec -T -e LDAP_BIND_PASS="$LDAP_BIND_PASS" samba-dc bash < scripts/10-ad-populate.sh
docker compose restart samba-dc
```

What the script does is explained in [chapter 3](03-active-directory.md#the-test-directory). The restart
activates `old password allowed period = 0` ([problem 8](10-problems-and-solutions.md#8-old-password-still-works-after-a-password-change)).

### Step 4: give Keycloak the DC's CA certificate

```bash
docker compose exec -T samba-dc cat /usr/local/samba/private/tls/ca.pem > certs/ad-ca.pem
openssl x509 -in certs/ad-ca.pem -noout -subject -enddate
```

Samba generates a self-signed CA and a certificate for `dc1.ad.example.org` on first start. Keycloak must
trust that CA to use LDAPS; `KC_TRUSTSTORE_PATHS` in `compose.yaml` points at this file.

Do this **before** starting Keycloak: if `certs/ad-ca.pem` does not exist, Docker creates a *directory* with that
name for the bind mount, and the truststore is not usable.
Copying only the CA (instead of mounting Samba's private directory) also keeps the DC's keys and database out
of the Keycloak container ([problem 5](10-problems-and-solutions.md#5-keycloak-cannot-read-the-ad-ca-permission-denied)).

### Step 5: Keycloak

```bash
docker compose up -d keycloak
curl -sf http://$LAB_HOST:8180/realms/master >/dev/null && echo up     # repeat until "up" (about 20 s)
```

Admin console: http://LAB_HOST:8180/admin, user `admin`, password `KC_ADMIN_PASSWORD` from `.env`.

### Step 6: configure Keycloak

Do this by hand following chapters [3](03-active-directory.md), [4](04-oidc-app.md), [5](05-saml-app.md) and
[6](06-conditional-access.md) (recommended the first time; note that chapter 4 and 5 create the realm and clients,
so do 4 first), or run the reference scripts. They run **inside** the Keycloak container with `kcadm.sh`, the
admin CLI that ships with Keycloak; `lib-kcadm.sh` logs in and defines small helpers:

```bash
set -a; . ./.env; set +a
run() { cat scripts/lib-kcadm.sh "scripts/$1" | docker compose exec -T \
          -e LAB_HOST="$LAB_HOST" -e OIDC_APP_PORT="$OIDC_APP_PORT" -e SAML_APP_PORT="$SAML_APP_PORT" \
          -e OIDC_CLIENT_SECRET="$OIDC_CLIENT_SECRET" -e LDAP_BIND_PASS="$LDAP_BIND_PASS" keycloak bash; }
run 20-realm-clients.sh        # realm, OIDC client, SAML client     (chapters 4, 5)
run 30-ldap-ad.sh              # AD user federation                  (chapter 3)
run 40-conditional-access.sh   # Conditional Access samples          (chapter 6)
```

All scripts can be run again; they skip what already exists (the CA script rebuilds its flows).

### Step 7: the test applications

```bash
docker compose --profile apps up -d
```

They are in a compose *profile* so they only start after the realm and clients exist (saml-test-sp reads
the realm's SAML metadata at start-up; restart it if you recreate the realm).

Now open http://LAB_HOST:8181 (OIDC) or http://LAB_HOST:8182 (SAML) and log in as `alice@example.org` /
`Test1234!`. Chapter 7 describes what you should see.

## Test users

All passwords: `Test1234!`. Log in with the UPN.

| User | AD groups | Groups in tokens (transitive) | Notes |
|---|---|---|---|
| alice@example.org | GG-Staff, GG-HPC-Users | GG-Everyone, GG-HPC-Users, GG-Staff | assigned to the OIDC app (CA3) |
| bob@example.org | GG-Staff | GG-Everyone, GG-Staff | |
| carol@example.org | GG-Admins | GG-Admins, GG-Everyone | admin: always MFA (CA1) |
| dave@example.org | GG-Staff | | disabled in AD |

## Removing the lab

```bash
docker compose --profile apps down -v     # -v also removes the Keycloak and Samba volumes
```
