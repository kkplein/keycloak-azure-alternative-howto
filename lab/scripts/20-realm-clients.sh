# Realm + the two sample applications. Needs LAB_HOST, OIDC_APP_PORT, SAML_APP_PORT, OIDC_CLIENT_SECRET.

$K get realms/$R >/dev/null 2>&1 || $K create realms -r master -s realm=$R -s enabled=true -s "displayName=Azure alternative lab"

# ---------------------------------------------------------------- OIDC web app
OIDC_URL="http://${APP_HOST}:${OIDC_APP_PORT}"
cid=$(client_id oidc-test-app)
[ -z "$cid" ] && cid=$($K create clients -r $R -i \
  -s clientId=oidc-test-app -s "name=OIDC test app" -s protocol=openid-connect \
  -s publicClient=false -s standardFlowEnabled=true -s implicitFlowEnabled=false -s directAccessGrantsEnabled=false \
  -s "redirectUris=[\"$OIDC_URL/*\"]" -s "webOrigins=[\"$OIDC_URL\"]" \
  -s 'attributes."pkce.code.challenge.method"=S256')
$K update clients/$cid -r $R -s "secret=$OIDC_CLIENT_SECRET"
# groups claim, like Entra's "groups" (names instead of object IDs)
has_mapper clients/$cid groups || $K create clients/$cid/protocol-mappers/models -r $R \
  -s name=groups -s protocol=openid-connect -s protocolMapper=oidc-group-membership-mapper \
  -s 'config."claim.name"=groups' -s 'config."full.path"=false' \
  -s 'config."id.token.claim"=true' -s 'config."access.token.claim"=true' -s 'config."userinfo.token.claim"=true' >/dev/null

# ---------------------------------------------------------------- SAML app
SAML_URL="http://${APP_HOST}:${SAML_APP_PORT}"
sid=$(client_id saml-test-sp)
[ -z "$sid" ] && sid=$($K create clients -r $R -i \
  -s clientId=saml-test-sp -s "name=SAML test SP" -s protocol=saml -s frontchannelLogout=true \
  -s "redirectUris=[\"$SAML_URL/*\"]" \
  -s "attributes.\"saml_assertion_consumer_url_post\"=$SAML_URL/saml/acs" \
  -s 'attributes."saml_name_id_format"=email' -s 'attributes."saml_force_name_id_format"=true' \
  -s 'attributes."saml.client.signature"=false' -s 'attributes."saml.server.signature"=true' \
  -s 'attributes."saml.assertion.signature"=true' -s 'attributes."saml.signature.algorithm"=RSA_SHA256')

# Attribute names as Entra ID sends them, so an SP configured for Azure needs no attribute changes
C=http://schemas.xmlsoap.org/ws/2005/05/identity/claims
saml_prop() { # name userProperty samlAttributeName
  has_mapper clients/$sid "$1" || $K create clients/$sid/protocol-mappers/models -r $R \
    -s "name=$1" -s protocol=saml -s protocolMapper=saml-user-property-mapper \
    -s "config.\"user.attribute\"=$2" -s "config.\"attribute.name\"=$3" -s 'config."attribute.nameformat"=URI Reference' >/dev/null
}
saml_prop emailaddress email     $C/emailaddress
saml_prop givenname    firstName $C/givenname
saml_prop surname      lastName  $C/surname
saml_prop name         username  $C/name
has_mapper clients/$sid groups || $K create clients/$sid/protocol-mappers/models -r $R \
  -s name=groups -s protocol=saml -s protocolMapper=saml-group-membership-mapper \
  -s 'config."attribute.name"=http://schemas.microsoft.com/ws/2008/06/identity/claims/groups' \
  -s 'config."full.path"=false' -s 'config.single=false' -s 'config."attribute.nameformat"=URI Reference' >/dev/null
# Keycloak adds a "Role" list by default; Entra does not send one
rl=$($K get clients/$sid/default-client-scopes -r $R --fields id,name --format csv --noquotes | grep ',role_list$' | cut -d, -f1 || true)
[ -n "$rl" ] && $K delete clients/$sid/default-client-scopes/$rl -r $R

echo "realm $R with clients: $($K get clients -r $R --fields clientId --format csv --noquotes | grep -E 'test' | tr '\n' ' ')"
