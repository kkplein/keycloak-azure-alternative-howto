"""End-to-end tests for the lab: logs in like a browser (stdlib only, no Selenium).

    LAB_HOST=192.0.2.10 python3 ca_test.py [basic|ca|lockout|all]

Covers OIDC and SAML logins with AD users, OTP enrolment and OTP login (TOTP computed
from the enrolment secret), the Conditional Access samples and the brute-force lockout.
The trusted-network tests send X-Forwarded-For: 10.20.1.5, so run this from the address
configured as TRUSTED_PROXY. After the lockout test, unlock bob in the admin console
(Users > bob > "Brute force: locked" toggle) or via the attack-detection API.
"""
import base64, hashlib, hmac, html, http.cookiejar, json, re, struct, sys, time, urllib.parse, urllib.request

import os
HOST = os.environ["LAB_HOST"]          # the Docker host, as in lab/.env
KC = "http://%s:%s/realms/azure-migration-test" % (HOST, os.environ.get("KC_PORT", "8180"))
OIDC_APP = "http://%s:%s/" % (HOST, os.environ.get("OIDC_APP_PORT", "8181"))
SAML_APP = "http://%s:%s/" % (HOST, os.environ.get("SAML_APP_PORT", "8182"))
PW = "Test1234!"
TRUSTED = {"X-Forwarded-For": "10.20.1.5"}
OTP_SECRETS = {}


def totp(b32, t=None):
    key = base64.b32decode(b32 + "=" * (-len(b32) % 8))
    c = int((t or time.time()) // 30)
    h = hmac.new(key, struct.pack(">Q", c), hashlib.sha1).digest()
    o = h[-1] & 15
    return "%06d" % ((struct.unpack(">I", h[o:o + 4])[0] & 0x7FFFFFFF) % 1000000)


class Browser:
    def __init__(self, headers=None):
        self.jar = http.cookiejar.CookieJar()
        self.op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar))
        self.headers = headers or {}

    def req(self, url, data=None):
        body = urllib.parse.urlencode(data).encode() if data is not None else None
        r = urllib.request.Request(url, data=body, headers=self.headers)
        try:
            resp = self.op.open(r, timeout=20)
            return resp.geturl(), resp.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            return e.geturl(), e.read().decode("utf-8", "replace")


def form_action(page):
    m = re.search(r'<form[^>]*action="([^"]+)"', page)
    return html.unescape(m.group(1)) if m else None


def hidden(page, name):
    m = re.search(r'name="%s"[^>]*value="([^"]*)"' % name, page) or re.search(r'value="([^"]*)"[^>]*name="%s"' % name, page)
    return html.unescape(m.group(1)) if m else None


def page_state(page):
    if 'id="kc-totp-secret-key"' in page or 'name="totpSecret"' in page:
        return "configure-otp"
    if 'name="otp"' in page:
        return "otp"
    if 'name="password"' in page:
        return "password"
    if "SAMLResponse" in page:
        return "saml-post"
    if "Authorization: Bearer" in page:
        return "oidc-app"
    return "other"


def error_text(page):
    for pat in (r'id="input-error[^"]*"[^>]*>\s*([^<]+)', r'class="[^"]*kc-feedback-text[^"]*"[^>]*>\s*([^<]+)',
                r'class="instruction"[^>]*>\s*([^<]+)', r'<p[^>]*id="kc-error-message"[^>]*>\s*<p[^>]*>\s*([^<]+)',
                r'pf-v5-c-alert__title[^>]*>\s*([^<]+)'):
        m = re.search(pat, page)
        if m and m.group(1).strip():
            return html.unescape(m.group(1).strip())
    return None


