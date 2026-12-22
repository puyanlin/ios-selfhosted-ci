#!/bin/zsh
# Called by android/check/action.yml: unit tests and a debug build for pull requests. Never signs or uploads.
set -euo pipefail
MIN_FREE_GB=5
source ${0:A:h}/env.sh

for t in ${=TASKS}; do
  [[ $t =~ '^:?[A-Za-z0-9_:.-]+$' && $t != -* ]] || { echo "::error::tasks takes Gradle task names only (got '$t')"; exit 1; }
done
step "Gradle ${TASKS}"
rc=0; gradle ${=TASKS} || rc=$?
endstep
if (( rc != 0 )); then
  failed_tests
  echo "::error::Gradle failed (exit $rc): $TASKS"
  exit 1
fi
echo "### ✅ Android: $TASKS passed ($(git rev-parse --short HEAD))" >> $GITHUB_STEP_SUMMARY
