# Helpers for the kcadm scripts. Prepended to each script by ../setup.sh; runs INSIDE the keycloak container.
set -euo pipefail
K=/opt/keycloak/bin/kcadm.sh
R=azure-migration-test
APP_HOST=${LAB_HOST}
$K config credentials --server http://localhost:8080 --realm master --user admin --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1

client_id()  { $K get clients -r $R -q clientId="$1" --fields id --format csv --noquotes; }
group_id()   { $K get groups -r $R -q search="$1" -q exact=true --fields id --format csv --noquotes | head -1; }
user_id()    { $K get users -r $R -q username="$1" -q exact=true --fields id --format csv --noquotes; }
# NB: with "set -o pipefail" a grep without a match fails the whole script, hence the "|| true"
flow_id()    { $K get authentication/flows -r $R --fields id,alias --format csv --noquotes | { grep ",$1\$" || true; } | cut -d, -f1; }
component()  { $K get components -r $R -q name="$1" --fields id --format csv --noquotes | head -1; }
# mapper name lookup: print names one per line and match the whole line
has_mapper() { $K get "$1/protocol-mappers/models" -r $R --fields name --format csv --noquotes | grep -qx "$2"; }
