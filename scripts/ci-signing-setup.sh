#!/bin/zsh
# Signing for the self-hosted runner: a dedicated ci.keychain (signing identities only) + an App Store Connect API key.
# Runner jobs run in their own security session (SessionCreate=true) and cannot see your unlocked login keychain;
# they only unlock ci.keychain, so they never get the other passwords/tokens in your login keychain.
#
# Usage:
#   ci-signing-setup.sh keychain                          create ci.keychain and copy the signing identities from login (macOS asks for your password)
#   ci-signing-setup.sh asc <AuthKey_XXXX.p8> <Issuer ID> [--team TEAMID]   install an App Store Connect API key (per team if --team)
#   ci-signing-setup.sh status                            show what is set up
# Manual signing (no Admin key — e.g. a company team where you are App Manager):
#   ci-signing-setup.sh p12 <distribution.p12>            import an Apple Distribution identity into ci.keychain (asks for the .p12 password)
#   ci-signing-setup.sh profile <file.mobileprovision>... install App Store provisioning profiles (checked against ci.keychain)
#   ci-signing-setup.sh appleid <apple-id> --team TEAMID  upload with an Apple ID + app-specific password instead of an API key
# Android (Google Play upload key, for play.yml; see docs/android.md):
#   ci-signing-setup.sh android <application-id> <upload.jks> [--alias upload] [--from-login <keychain item>]
#                                                         remember where the keystore is and put its password into ci.keychain
#                                                         (asks for it, or copies it from an item in your login keychain)
set -euo pipefail

DIR=$HOME/.appstoreconnect
KC=$HOME/Library/Keychains/ci.keychain-db
PASSFILE=$DIR/ci-keychain.pass
mkdir -p $DIR/private_keys && chmod 700 $DIR

