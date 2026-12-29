#!/bin/sh
# Prints the size of each cache that the projects of this user share, and the command that cleans it. It deletes
# nothing. It runs on macOS and Linux, and asks go, npm, pnpm and docker about their caches if this machine has them.
#
#   caches.sh
#
# Each line has the name, the path or "-", the size in KB, the command, and a note that says how much the command frees
# and what gets lost. A tab is between the fields. A cache that does not exist has no line. For Maven, only the default
# folder counts. The exit code is 0, also if a tool is missing.
#
# The command names the path, so that it also cleans the same cache in a shell with other settings.
set -eu

export LC_ALL=C

# The settings of a project, such as an .npmrc, must not decide which cache counts.
cd "${HOME:-/}"

tab="$(printf '\t')"

say() {
  printf 'caches: %s\n' "$*" >&2
}

quote() {
  printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"
}

# Usage: report_folder <name> <path> <command before the path> <command after the path> <note>
report_folder() {
  case "$2" in
    *[[:cntrl:]]*) return 0 ;;
    /*) ;;
    *) return 0 ;;
  esac
  [ -d "$2" ] || return 0
  # A build can delete a file at the same time, and then du gives an error and still prints the size.
  size="$(du -skH "$2" 2>/dev/null | awk '{ print $1 }')"
  [ -n "$size" ] || return 0
  printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$size" "$3$(quote "$2")$4" "$5"
}

go_build() {
  command -v go >/dev/null || return 0
  report_folder go-build "$(go env GOCACHE 2>/dev/null)" "GOCACHE=" " go clean -cache" \
    "frees all of it but the inputs that fuzz tests found"
}

go_modules() {
  command -v go >/dev/null || return 0
  report_folder go-modules "$(go env GOMODCACHE 2>/dev/null)" "GOMODCACHE=" " go clean -modcache" \
    "frees all of it"
}

npm_cache() {
  command -v npm >/dev/null || return 0
  # Without the setting, npm writes a log into the cache.
  report_folder npm "$(npm_config_logs_max=0 npm config get cache 2>/dev/null)" "npm cache clean --force --cache " "" \
    "frees only a part: the packages in _cacache, but not _npx and _logs"
}

pnpm_store() {
  command -v pnpm >/dev/null || return 0
  report_folder pnpm "$(pnpm store path 2>/dev/null)" "pnpm store prune --store-dir " "" \
    "frees only a part: the files that no project links to. On macOS, projects have copies without a link, so it can also delete packages that they use, and the next install downloads these again"
}

gradle_caches() {
  report_folder gradle "${GRADLE_USER_HOME:-$HOME/.gradle}/caches" "rm -rf " "" \
    "frees all of it. First stop the daemons with 'gradle --stop' for each Gradle version. This also affects other sessions"
}

maven_repository() {
  report_folder maven "$HOME/.m2/repository" "rm -rf " "" \
    "frees all of it. Warning: it also deletes your own builds that are not released, and nobody can download these again"
}

kotlin_native() {
  report_folder kotlin-native "${KONAN_DATA_DIR:-$HOME/.konan}" "rm -rf " "" \
    "frees all of it. First stop the Gradle daemons, because they can use it"
}

# A zombie has ended, but the shell did not ask for the result yet.
is_alive() {
  kill -0 "$1" 2>/dev/null || return 1
  case "$(ps -o stat= -p "$1" 2>/dev/null)" in
    '' | *Z*) return 1 ;;
  esac
}

# Fails if Docker does not answer within 10 seconds.
docker_sizes() {
  docker system df --format "{{.Type}}$tab{{.Size}}" 2>/dev/null </dev/null &
  probe=$!
  tries=0
  while is_alive "$probe"; do
    if [ "$tries" -ge 50 ]; then
      kill "$probe" 2>/dev/null || true
      return 1
    fi
    sleep 0.2
    tries=$((tries + 1))
  done
  wait "$probe"
}

docker_build() {
  command -v docker >/dev/null || return 0
  if ! sizes="$(docker_sizes)"; then
    say "Docker does not answer, so the size of its build cache is unknown"
    return 0
  fi
  # Docker prints a size such as 44.1GB, with units of 1000.
  size="$(printf '%s\n' "$sizes" | awk -F '\t' '
    $1 == "Build Cache" && $2 ~ /^[0-9.]+[kMGT]?B$/ {
      unit = $2
      gsub(/[0-9.B]/, "", unit)
      printf "%.0f\n", $2 * 1000 ^ index("kMGT", unit == "" ? "-" : unit) / 1024
    }')"
  if [ -z "$size" ]; then
    say "Docker does not give the size of its build cache"
    return 0
  fi
  where=
  if [ -n "${DOCKER_HOST:-}" ]; then
    where="DOCKER_HOST=$(quote "$DOCKER_HOST") "
  elif [ -n "${DOCKER_CONTEXT:-}" ]; then
    where="DOCKER_CONTEXT=$(quote "$DOCKER_CONTEXT") "
  fi
  # A filter by age would leave what an effort added today.
  printf 'docker-build\t-\t%s\t%s\t%s\n' "$size" "${where}docker builder prune --all --force" \
    "frees all of it that no running build uses"
}

# At the same time, because du needs seconds for a big cache.
{
  go_build &
  go_modules &
  npm_cache &
  pnpm_store &
  gradle_caches &
  maven_repository &
  kotlin_native &
  docker_build &
  wait
} | sort
