#!/bin/zsh
# Tests for android/play.sh and `ci-signing-setup.sh android`, on a Mac with Android Studio. Nothing real is touched:
# a temporary HOME with its own keychain and a throwaway key, a fake Gradle project and a fake gplay that only records
# what it was asked to do.
set -uo pipefail
ROOT=${0:A:h:h}
source $ROOT/android/jdk.sh
JDK=$(resolve_jdk) || { echo "No JDK"; exit 1; }
SDK=$(resolve_android_sdk) || { echo "No Android SDK"; exit 1; }
T=$(mktemp -d); T=${T:A}; H=$T/home; APP=com.example.citest
KEYCHAINS=(${(f)"$(security list-keychains -d user | sed -E 's/^ *"(.*)"$/\1/')"})
cleanup() {
  security delete-keychain $H/Library/Keychains/ci.keychain-db 2>/dev/null
  [[ "$(security list-keychains -d user | sed -E 's/^ *"(.*)"$/\1/')" == "${(F)KEYCHAINS}" ]] || security list-keychains -d user -s $KEYCHAINS
  rm -rf $T
}
trap cleanup EXIT
fails=0
check() { if [[ $2 == ${~3} ]]; then echo "ok    $1"; else echo "FAIL  $1"; echo "      wanted: $3"; echo "$2" | tail -15 | sed 's/^/      /'; (( fails++ )); fi; }

mkdir -p $H/.appstoreconnect $H/Library/Keychains $T/bin $T/runner $T/ws/android
print -rn -- throwaway > $H/.appstoreconnect/ci-keychain.pass
security create-keychain -p throwaway $H/Library/Keychains/ci.keychain-db
$JDK/bin/keytool -genkeypair -keystore "$T/upload key.jks" -alias upload -keyalg RSA -keysize 2048 -validity 30 \
  -dname CN=test -storepass 's3cret $pass' -keypass 's3cret $pass' >/dev/null 2>&1

# The fake project: two flavors; SIGNED=1 leaves an already signed bundle behind.
cat > $T/ws/android/gradlew <<'SH'
#!/bin/sh
env | grep -q 's3cret' && { echo "LEAK: Gradle can see the password"; exit 9; }
echo "gradle $*"
for f in phone tv; do
  mkdir -p app/build/outputs/bundle/${f}Release; d=$(mktemp -d); echo $f > $d/base.txt
  [ -n "$SIGNED" ] && { mkdir $d/META-INF; echo x > $d/META-INF/K.RSA; }
  rm -f app/build/outputs/bundle/${f}Release/app-$f-release.aab
  (cd $d && zip -qr "$OLDPWD/app/build/outputs/bundle/${f}Release/app-$f-release.aab" .)