def login(app, user, headers=None, password=PW):
    """Returns (outcome, steps, page)."""
    b = Browser(headers)
    steps = []
    url, page = b.req(app)
    for _ in range(6):
        st = page_state(page)
        steps.append(st)
        if st == "password":
            if "password" in steps[:-1]:      # login form shown again: the password was refused
                return "refused: %s" % (error_text(page) or "?"), steps, page
            url, page = b.req(form_action(page), {"username": user, "password": password, "credentialId": ""})
        elif st == "configure-otp":
            raw = hidden(page, "totpSecret")              # the QR page carries the raw secret;
            secret = base64.b32encode(raw.encode()).decode().rstrip("=")  # the app key is its base32 form
            OTP_SECRETS[user] = secret
            url, page = b.req(form_action(page), {"totp": totp(secret), "totpSecret": hidden(page, "totpSecret"),
                                                  "mode": hidden(page, "mode") or "", "userLabel": "test-phone"})
        elif st == "otp":
            secret = OTP_SECRETS.get(user)
            if not secret:
                return "otp-required-no-secret", steps, page
            # avoid reusing a code from the same 30 s window (Keycloak refuses a replayed code)
            time.sleep(31 - (time.time() % 30))
            url, page = b.req(form_action(page), {"otp": totp(secret)})
        elif st == "saml-post":
            resp, rs = hidden(page, "SAMLResponse"), hidden(page, "RelayState")
            x = base64.b64decode(resp).decode()
            nameid = re.findall(r"<saml:NameID[^>]*>([^<]+)<", x)
            return "SAML ok, NameID=%s" % nameid, steps, page
        elif st == "oidc-app":
            tok = re.search(r"Authorization: Bearer (\S+)", page).group(1)
            p = tok.split(".")[1]
            d = json.loads(base64.urlsafe_b64decode(p + "=" * (-len(p) % 4)))
            return "OIDC ok, user=%s groups=%s" % (d.get("preferred_username"), d.get("groups")), steps, page
        else:
            return "refused: %s" % (error_text(page) or "?"), steps, page
    return "loop", steps, page


def show(title, res):
    print("%-58s %s   [%s]" % (title, res[0], " > ".join(res[1])))
    sys.stdout.flush()


if __name__ == "__main__":
    which = sys.argv[1] if len(sys.argv) > 1 else "all"
    if which in ("all", "basic"):
        show("AD alice, OIDC app (groups from AD, nested)", login(OIDC_APP, "alice@example.org", TRUSTED))
        show("AD bob, SAML app (NameID email, Entra attributes)", login(SAML_APP, "bob@example.org", TRUSTED))
        show("AD dave (disabled in AD), SAML app", login(SAML_APP, "dave@example.org", TRUSTED))
        show("AD alice, wrong password", login(SAML_APP, "alice@example.org", TRUSTED, password="Wrong!aA1"))
    if which in ("all", "ca"):
        show("CA2 bob, SAML app, from trusted network", login(SAML_APP, "bob@example.org", TRUSTED))
        show("CA2 bob, SAML app, from outside (OTP enrolment)", login(SAML_APP, "bob@example.org"))
        show("CA2 bob, SAML app, from outside again (OTP)", login(SAML_APP, "bob@example.org"))
        show("CA1 carol (admin), SAML app, trusted network (enrol)", login(SAML_APP, "carol@example.org", TRUSTED))
        show("CA1 carol (admin), SAML app, trusted network again", login(SAML_APP, "carol@example.org", TRUSTED))
        show("CA3 alice (GG-HPC-Users), OIDC app, trusted network", login(OIDC_APP, "alice@example.org", TRUSTED))
        show("CA3 bob (not assigned), OIDC app, trusted network", login(OIDC_APP, "bob@example.org", TRUSTED))
        show("CA3 carol (not assigned), OIDC app, trusted network", login(OIDC_APP, "carol@example.org", TRUSTED))
    if which in ("all", "lockout"):
        for i in range(5):
            show("CA6 bob, wrong password #%d" % (i + 1), login(SAML_APP, "bob@example.org", TRUSTED, password="Wrong%d!aA" % i))
            time.sleep(1.5)
        show("CA6 bob, correct password after 5 failures", login(SAML_APP, "bob@example.org", TRUSTED))
        print("OTP_SECRETS=" + json.dumps(OTP_SECRETS))
