# AD user federation: what Entra Connect does for Azure. Needs LDAP_BIND_PASS.
# Change the values in this block for a real AD.
LDAP_URL="ldaps://dc1.ad.example.org:636"            # real AD: several DCs, space separated
BASE="DC=ad,DC=example,DC=org"
BIND_DN="CN=svc-keycloak,OU=Service,OU=Corp,$BASE"
USERS_DN="OU=Users,OU=Corp,$BASE"
GROUPS_DN="OU=Groups,OU=Corp,$BASE"

RID=$($K get realms/$R --fields id --format csv --noquotes)
LID=$(component corp-ad)
if [ -z "$LID" ]; then
  LID=$($K create components -r $R -i -s name=corp-ad -s providerId=ldap -s providerType=org.keycloak.storage.UserStorageProvider -s parentId=$RID \
    -s 'config.enabled=["true"]' -s 'config.priority=["0"]' \
    -s 'config.vendor=["ad"]' -s 'config.editMode=["READ_ONLY"]' \
    -s "config.connectionUrl=[\"$LDAP_URL\"]" -s 'config.useTruststoreSpi=["always"]' -s 'config.connectionPooling=["true"]' \
    -s 'config.authType=["simple"]' -s "config.bindDn=[\"$BIND_DN\"]" -s "config.bindCredential=[\"$LDAP_BIND_PASS\"]" \
    -s "config.usersDn=[\"$USERS_DN\"]" -s 'config.searchScope=["2"]' -s 'config.pagination=["true"]' \
    -s 'config.usernameLDAPAttribute=["userPrincipalName"]' -s 'config.rdnLDAPAttribute=["cn"]' -s 'config.uuidLDAPAttribute=["objectGUID"]' \
    -s 'config.userObjectClasses=["person, organizationalPerson, user"]' \
    -s 'config.importEnabled=["true"]' -s 'config.syncRegistrations=["false"]' -s 'config.trustEmail=["true"]' \
    -s 'config.fullSyncPeriod=["86400"]' -s 'config.changedSyncPeriod=["3600"]')
fi
mapper_id() { $K get components -r $R -q parent=$LID -q "name=$1" --fields id --format csv --noquotes; }
MAPPER=org.keycloak.storage.ldap.mappers.LDAPStorageMapper

# Keycloak's AD default "full name" mapper splits cn into first/last name; use givenName instead
FN=$(mapper_id "full name"); [ -n "$FN" ] && $K delete components/$FN -r $R
[ -z "$(mapper_id 'first name')" ] && $K create components -r $R -s "name=first name" -s providerId=user-attribute-ldap-mapper -s providerType=$MAPPER -s parentId=$LID \
  -s 'config."ldap.attribute"=["givenName"]' -s 'config."user.model.attribute"=["firstName"]' -s 'config."read.only"=["true"]' \
  -s 'config."always.read.value.from.ldap"=["true"]' -s 'config."is.mandatory.in.ldap"=["false"]' >/dev/null

# objectGUID as user attribute: stable link to the AD object (= Entra onPremisesImmutableId, base64)
[ -z "$(mapper_id objectGUID)" ] && $K create components -r $R -s name=objectGUID -s providerId=user-attribute-ldap-mapper -s providerType=$MAPPER -s parentId=$LID \
  -s 'config."ldap.attribute"=["objectGUID"]' -s 'config."user.model.attribute"=["objectGUID"]' -s 'config."read.only"=["true"]' \
  -s 'config."always.read.value.from.ldap"=["true"]' -s 'config."is.mandatory.in.ldap"=["false"]' -s 'config."is.binary.attribute"=["true"]' >/dev/null

# AD groups: flat, with transitive (nested) membership, like the Entra groups claim
[ -z "$(mapper_id ad-groups)" ] && $K create components -r $R -s name=ad-groups -s providerId=group-ldap-mapper -s providerType=$MAPPER -s parentId=$LID \
  -s "config.\"groups.dn\"=[\"$GROUPS_DN\"]" -s 'config."group.name.ldap.attribute"=["cn"]' -s 'config."group.object.classes"=["group"]' \
  -s 'config."preserve.group.inheritance"=["false"]' -s 'config."ignore.missing.groups"=["false"]' \
  -s 'config."membership.ldap.attribute"=["member"]' -s 'config."membership.attribute.type"=["DN"]' -s 'config."membership.user.ldap.attribute"=["cn"]' \
  -s 'config.mode=["READ_ONLY"]' -s 'config."user.roles.retrieve.strategy"=["LOAD_GROUPS_BY_MEMBER_ATTRIBUTE_RECURSIVELY"]' \
  -s 'config."memberof.ldap.attribute"=["memberOf"]' -s 'config."drop.non.existing.groups.during.sync"=["false"]' >/dev/null

$K create testLDAPConnection -r $R -s action=testConnection -s "connectionUrl=$LDAP_URL" -s useTruststoreSpi=always -s componentId=$LID >/dev/null && echo "LDAPS connection OK"
$K create "user-storage/$LID/mappers/$(mapper_id ad-groups)/sync?direction=fedToKeycloak" -r $R -o | grep status
$K create "user-storage/$LID/sync?action=triggerFullSync" -r $R -o | grep status
for u in alice bob carol dave; do
  id=$(user_id $u@example.org)
  echo "  $u@example.org enabled=$($K get users/$id -r $R --fields enabled --format csv --noquotes) groups: $($K get users/$id/groups -r $R --fields name --format csv --noquotes | tr '\n' ' ')"
done
