#!/usr/bin/env bash
# Which of the Android artifacts still have to go to Maven Central, as the Gradle tasks that publish them.
#
# The Clikgate SDK (com.clikgate:clikgate-android, VERSION_NAME in gradle.properties) and Clikgate Engage, the
# add-on for in-app messages (com.clikgate:clikgate-engage, ENGAGE_VERSION_NAME in clikgate-messages/gradle.properties),
# have their own versions and are released when each changes. Clikgate Engage's Question and Reveal blocks
# (com.clikgate:clikgate-engage-blocks) always have Clikgate Engage's version and go out with it. A version that is on Maven Central can't be sent
# again, so only the ones that aren't there yet are published, and all in one Gradle run: the publishing plugin
# then makes one deployment of them (a release of all of them counts once).
#
# Prints the tasks on one line (nothing when every version is published already). Fails when Maven Central can't
# be asked, so that a network error is never taken for "not published".
#
# Usage: android/scripts/release_tasks.sh
# Env: MAVEN_CENTRAL (the repository's address, for tests).
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="${MAVEN_CENTRAL:-https://repo1.maven.org/maven2}"
SDK_VERSION="$(grep '^VERSION_NAME=' gradle.properties | cut -d= -f2)"
ENGAGE_VERSION="$(grep '^ENGAGE_VERSION_NAME=' clikgate-messages/gradle.properties | cut -d= -f2)"
[ -n "$SDK_VERSION" ] && [ -n "$ENGAGE_VERSION" ] || { echo "error: a version is missing" >&2; exit 2; }

# 0 when the version is published, 1 when it isn't; stops the script when the answer is neither.
published() { # artifact version
  local code
  code="$(curl -s -L -o /dev/null -w '%{http_code}' --max-time 30 "$REPO/com/clikgate/$1/$2/$1-$2.pom" || true)"
  case "$code" in
    200) return 0 ;;
    404) return 1 ;;
    *) echo "error: Maven Central answered $code for com.clikgate:$1:$2" >&2; exit 2 ;;
  esac
}

tasks=()
if published clikgate-android "$SDK_VERSION"; then
  echo "com.clikgate:clikgate-android:$SDK_VERSION is on Maven Central" >&2
else
  tasks+=(":clikgate:publishToMavenCentral")
fi
if published clikgate-engage "$ENGAGE_VERSION"; then
  echo "com.clikgate:clikgate-engage:$ENGAGE_VERSION is on Maven Central" >&2
else
  tasks+=(":clikgate-messages:publishToMavenCentral")
fi
if published clikgate-engage-blocks "$ENGAGE_VERSION"; then
  echo "com.clikgate:clikgate-engage-blocks:$ENGAGE_VERSION is on Maven Central" >&2
else
  tasks+=(":clikgate-engage-blocks:publishToMavenCentral")
fi
echo "${tasks[*]-}"
