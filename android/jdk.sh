# Find a JDK and the Android SDK. Sourced by android/env.sh and scripts/ci-signing-setup.sh.
# Runner jobs start without a login shell, so JAVA_HOME / ANDROID_HOME are usually unset; Android Studio brings both.
resolve_jdk() {  # resolve_jdk [path] → prints a JDK home (jarsigner included), or fails
  local c
  for c in "${1:-}" "${JAVA_HOME:-}" "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
           "$HOME/Applications/Android Studio.app/Contents/jbr/Contents/Home" "$(/usr/libexec/java_home 2>/dev/null || true)"; do
    [[ $c == '~/'* ]] && c=$HOME/${c#'~/'}
    [[ -n $c && -x $c/bin/java && -x $c/bin/jarsigner ]] && { print -r -- $c; return 0; }
    [[ -n ${1:-} && -n $c ]] && break   # an explicit path that doesn't work is an error, not a hint
  done
  return 1
}
resolve_android_sdk() {
  local c
  for c in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk"; do
    [[ -n $c && -d $c/platforms ]] && { print -r -- $c; return 0; }
  done
  return 1
}
