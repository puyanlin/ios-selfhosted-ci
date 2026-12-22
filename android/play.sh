#!/bin/zsh
# Called by android/play/action.yml: build the release bundle(s), sign them with the upload key kept on this Mac and
# upload them to a Google Play testing track. All parameters come in as environment variables.
set -euo pipefail
source ${0:A:h}/env.sh
fail() { echo "::error::$1"; exit 1; }

# --- inputs ---------------------------------------------------------------------------------------------
[[ $PACKAGE =~ '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$' ]] || fail "package must be an application ID such as com.example.app (got '$PACKAGE')"
for t in ${=TASKS}; do [[ $t =~ '^:?[A-Za-z0-9_:.-]+$' && $t != -* ]] || fail "tasks takes Gradle task names only (got '$t')"; done
[[ $TRACK =~ '^[A-Za-z0-9:_-]+$' ]] || fail "Invalid track '$TRACK'"
# Testing tracks only, like TestFlight: a production release is a decision to make in Play Console (Promote release).
[[ ${${TRACK##*:}:l} != production ]] || fail "This workflow uploads to testing tracks only. Promote the build to production in Play Console"
[[ $RELEASE_STATUS == (draft|completed) ]] || fail "status must be draft or completed (got '$RELEASE_STATUS')"
[[ $VERSION_CODE == (date|next|project) || $VERSION_CODE =~ '^[1-9][0-9]{0,9}$' ]] || fail "version-code must be date, next, project or a number (got '$VERSION_CODE')"
[[ $SIGNING == (runner|project) ]] || fail "signing must be runner or project (got '$SIGNING')"

# --- upload key -----------------------------------------------------------------------------------------
# Checked before the build, so a Mac that isn't set up yet says so right away. The password lives in ci.keychain;
# jobs cannot read the login keychain (see docs/security.md). It is only ever handed to jarsigner, never to Gradle,
# so build scripts, plugins and the code under test don't see it.
CI_KC=$HOME/Library/Keychains/ci.keychain-db
SETUP="run scripts/ci-signing-setup.sh android $PACKAGE <upload-keystore> on this Mac (docs/android.md)"
KEYSTORE=''; KEY_ALIAS=''
if [[ $SIGNING == runner ]]; then
  conf=$HOME/.config/ios-selfhosted-ci/android/$PACKAGE.env
  [[ -f $conf ]] || fail "No upload key for $PACKAGE on this Mac: $SETUP"
  source $conf
  [[ -f $KEYSTORE && -n $KEY_ALIAS ]] || fail "The upload key in $conf is gone: $SETUP"
  [[ $KEYSTORE != $HOME/(Desktop|Documents|Downloads)/* ]] || fail "macOS blocks background jobs from reading $KEYSTORE. Move it out of Desktop/Documents/Downloads, then $SETUP"
  [[ -f $CI_KC && -f $HOME/.appstoreconnect/ci-keychain.pass ]] || fail "No ci.keychain on this Mac: run scripts/ci-signing-setup.sh keychain"
  security unlock-keychain -p "$(<$HOME/.appstoreconnect/ci-keychain.pass)" $CI_KC
  security find-generic-password -s ios-selfhosted-ci-android-upload -a $PACKAGE $CI_KC >/dev/null 2>&1 || fail "No password for $PACKAGE in ci.keychain: $SETUP"
fi

# --- version code ---------------------------------------------------------------------------------------
# Play refuses a version code it has seen before. When uploading, ask Play for the highest one (through a temporary
# edit that is deleted right away) — which also proves the credentials work before the long build.
export GPLAY_NO_UPDATE=1
json() { python3 -I -c "import json,sys; d=json.load(sys.stdin); print($1)" 2>/dev/null; }   # gplay prints its own errors
last=0
if [[ $UPLOAD == true ]]; then
  command -v gplay >/dev/null || fail "gplay is not installed on this Mac: brew install tamtom/tap/gplay, then gplay auth setup (docs/android.md)"
  edit=$(gplay edits create --package $PACKAGE | json 'd["id"]') \
    || fail "Google Play refused access to $PACKAGE. Give gplay's service account access to this app in Play Console › Users and permissions (docs/android.md)"
  rc=0; last=$(gplay bundles list --package $PACKAGE --edit $edit | json 'max([int(b["versionCode"]) for b in d.get("bundles") or []] or [0])') || rc=$?
  gplay edits delete --package $PACKAGE --edit $edit --confirm >/dev/null || true
  (( rc == 0 )) || fail "Could not read the uploaded version codes of $PACKAGE from Google Play"
  echo "Highest version code on Google Play: $last"
fi
code=''
case $VERSION_CODE in
  date)     # today's YYMMDD01, counting up when today's is taken: the same scheme as the iOS build number
    today=$(date +%y%m%d); code=$(( today * 100 + 1 ))
    (( last >= code )) && code=$(( last + 1 ))
    (( code / 100 == today )) || fail "Google Play already has version code $last, which is later than today's ${today}xx: use version-code next" ;;
  next)     (( last > 0 )) && code=$(( last + 1 )) || true ;;   # dry run: the project's own default
  project)  ;;                                                   # the Gradle project decides (e.g. a commit count)
  *)        code=$VERSION_CODE
            (( code > last )) || fail "Version code $code is not higher than $last, already on Google Play" ;;
esac
(( ${code:-0} <= 2100000000 )) || fail "Version code $code is over Google Play's limit (2100000000)"

# --- build ----------------------------------------------------------------------------------------------
args=(${=TASKS}); [[ -n $code ]] && args+=(-PversionCode=$code)
step "Gradle ${args[*]}"
rc=0; gradle $args || rc=$?
endstep
(( rc == 0 )) || { failed_tests; fail "Gradle failed (exit $rc): ${args[*]}"; }

setopt extended_glob
aabs=()
for pattern in ${=BUNDLES}; do aabs+=(${~pattern}(N.)); done
aabs=(${(u)aabs})
(( ${#aabs} )) || fail "No bundle matches '$BUNDLES' after the build; set the bundles input"

# --- sign and verify ------------------------------------------------------------------------------------
mkdir -p $WORK/out
signed=()
for aab in $aabs; do
  out=$WORK/out/${aab:t}
  [[ ! -e $out ]] || fail "Two bundles are called ${aab:t}"
  cp $aab $out
  has_signature=$(python3 -I -c 'import re,sys,zipfile; print(any(re.fullmatch(r"META-INF/[^/]+\.(RSA|EC|DSA)", n) for n in zipfile.ZipFile(sys.argv[1]).namelist()))' $out)
  if [[ $SIGNING == runner ]]; then
    [[ $has_signature == False ]] || fail "${aab:t} is already signed by the Gradle project: use signing: project"
    # jarsigner reads the password from its own environment (":env"), so it is on no command line and in no log.
    # Time-boxed and without stdin: nobody is there to answer a prompt.
    rc=0
    UPLOAD_KEY_PASS="$(security find-generic-password -s ios-selfhosted-ci-android-upload -a $PACKAGE -w $CI_KC)" \
      perl -e 'alarm 300; exec @ARGV' $JAVA_HOME/bin/jarsigner -J-Duser.language=en -keystore $KEYSTORE \
      -storepass:env UPLOAD_KEY_PASS -keypass:env UPLOAD_KEY_PASS $out $KEY_ALIAS </dev/null > $WORK/jarsigner.log 2>&1 || rc=$?
    (( rc == 142 )) && fail "Signing ${aab:t} did not finish within 5 minutes. Usually macOS is asking for permission to read $KEYSTORE: $SETUP"
    (( rc == 0 )) || { tail -5 $WORK/jarsigner.log; fail "Signing ${aab:t} failed"; }
  else
    [[ $has_signature == True ]] || fail "${aab:t} is not signed: the Gradle project has no signing config here. Use signing: runner"
  fi
  $JAVA_HOME/bin/jarsigner -J-Duser.language=en -verify $out > $WORK/verify.log 2>&1 || true
  grep -q '^jar verified' $WORK/verify.log || { tail -5 $WORK/verify.log; fail "The signature of ${aab:t} does not verify"; }
  cert=$($JAVA_HOME/bin/keytool -printcert -jarfile $out 2>/dev/null | grep -m1 -oE 'SHA256: [0-9A-F:]+' || true)
  echo "Signed: ${aab:t} ($(( $(wc -c < $out) / 1024 / 1024 )) MB), upload certificate ${cert:-unknown}"
  signed+=($out)
done
echo "bundle-dir=$WORK/out" >> $GITHUB_OUTPUT

names="${(j:, :)${signed[@]:t}}"
label="$PACKAGE${code:+ ($code)}, $(git rev-parse --short HEAD)"
if [[ $UPLOAD != true ]]; then
  echo "### ✅ Built and signed, not uploaded: $label" >> $GITHUB_STEP_SUMMARY
  echo "$names — download the signed bundle from this run's artifacts" >> $GITHUB_STEP_SUMMARY
  exit 0
fi

# --- upload ---------------------------------------------------------------------------------------------
# Everything happens in one edit; nothing is visible on Google Play until the commit at the end.
step "Upload to Google Play ($TRACK, $RELEASE_STATUS)"
edit=$(gplay edits create --package $PACKAGE | json 'd["id"]') || fail "Could not start an edit for $PACKAGE"
abandon() { gplay edits delete --package $PACKAGE --edit $edit --confirm >/dev/null 2>&1 || true; fail "$1"; }
codes=()
for aab in $signed; do
  c=$(gplay bundles upload --package $PACKAGE --edit $edit --file $aab | json 'd["versionCode"]') || abandon "Google Play refused ${aab:t} (see the message above)"
  echo "${aab:t}: version code $c"; codes+=($c)
done
CODES="${codes[*]}" python3 -I > $WORK/releases.json <<'PY'
import json, os
release = {"status": os.environ["RELEASE_STATUS"], "versionCodes": os.environ["CODES"].split()}
notes = os.environ.get("RELEASE_NOTES", "").strip()
if notes:
    if notes.startswith("["):
        release["releaseNotes"] = json.loads(notes)
    else:
        release["releaseNotes"] = [{"language": os.environ.get("RELEASE_NOTES_LANGUAGE") or "en-US", "text": notes}]
print(json.dumps([release], ensure_ascii=False))
PY
gplay tracks update --package $PACKAGE --edit $edit --track $TRACK --releases @$WORK/releases.json >/dev/null || abandon "Could not set the $TRACK track"
gplay edits commit --package $PACKAGE --edit $edit >/dev/null || abandon "Google Play did not accept the release (see the message above)"
endstep
echo "### ✅ $PACKAGE → Google Play $TRACK ($RELEASE_STATUS), version code ${codes[*]}, $(git rev-parse --short HEAD)" >> $GITHUB_STEP_SUMMARY
[[ $RELEASE_STATUS == draft ]] && echo "It is a draft: review and roll it out in Play Console." >> $GITHUB_STEP_SUMMARY
exit 0