done
SH
git -C $T/ws init -q && git -C $T/ws -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m x
cat > $T/bin/gplay <<'SH'
#!/bin/sh
echo "$*" >> "$GPLAY_LOG"
case "$1 $2" in
  "edits create") [ -n "$DENIED" ] && { echo "Error 403" >&2; exit 13; }; echo '{"id":"e1"}' ;;
  "bundles list") echo "{\"bundles\":[{\"versionCode\":7},{\"versionCode\":${LAST:-9}}]}" ;;
  "bundles upload") case "$*" in *tv*) echo '{"versionCode":1000010}' ;; *) echo '{"versionCode":10}' ;; esac ;;
  "tracks update") shift 2; while [ $# -gt 0 ]; do [ "$1" = --releases ] && cat "${2#@}" >> "$GPLAY_LOG"; shift; done ;;
esac
SH
chmod +x $T/bin/gplay
play() {  # play VAR=value… → output of play.sh; $T/gplay.log holds the gplay calls
  : > $T/gplay.log
  (cd $T/ws && env HOME=$H PATH=$T/bin:$PATH ANDROID_HOME=$SDK JAVA_HOME=$JDK RUNNER_TEMP=$T/runner GITHUB_WORKSPACE=$T/ws \
    GITHUB_OUTPUT=$T/output GITHUB_STEP_SUMMARY=$T/summary GPLAY_LOG=$T/gplay.log MIN_FREE_GB=1 PACKAGE=$APP TASKS=:app:bundleRelease \
    BUNDLES='app/build/outputs/bundle/*elease/*.aab' PROJECT_DIR=android UPLOAD=true TRACK=internal RELEASE_STATUS=draft \
    VERSION_CODE=date SIGNING=runner "$@" $ROOT/android/play.sh 2>&1; echo "exit $?")
}
setup() { env HOME=$H JAVA_HOME=$JDK $ROOT/scripts/ci-signing-setup.sh android "$@" 2>&1; echo "exit $?"; }
today=$(date +%y%m%d)

check "no key set up yet"            "$(play UPLOAD=false)"  "*No upload key for $APP*exit 1"
check "setup refuses a wrong password" "$(setup $APP "$T/upload key.jks" <<< wrong)" "*Can't sign*exit 1"
mkdir -p $H/Desktop; cp "$T/upload key.jks" $H/Desktop/k.jks
check "setup refuses a key on the Desktop" "$(setup $APP $H/Desktop/k.jks <<< 's3cret $pass')" "*macOS blocks runner jobs*exit 1"
check "setup stores the key"         "$(setup $APP "$T/upload key.jks" <<< 's3cret $pass')" "*will be signed with*exit 0"
check "setup does not write the password" "$(cat $H/.config/ios-selfhosted-ci/android/$APP.env)" "KEYSTORE=*KEY_ALIAS=upload"
out=$(play UPLOAD=false)
check "dry run signs both bundles"   "$out" "*-PversionCode=${today}01*Signed: app-phone-release.aab*Signed: app-tv-release.aab*exit 0"
check "dry run never calls gplay"    "$(<$T/gplay.log)" ""
check "the password is not printed"  "$([[ $out == *s3cret* ]] && echo leaked || echo clean)" clean
check "production is refused"        "$(play TRACK=production)" "*testing tracks only*exit 1"
check "tv:production is refused"     "$(play TRACK=tv:production)" "*testing tracks only*exit 1"
check "options in tasks are refused" "$(play TASKS='--init-script x')" "*task names only*exit 1"
check "no access to the app"         "$(play DENIED=1)" "*refused access to $APP*exit 1"
check "the build didn't start"       "$(play DENIED=1 | grep -c '^gradle ')" 0
check "upload succeeds"              "$(play RELEASE_NOTES='修正 "問題"' RELEASE_NOTES_LANGUAGE=zh-TW)" "*version code 10*version code 1000010*exit 0"
check "one release, both bundles"    "$(<$T/gplay.log)" '*tracks update*"status": "draft", "versionCodes": \["10", "1000010"\], "releaseNotes": \[{"language": "zh-TW", "text": "修正 \\"問題\\""}\]*edits commit*'
check "counts up on the same day"    "$(play LAST=${today}05)" "*-PversionCode=${today}06*exit 0"
check "later code on Play: date stops" "$(play LAST=2000000000)" "*use version-code next*exit 1"
check "next = highest + 1"           "$(play VERSION_CODE=next)" "*-PversionCode=10*exit 0"
check "project decides"              "$(play VERSION_CODE=project | grep '^gradle ')" "gradle --no-daemon --console=plain :app:bundleRelease"
check "a used number is refused"     "$(play VERSION_CODE=9)" "*not higher than 9*exit 1"
check "already signed by the project" "$(play SIGNED=1)" "*already signed*exit 1"
check "project signing without a key" "$(play SIGNING=project)" "*is not signed*exit 1"
sed -i '' "s|^KEYSTORE=.*|KEYSTORE=$H/Desktop/k.jks|" $H/.config/ios-selfhosted-ci/android/$APP.env
check "a key on the Desktop stops early" "$(play)" "*macOS blocks background jobs*exit 1"
(( fails )) && { echo "\n$fails failed"; exit 1; } || echo "\nAll passed"
