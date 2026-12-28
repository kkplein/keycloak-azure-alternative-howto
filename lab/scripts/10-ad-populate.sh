# Runs INSIDE the samba-dc container (see ../setup.sh). Needs LDAP_BIND_PASS.
# Builds a small AD that looks like a typical company directory:
#   OU=Corp
#     OU=Users    alice, bob, carol, dave (disabled)  - UPN = mail = <name>@example.org
#     OU=Groups   GG-Staff, GG-HPC-Users, GG-Admins, GG-Everyone (nests GG-Staff + GG-Admins)
#     OU=Service  svc-keycloak (read-only LDAP bind account)
set -euo pipefail
B="DC=ad,DC=example,DC=org"
SAM=/usr/local/samba/private/sam.ldb
ST=samba-tool
PW='Test1234!'          # lab users only

for ou in "OU=Corp" "OU=Users,OU=Corp" "OU=Groups,OU=Corp" "OU=Service,OU=Corp"; do
  $ST ou list | grep -qx "$ou" || $ST ou create "$ou,$B" >/dev/null
done

# Extra UPN suffix, so users log in as name@example.org (as they do in Entra ID)
if ! ldbsearch -H $SAM -b "CN=Partitions,CN=Configuration,$B" -s base uPNSuffixes | grep -q "uPNSuffixes: example.org"; then
  printf "dn: CN=Partitions,CN=Configuration,%s\nchangetype: modify\nadd: uPNSuffixes\nuPNSuffixes: example.org\n" "$B" | ldbmodify -H $SAM >/dev/null
fi

mkuser() { # sAMAccountName givenName sn
  $ST user show "$1" >/dev/null 2>&1 || $ST user create "$1" "$PW" --given-name="$2" --surname="$3" \
     --mail-address="$1@example.org" --userou="OU=Users,OU=Corp" --use-username-as-cn >/dev/null
  printf "dn: CN=%s,OU=Users,OU=Corp,%s\nchangetype: modify\nreplace: userPrincipalName\nuserPrincipalName: %s@example.org\n" "$1" "$B" "$1" | ldbmodify -H $SAM >/dev/null
}
mkuser alice Alice Jansen
mkuser bob Bob "de Vries"
mkuser carol Carol Smit
mkuser dave Dave Bakker
$ST user disable dave >/dev/null

for g in GG-Staff GG-HPC-Users GG-Admins GG-Everyone; do
  $ST group show "$g" >/dev/null 2>&1 || $ST group add "$g" --groupou="OU=Groups,OU=Corp" >/dev/null
done
$ST group addmembers GG-Staff alice,bob,dave       >/dev/null 2>&1 || true
$ST group addmembers GG-HPC-Users alice            >/dev/null 2>&1 || true
$ST group addmembers GG-Admins carol               >/dev/null 2>&1 || true
$ST group addmembers GG-Everyone GG-Staff,GG-Admins >/dev/null 2>&1 || true   # nested groups

# Read-only bind account for Keycloak (any domain user can read the directory)
$ST user show svc-keycloak >/dev/null 2>&1 || $ST user create svc-keycloak "$LDAP_BIND_PASS" \
   --userou="OU=Service,OU=Corp" --use-username-as-cn --description="Keycloak LDAP bind (read only)" >/dev/null
$ST user setexpiry svc-keycloak --noexpiry >/dev/null

# Samba accepts the previous password for 60 minutes after a change ("old password allowed period").
# Set to 0 so a password change takes effect immediately in the lab (active after a samba-dc restart).
grep -q "old password allowed period" /usr/local/samba/etc/smb.conf || \
  sed -i '/^\[global\]/a\	old password allowed period = 0' /usr/local/samba/etc/smb.conf

echo "AD populated:"
for u in alice bob carol dave svc-keycloak; do
  uac=$($ST user show "$u" --attributes=userPrincipalName,userAccountControl)
  echo "  $(echo "$uac" | sed -n 's/^userPrincipalName: //p')  $(echo "$uac" | grep -q 'userAccountControl: 514' && echo '(disabled)')  groups: $($ST user getgroups "$u" 2>/dev/null | grep -v 'Domain Users' | tr '\n' ' ')"
done
