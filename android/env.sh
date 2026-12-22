# Shared by android/check.sh and android/play.sh: JDK, SDK, the Gradle project folder, and a Gradle call that
# stops when the job is cancelled.
WORK=$RUNNER_TEMP/android-ci
rm -rf $WORK && mkdir -p $WORK
source ${0:A:h}/jdk.sh

JAVA_HOME=$(resolve_jdk "${JAVA_HOME_INPUT:-}") || { echo "::error::No JDK found${JAVA_HOME_INPUT:+ at $JAVA_HOME_INPUT}: install Android Studio in /Applications, or pass java-home. See docs/android.md"; exit 1; }
export JAVA_HOME
ANDROID_HOME=$(resolve_android_sdk) || { echo "::error::No Android SDK at ~/Library/Android/sdk: open Android Studio once and let it install the SDK. See docs/android.md"; exit 1; }
export ANDROID_HOME
echo "JDK: $($JAVA_HOME/bin/java -version 2>&1 | grep -v '^Picked up' | head -1)"
echo "Android SDK: $ANDROID_HOME (platforms: $(ls $ANDROID_HOME/platforms | tr '\n' ' '))"

free_gb=$(( $(df -k $RUNNER_TEMP | awk 'NR==2{print $4}') / 1024 / 1024 ))
if (( free_gb < ${MIN_FREE_GB:-8} )); then
  echo "::error::Only ${free_gb}GB free, need ${MIN_FREE_GB:-8}GB."; exit 1
fi

cd "$GITHUB_WORKSPACE/${PROJECT_DIR:-android}" || { echo "::error::No folder ${PROJECT_DIR:-android} in this ref; set the directory input"; exit 1; }
[[ -f gradlew ]] || { echo "::error::No gradlew in ${PROJECT_DIR:-android}; set the directory input to the Gradle project"; exit 1; }

step() { echo "::group::$1"; }
endstep() { echo "::endgroup::"; }

# When GitHub cancels a job the runner signals only this script (SIGINT, SIGTERM 7.5 s later, SIGKILL after that).
# Gradle runs in the background in its own process group so the trap fires at once and can stop all of it.
# --no-daemon: no Gradle daemon is left behind holding memory after the job.
GRADLE_PID=''
gradle() {
  perl -MPOSIX -e 'setpgid(0,0); exec @ARGV' sh ./gradlew --no-daemon --console=plain "$@" </dev/null &
  GRADLE_PID=$!
  local rc=0; wait $GRADLE_PID || rc=$?
  GRADLE_PID=''
  return $rc
}
on_signal() {
  trap '' INT TERM HUP
  if [[ -n $GRADLE_PID ]]; then
    kill -TERM -- -$GRADLE_PID 2>/dev/null
    local i; for i in {1..16}; do kill -0 $GRADLE_PID 2>/dev/null || break; sleep 0.25; done
    kill -KILL -- -$GRADLE_PID 2>/dev/null
  fi
  exit $1
}
trap 'on_signal 130' INT; trap 'on_signal 143' TERM; trap 'on_signal 129' HUP

# Print which unit tests failed and why, so nobody has to dig the HTML report out of the runner.
failed_tests() {
  python3 -I - <<'PY'
import glob
import xml.etree.ElementTree as ET
shown = 0
for path in sorted(glob.glob("**/build/test-results/**/*.xml", recursive=True)):
    try:
        root = ET.parse(path).getroot()
    except ET.ParseError:
        continue
    for case in root.iter("testcase"):
        for problem in list(case.findall("failure")) + list(case.findall("error")):
            shown += 1
            if shown <= 20:
                print(f"✗ {case.get('classname')}.{case.get('name')}")
                print("\n".join("    " + line for line in (problem.text or problem.get("message") or "").splitlines()[:6]))
if shown > 20:
    print(f"… and {shown - 20} more")
PY
}
