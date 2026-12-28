# Sample Conditional Access policies (see docs/06-conditional-access.md).
#   CA1 MFA always for admins            CA4 sign-in frequency for one app
#   CA2 MFA except from trusted network  CA5 block legacy authentication (all clients)
#   CA3 app only for assigned users      CA6 smart lockout
TRUSTED_NET='X-Forwarded-For: 10\.20\..*'      # "office network" for CA2 (regex on the header line)

role() { # name description group
  $K get roles/$1 -r $R >/dev/null 2>&1 || $K create roles -r $R -s name=$1 -s "description=$2"
  $K add-roles -r $R --gid $(group_id $3) --rolename $1
}
# roles linked to AD groups (Entra: CA policies target groups; Keycloak conditions target roles)
role ca-mfa-admins "CA1: MFA always required" GG-Admins
role app-oidc-test "CA3: assigned to oidc-test-app" GG-HPC-Users

exec_id() { # flow displayName-or-alias -> execution id
  $K get authentication/flows/$1/executions -r $R --fields id,displayName --format csv --noquotes | { grep ",$2\$" || true; } | cut -d, -f1 | head -1; }
setreq() { $K update authentication/flows/$1/executions -r $R -b "{\"id\":\"$(exec_id "$1" "$2")\",\"requirement\":\"$3\"}"; }
addexec() { $K create authentication/flows/$1/executions/execution -r $R -s provider=$2 >/dev/null; setreq "$1" "$3" "$4"; }
addflow() { $K create authentication/flows/$1/executions/flow -r $R -s alias="$2" -s type=basic-flow -s description="$2" >/dev/null; setreq "$1" "$2" "$3"; }
cfg() { $K create authentication/executions/$(exec_id "$1" "$2")/config -r $R -b "$3" >/dev/null; }
newflow() {
  # drop old copy (unbind first), then create
  id=$(flow_id "$1"); [ -n "$id" ] && $K delete authentication/flows/$id -r $R
  $K create authentication/flows -r $R -s alias="$1" -s providerId=basic-flow -s topLevel=true -s builtIn=false -s description="$2" >/dev/null
}
otpcfg() { cat <<J
{"alias":"$1","config":{"forceOtpRole":"ca-mfa-admins","noOtpRequiredForHeaderPattern":"$(printf '%s' "$TRUSTED_NET" | sed 's/\\/\\\\/g')","defaultOtpOutcome":"force"}}
J
}
# Client policies (CA5) also validate admin changes to clients, and in Keycloak 26.8.4 the
# reject-implicit-grant executor crashes (NullPointerException) on partial client updates.
# So: switch the policies off while reconfiguring, and on again at the end (CA5 below).
$K update realms/$R/client-policies/policies -r $R -b '{"policies":[]}'
# keep realm on the built-in browser flow while rebuilding
$K update realms/$R -s browserFlow=browser
cid=$(client_id oidc-test-app)
$K update clients/$cid -r $R -b '{"authenticationFlowBindingOverrides":{"browser":null}}'

# ---- CA1 + CA2: realm browser flow "browser-ca"
newflow browser-ca "Browser login with conditional MFA (CA1 admins always, CA2 outside trusted network)"
addexec browser-ca auth-cookie Cookie ALTERNATIVE
addflow browser-ca browser-ca-forms ALTERNATIVE
addexec browser-ca-forms auth-username-password-form "Username Password Form" REQUIRED
addexec browser-ca-forms auth-conditional-otp-form "Conditional OTP Form" REQUIRED
cfg browser-ca-forms "Conditional OTP Form" "$(otpcfg ca-mfa-browser)"
$K update realms/$R -s browserFlow=browser-ca

# ---- CA3: app assignment for oidc-test-app (client flow override)
newflow app-oidc-test-assignment "oidc-test-app: login as browser-ca, then only users with role app-oidc-test"
addflow app-oidc-test-assignment app-oidc-test-authenticate REQUIRED
addexec app-oidc-test-authenticate auth-cookie Cookie ALTERNATIVE
addflow app-oidc-test-authenticate app-oidc-test-forms ALTERNATIVE
addexec app-oidc-test-forms auth-username-password-form "Username Password Form" REQUIRED
addexec app-oidc-test-forms auth-conditional-otp-form "Conditional OTP Form" REQUIRED
cfg app-oidc-test-forms "Conditional OTP Form" "$(otpcfg ca-mfa-app-oidc-test)"
addflow app-oidc-test-assignment app-oidc-test-not-assigned CONDITIONAL
addexec app-oidc-test-not-assigned conditional-user-role "Condition - user role" REQUIRED
cfg app-oidc-test-not-assigned "Condition - user role" '{"alias":"not-app-oidc-test","config":{"condUserRole":"app-oidc-test","negate":"true"}}'
addexec app-oidc-test-not-assigned deny-access-authenticator "Deny access" REQUIRED
cfg app-oidc-test-not-assigned "Deny access" '{"alias":"deny-not-assigned","config":{"denyErrorMessage":"You are not assigned to this application."}}'
$K update clients/$cid -r $R -b "{\"authenticationFlowBindingOverrides\":{\"browser\":\"$(flow_id app-oidc-test-assignment)\"}}"

# ---- CA4: sign-in frequency for oidc-test-app (client session limits)
$K update clients/$cid -r $R -s 'attributes."client.session.max.lifespan"=3600' -s 'attributes."client.session.idle.timeout"=1800'

# ---- CA5: block legacy authentication for all clients (client policies)
$K update realms/$R/client-policies/profiles -r $R -b '{"profiles":[{"name":"ca-block-legacy","description":"CA5: no ROPC, no implicit, PKCE S256","executors":[
  {"executor":"reject-ropc-grant","configuration":{"auto-configure":"false"}},
  {"executor":"reject-implicit-grant","configuration":{"auto-configure":"false"}},
  {"executor":"pkce-enforcer","configuration":{"auto-configure":"false"}}]}]}'
$K update realms/$R/client-policies/policies -r $R -b '{"policies":[{"name":"ca-block-legacy-all-clients","description":"CA5 for every OIDC client","enabled":true,
  "conditions":[{"condition":"any-client","configuration":{}}],"profiles":["ca-block-legacy"]}]}'

# ---- CA6: smart lockout (brute force detection)
$K update realms/$R -s bruteForceProtected=true -s permanentLockout=false -s failureFactor=5 -s waitIncrementSeconds=60 \
  -s maxFailureWaitSeconds=900 -s maxDeltaTimeSeconds=43200 -s quickLoginCheckMilliSeconds=1000 -s minimumQuickLoginWaitSeconds=60

echo "== browser-ca";               $K get authentication/flows/browser-ca/executions -r $R --fields level,displayName,requirement --format csv --noquotes
echo "== app-oidc-test-assignment"; $K get authentication/flows/app-oidc-test-assignment/executions -r $R --fields level,displayName,requirement --format csv --noquotes
echo "== realm"; $K get realms/$R --fields browserFlow,bruteForceProtected,failureFactor --format csv --noquotes
echo "== oidc-test-app"; $K get clients/$cid -r $R | grep -E '"browser"|client.session'
echo "== client policies"; $K get realms/$R/client-policies/policies -r $R | grep -E '"name"|"enabled"'