case ${1:-} in
keychain)
  if [[ ! -f $KC ]]; then
    openssl rand -hex 24 > $PASSFILE && chmod 600 $PASSFILE
    security create-keychain -p "$(cat $PASSFILE)" $KC
    security set-keychain-settings $KC          # no auto-lock
  fi
  pass=$(cat $PASSFILE)
  security unlock-keychain -p "$pass" $KC
  tmp=$(mktemp -d -t ci-identity); p12=$tmp/identity.p12; p12pass=$(openssl rand -hex 16)
  trap 'rm -rf $tmp' EXIT
  # Copy the login keychain's signing identities, if it has any (a dedicated CI user may have none — then
  # import a Distribution identity with the p12 command instead).
  if security find-identity -p codesigning $HOME/Library/Keychains/login.keychain-db | grep -q '"'; then
    security export -k $HOME/Library/Keychains/login.keychain-db -t identities -f pkcs12 -P "$p12pass" -o $p12
    security import $p12 -k $KC -P "$p12pass" -T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/productbuild
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" $KC >/dev/null
  else
    echo "No signing identities in the login keychain — skipped copying (use: $0 p12 <file.p12>)."
  fi
  # Add to the user keychain search list (xcodebuild looks up identities there); login stays first.
  current=(${(f)"$(security list-keychains -d user | tr -d ' "')"})
  (( ${current[(I)$KC]} )) || security list-keychains -d user -s $current $KC
  echo "ci.keychain ready:"; security find-identity -v -p codesigning $KC
  ;;
asc)
  p8=${2:?path to the .p8}; issuer=${3:?Issuer ID}; team=""
  [[ ${4:-} == --team ]] && team=${5:?Team ID}
  id=$(basename $p8 .p8); id=${id#AuthKey_}
  cp $p8 $DIR/private_keys/AuthKey_$id.p8 && chmod 600 $DIR/private_keys/AuthKey_$id.p8
  env=$DIR/ci${team:+-$team}.env
  printf 'ASC_KEY_ID=%s\nASC_ISSUER_ID=%s\n' $id $issuer > $env && chmod 600 $env
  # Register the same key with the asc CLI (App Store Connect tasks), stored in ~/.asc/config.json because
  # runner jobs can't read the login keychain.
  if command -v asc >/dev/null; then
    ASC_TELEMETRY_DISABLED=1 asc auth login --bypass-keychain --name "${team:-default}" \
      --key-id $id --issuer-id $issuer --private-key $DIR/private_keys/AuthKey_$id.p8 >/dev/null && echo "Registered with asc as '${team:-default}'."
  fi
  echo "API key $id installed ($env). Move the downloaded $p8 into your password manager and delete it."
  ;;
p12)
  p12=${2:?path to the .p12}
  [[ -f $KC ]] || { echo "Run '$0 keychain' first"; exit 1; }
  pass=$(cat $PASSFILE); security unlock-keychain -p "$pass" $KC
  read -rs "p12pass?Password of $p12 (hidden): "; echo
  security import $p12 -k $KC -P "$p12pass" -T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/productbuild
  # Without this, codesign stops at a (headless, invisible) permission prompt until the job times out.
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" $KC >/dev/null
  # An identity is only "valid" when its Apple WWDR intermediate is available. Compare the keychain's identities
  # (all vs valid) to see whether any is not valid yet, and add the intermediates if so.
  all=$(security find-identity -p codesigning $KC | grep -c '"' || true)
  valid=$(security find-identity -v -p codesigning $KC | grep -c '"' || true)
  if (( all > valid )); then
    tmp=$(mktemp -d)
    for ca in AppleWWDRCAG3 AppleWWDRCAG4 AppleWWDRCAG5 AppleWWDRCAG6; do
      curl -fsSL -o $tmp/$ca.cer https://www.apple.com/certificateauthority/$ca.cer && security import $tmp/$ca.cer -k $KC >/dev/null 2>&1 || true
    done
    rm -rf $tmp
  fi
  echo "Identities in ci.keychain:"; security find-identity -v -p codesigning $KC
  ;;
profile)
  shift; (( $# )) || { echo "usage: $0 profile <file.mobileprovision>..."; exit 1; }
  python3 ${0:A:h}/profiles.py install "$@"
  ;;
appleid)
  appleid=${2:?Apple ID}; [[ ${3:-} == --team ]] || { echo "usage: $0 appleid <apple-id> --team TEAMID"; exit 1; }; team=${4:?Team ID}
  [[ -f $KC ]] || { echo "Run '$0 keychain' first"; exit 1; }
  echo "Create an app-specific password at https://account.apple.com (Sign-In and Security › App-Specific Passwords)."
  read -rs "apppass?App-specific password for $appleid (hidden): "; echo
  security unlock-keychain -p "$(cat $PASSFILE)" $KC
  security add-generic-password -U -a "$appleid" -s ios-selfhosted-ci-upload -w "$apppass" $KC
  env=$DIR/ci-$team.env; touch $env && chmod 600 $env
  { grep -v '^ASC_APPLE_ID=' $env || true; printf 'ASC_APPLE_ID=%s\n' "$appleid"; } > $env.tmp && mv $env.tmp $env
  echo "Uploads for team $team will use $appleid ($DIR/ci-$team.env). Submitting for review still needs an API key or the website."
  ;;
android)
  usage="usage: $0 android <application-id> <upload.jks> [--alias upload] [--from-login <keychain item>]"
  app=${2:?$usage}; store=${3:?$usage}; shift 3; alias=upload; item=""
  while (( $# )); do
    case $1 in
      --alias) alias=${2:?$usage}; shift 2 ;;
      --from-login) item=${2:?$usage}; shift 2 ;;
      *) echo "$usage"; exit 1 ;;
    esac
  done
  [[ $app =~ '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$' ]] || { echo "Not an application ID: $app"; exit 1; }
  store=${store:A}; [[ -f $store ]] || { echo "No keystore at $store"; exit 1; }
  # Files there need a permission prompt that a runner job can never answer: jarsigner would hang.
  [[ $store != $HOME/(Desktop|Documents|Downloads)/* ]] || { echo "macOS blocks runner jobs from reading files in Desktop, Documents and Downloads. Copy the keystore somewhere else first, e.g. ~/${store:t}"; exit 1; }
  [[ -f $KC ]] || { echo "Run '$0 keychain' first"; exit 1; }
  source ${0:A:h}/../android/jdk.sh
  jdk=$(resolve_jdk) || { echo "No JDK found: install Android Studio in /Applications first"; exit 1; }
  if [[ -n $item ]]; then
    storepass=$(security find-generic-password -s "$item" -w $HOME/Library/Keychains/login.keychain-db) || { echo "No item '$item' in the login keychain"; exit 1; }
  else
    read -rs "storepass?Password of $store (hidden): "; echo
  fi
  # Prove it before storing it: sign a throwaway file with exactly what the job will use.
  tmp=$(mktemp -d); trap 'rm -rf $tmp' EXIT
  print test > $tmp/test.txt; (cd $tmp && zip -q test.jar test.txt)
  UPLOAD_KEY_PASS=$storepass $jdk/bin/jarsigner -keystore $store -storepass:env UPLOAD_KEY_PASS -keypass:env UPLOAD_KEY_PASS \
    $tmp/test.jar $alias > $tmp/log 2>&1 || {
    grep -v '^Picked up' $tmp/log | head -3
    echo "Can't sign with alias '$alias' in $store: wrong password or alias, or the key has a password of its own"
    echo "(give it the keystore's: keytool -keypasswd -keystore $store -alias $alias)"; exit 1; }
  security unlock-keychain -p "$(cat $PASSFILE)" $KC
  security add-generic-password -U -a "$app" -s ios-selfhosted-ci-android-upload -w "$storepass" $KC
  conf=$HOME/.config/ios-selfhosted-ci/android; mkdir -p $conf
  printf 'KEYSTORE=%s\nKEY_ALIAS=%s\n' ${(q)store} ${(q)alias} > $conf/$app.env && chmod 600 $conf/$app.env
  echo "Google Play uploads of $app will be signed with $store ($alias). Keep a backup of the keystore and its password."
  ;;
status)
  [[ -f $KC ]] && { echo "ci.keychain: yes"; security find-identity -v -p codesigning $KC | sed 's/^/  /'; } || echo "ci.keychain: no"
  found=0
  for env in $DIR/ci.env $DIR/ci-*.env(N); do
    [[ -f $env ]] || continue; found=1
    echo "Upload auth ${${env:t:r}#ci}:"; sed 's/^/  /' $env
  done
  (( found )) || echo "App Store Connect API key: no"
  echo "App Store profiles for manual signing:"; python3 ${0:A:h}/profiles.py list | sed 's/^/  /'
  echo "Android upload keys:"
  for env in $HOME/.config/ios-selfhosted-ci/android/*.env(N); do echo "  ${env:t:r}: $(sed -n 's/^KEYSTORE=//p' $env)"; done
  ;;
*) sed -n '6,17p' $0; exit 1 ;;
esac
