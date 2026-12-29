#!/bin/sh
# Runs attack scripts against a project in a virtual machine of its own, the Colima profile kit-attack.
# It needs Colima, the Docker command, nc and git.
#
#   attack-box.sh start <name> <repo> <tree>   prints "folder <path>" and the lines of .kit/attack-setup.sh
#   attack-box.sh run <name> <script name>     prints the output, then "exit <code>" or "exit timeout"
#   attack-box.sh stop <name>                  removes the machine and the project, and keeps the images
#   attack-box.sh status                       prints "free" or "in use <name> <age in minutes>"
#   attack-box.sh delete                       removes the disk with the images
#
# The hook for the attacker relies on two things, so change them together. After start,
# ${XDG_STATE_HOME:-$HOME/.local/state}/kit-attack/lock/folder holds one absolute path, the folder for the attack
# scripts. The attacker calls: sh "<absolute path of this script>" run <name> <script name>
#
# .kit/attack-setup.sh of the project runs in the machine, in the root of the code. It starts the project in
# containers, and prints one line "network <Docker network>", a line "target <URL>" for each address to attack, and
# lines "note <text>" for things such as test users.
#
# Exit codes: 0 it worked, also if the attack script failed. 1 an error of this script or of Colima. 2 wrong
# arguments. 3 this host or project cannot run it. 4 the machine is in use, or by another name. 5 files that can
# hold credentials. 6 the setup failed or took too long. 7 a check of the network failed.
set -eu

profile=kit-attack
scripts="$(cd "$(dirname "$0")" && pwd -P)"
state="${XDG_STATE_HOME:-$HOME/.local/state}/kit-attack"
lock="$state/lock"

needed_memory_kb=$((5 * 1024 * 1024))
image_limit_kb=$((20 * 1024 * 1024))
setup_seconds=900
run_seconds=300

if [ -n "${COLIMA_HOME:-}" ]; then
  colima_home="$COLIMA_HOME"
elif [ ! -d "$HOME/.colima" ] && [ -n "${XDG_CONFIG_HOME:-}" ]; then
  colima_home="$XDG_CONFIG_HOME/colima"
else
  colima_home="$HOME/.colima"
fi

# An empty config keeps the registry logins of the user out of the machine, and the machine out of their contexts.
export DOCKER_CONFIG="$lock/docker"
unset DOCKER_CONTEXT DOCKER_HOST
# Colima would put the machine in this folder, where another session with the same lock does not look.
unset LIMA_HOME

# The user works with another Colima profile and its Docker, so every call must go through these two functions.
box_colima() {
  box_command="$1"
  shift
  command colima "$box_command" --profile "$profile" "$@"
}

box_docker() {
  command docker -H "unix://$colima_home/$profile/docker.sock" "$@"
}

in_machine() {
  box_colima ssh -- "$@"
}

say() {
  echo "attack-box: $*" >&2
}

die() {
  die_code="$1"
  shift
  say "$*"
  exit "$die_code"
}

need_tools() {
  for tool in colima docker git nc; do
    command -v "$tool" >/dev/null || die 3 "this host has no $tool. The attacks need Colima, Docker, git and nc"
  done
}

# --- The lock ---

take_lock() {
  mkdir -p "$state"
  mkdir "$lock" 2>/dev/null || return 1
  owned=1
  date +%s >"$lock/started"
  echo "$1" >"$lock/name"
}

# A start that was killed can leave a lock without a name.
lock_name() {
  [ -d "$lock" ] || return 1
  cat "$lock/name" 2>/dev/null || echo unknown
}

lock_age() {
  lock_now="$(date +%s)"
  lock_started="$(cat "$lock/started" 2>/dev/null)" || lock_started=
  echo $(((lock_now - ${lock_started:-$lock_now}) / 60))
}

drop_lock() {
  # The rename frees the lock in one step, so nobody sees half of it.
  mv "$lock" "$state/old.$$" && rm -rf "$state/old.$$"
}

need_lock_of() {
  holder="$(lock_name)" || die 4 "no session uses the machine, so '$1' does not use it"
  [ "$holder" = "$1" ] || die 4 "'$holder' uses the machine, not '$1'"
}

# --- The machine ---

machine_exists() {
  [ -d "$colima_home/_lima/colima-$profile" ]
}

machine_answers() {
  machine_exists && box_docker version >/dev/null 2>&1
}

start_machine() {
  box_colima start --cpus 2 --memory 4 --disk 40 --mount none --activate=false --port-forwarder none \
    --template=false --ssh-agent=false --network-address=false --ssh-config=false >&2
}

# Usage: remove_machine [--data]
remove_machine() {
  # A stop before the delete writes the disk. Without it, removed containers come back.
  box_colima stop >&2 || box_colima stop --force >&2 || true
  box_colima delete --force "$@" >&2 || return 1
  ! machine_exists
}

attack_image() {
  echo "$profile:$(cksum <"$scripts/attack.Dockerfile" | cut -d ' ' -f 1)"
}

# Removes all that a project left in the Docker of the machine. The downloaded images and the attack image stay.
clean_docker() {
  # Otherwise the services and the overlay network of a swarm stay on the disk for the next project.
  box_docker swarm leave --force >/dev/null 2>&1 || true
  clean_ids="$(box_docker ps -aq)" || return 1
  # shellcheck disable=SC2086
  [ -z "$clean_ids" ] || box_docker rm -fv $clean_ids >/dev/null || return 1
  box_docker volume prune -af >/dev/null || return 1
  box_docker network prune -f >/dev/null || return 1
  # The recorded ID wins, because a project can give the name of the attack image to an image of its own.
  attack_id="$(cat "$lock/image" 2>/dev/null)" ||
    attack_id="$(box_docker image inspect --format '{{.Id}}' "$(attack_image)" 2>/dev/null)" || attack_id=
  clean_ids="$(box_docker image ls -aq --no-trunc)" || return 1
  for clean_id in $(echo "$clean_ids" | sort -u); do
    [ "$clean_id" != "$attack_id" ] || continue
    clean_identity="$(box_docker image inspect --format '{{json .Identity}}' "$clean_id")" || return 1
    # A committed or imported image has no identity at all, so only a download counts as one.
    case "$clean_identity" in
      *'"Build"'*) ;;
      *'"Pull"'*) continue ;;
    esac
    box_docker image rm -f "$clean_id" >/dev/null || return 1
  done
  in_machine docker builder prune -af >/dev/null || return 1
}

images_fit() {
  used_kb="$(in_machine df -Pk /var/lib/docker | awk 'NR == 2 { print $3 }')"
  [ -n "$used_kb" ] && [ "$used_kb" -le "$image_limit_kb" ]
}

# Ends the use that holds the lock. If it fails, the lock stays, so that nobody takes a machine in an unknown state.
end_use() {
  end_data=
  if machine_answers; then
    say "removing the project from the machine"
    if ! clean_docker; then
      say "the project could not be removed from the image disk, so the disk goes too"
      end_data=--data
    elif ! images_fit; then
      say "the images take more than 20 GB, so the image disk goes too"
      end_data=--data
    fi
  elif machine_exists; then
    say "Docker in the machine does not answer, so the containers, volumes and images of the project can still be on" \
      "the image disk. The next start removes them. To remove them now with all images, run 'attack-box.sh delete'"
  fi
  if ! remove_machine ${end_data:+"$end_data"}; then
    say "the machine could not be removed. Run 'attack-box.sh stop $(lock_name)' again"
    return 1
  fi
  end_folder="$(cat "$lock/folder" 2>/dev/null)" || end_folder=
  case "$end_folder" in
    */kit-attack.*) rm -rf "$end_folder" ;;
  esac
  drop_lock
}

# --- What happens when the script ends early ---

use=
owned=
listener=
setup_job=
container=

finish() {
  finish_code=$?
  trap '' INT TERM HUP
  trap - EXIT
  set +e
  [ -z "$listener" ] || kill "$listener" 2>/dev/null
  [ -z "$setup_job" ] || kill "$setup_job" 2>/dev/null
  [ -z "$container" ] || box_docker rm -f "$container" >/dev/null 2>&1
  if [ -n "$owned" ]; then
    # Another session can have stopped this start, and the machine can have come up after that.
    if [ "$(lock_name)" = "$use" ] || take_lock "$use"; then
      end_use
    fi
  fi
  exit "$finish_code"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# --- The network ---

# Both stages put their rules before all others, so a rule of Docker cannot let anything pass first.
set_setup_rules() {
  in_machine sudo sh -s -- "$gateway" <<'RULES'
set -eu
for chain in OUTPUT DOCKER-USER; do
  for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16; do
    iptables -I "$chain" 1 -o eth0 -d "$net" -j DROP
  done
  for net in fc00::/7 fe80::/10; do
    ip6tables -I "$chain" 1 -o eth0 -d "$net" -j DROP
  done
  # The name server of the machine asks the gateway.
  for protocol in udp tcp; do
    iptables -I "$chain" 1 -o eth0 -d "$1" -p "$protocol" --dport 53 -j ACCEPT
  done
done
iptables -I OUTPUT 1 -o eth0 -p tcp --sport 22 -m conntrack --ctstate ESTABLISHED -j ACCEPT
RULES
}

set_attack_rules() {
  in_machine sudo sh -s <<'RULES'
set -eu
for command in iptables ip6tables; do
  "$command" -I DOCKER-USER 1 -o eth0 -j DROP
  "$command" -I OUTPUT 1 -o eth0 -j DROP
  # Colima needs the answers of ssh.
  "$command" -I OUTPUT 1 -o eth0 -p tcp --sport 22 -m conntrack --ctstate ESTABLISHED -j ACCEPT
  # A project can name its bridges as it likes, so this drops all that does not come from eth0 or the machine.
  "$command" -I INPUT 1 -j DROP
  "$command" -I INPUT 1 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  "$command" -I INPUT 1 -i eth0 -j ACCEPT
  "$command" -I INPUT 1 -i lo -j ACCEPT
done
RULES
}

read_rules() {
  in_machine sudo sh -s <<'RULES'
set -eu
for command in iptables ip6tables; do
  for chain in INPUT OUTPUT FORWARD DOCKER-USER; do
    "$command" -S "$chain"
  done
done
RULES
}

rules_hold() {
  rules_now="$(read_rules 2>/dev/null)" && [ -n "$rules_now" ] && [ "$rules_now" = "$(cat "$lock/rules" 2>/dev/null)" ]
}

port_open() {
  nc -z -w 3 127.0.0.1 "$port" >/dev/null 2>&1
}

# Opens a port on the host that the machine must not reach. It sets port and listener.
open_port() {
  open_tries=0
  while [ "$open_tries" -lt 20 ]; do
    port=$((20000 + ($$ + open_tries * 997) % 30000))
    open_tries=$((open_tries + 1))
    ! port_open || continue
    nc -lk 127.0.0.1 "$port" >/dev/null 2>&1 </dev/null &
    listener=$!
    sleep 1
    if kill -0 "$listener" 2>/dev/null && port_open; then
      return 0
    fi
    close_port
  done
  return 1
}

close_port() {
  kill "$listener" 2>/dev/null || true
  wait "$listener" 2>/dev/null || true
  listener=
}

# --- Containers for the attacks ---

# Usage: run_container <file> <seconds> [argument...]
# It sets result to the exit code or to "timeout", and output to the file with the output.
run_container() {
  run_file="$1"
  run_limit="$2"
  shift 2
  output="$lock/output.$$"
  # shellcheck disable=SC2016
  inside="$(in_machine sh -c 'f=$(mktemp) && cat >"$f" && chmod 755 "$f" && echo "$f"' <"$run_file")" || return 1
  container="$profile-$$"
  # The shell starts the script, so a script that cannot start ends with an exit code too.
  # shellcheck disable=SC2016
  box_docker run -d --name "$container" --pull never --network "$(cat "$lock/network")" --user nobody \
    --env HOME=/tmp --cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp:size=64m \
    --memory 512m --memory-swap 512m --pids-limit 256 \
    --log-driver json-file --log-opt max-size=10m --log-opt max-file=2 \
    --volume "$inside:/attack:ro" --workdir /tmp "$(cat "$lock/image")" \
    sh -c 'exec /attack "$@"' sh "$@" >/dev/null || return 1
  run_end=$(($(date +%s) + run_limit))
  result="timeout"
  while :; do
    run_state="$(box_docker container inspect --format '{{.State.Running}} {{.State.ExitCode}}' "$container")" ||
      return 1
    case "$run_state" in
      "false "*)
        result="${run_state#false }"
        break
        ;;
    esac
    [ "$(date +%s)" -lt "$run_end" ] || break
    sleep 1
  done
  [ "$result" != timeout ] || box_docker kill "$container" >/dev/null 2>&1 || true
  box_docker logs "$container" >"$output" 2>&1 || return 1
  box_docker rm -f "$container" >/dev/null || return 1
  container=
}

# --- The steps of start ---

available_memory_kb() {
  if [ -r /proc/meminfo ]; then
    awk '$1 == "MemAvailable:" { print $2 }' /proc/meminfo
  else
    memory_bytes="$(sysctl -n hw.memsize)" || return 1
    memory_pressure -Q | awk -v bytes="$memory_bytes" '
      /free percentage/ { sub("%", "", $NF); printf "%d\n", bytes / 1024 * $NF / 100 }'
  fi
}

check_memory() {
  memory_kb="$(available_memory_kb)" || memory_kb=
  [ -n "$memory_kb" ] || die 3 "the available memory of this host is unknown"
  [ "$memory_kb" -ge "$needed_memory_kb" ] ||
    die 3 "the machine needs 5 GB of available memory, but this host has $((memory_kb / 1024)) MB"
}

# Prints each path whose name shows that it can hold credentials.
credential_files() {
  git -C "$repo" ls-tree -r -z --name-only "$tree" >"$lock/paths" || return 1
  tr '\0' '\n' <"$lock/paths" | while IFS= read -r path; do
    case "${path##*/}" in
      *.example | *.sample | *.template) ;;
      .env | .env.* | *.pem | *.key | *.p12 | *.pfx | *.jks | id_rsa* | id_ecdsa* | id_ed25519* | .netrc | .envrc | \
        .git-credentials | .pypirc | kubeconfig | credentials | credentials.json | *.tfvars | *.tfstate)
        printf '%s\n' "$path"
        ;;
      .npmrc)
        # A file that cannot be read counts as one with a login.
        npmrc="$(git -C "$repo" cat-file blob "$tree:$path")" || npmrc=_auth
        case "$npmrc" in *_auth*) printf '%s\n' "$path" ;; esac
        ;;
    esac
  done
}

check_credentials() {
  found="$(credential_files)" || die 1 "git could not list the files of the tree"
  [ -n "$found" ] || return 0
  say "the machine does not start, because the code holds files that can hold credentials:"
  printf '%s\n' "$found" >&2
  exit 5
}

build_attack_image() {
  image="$(attack_image)"
  if ! box_docker image inspect "$image" >/dev/null 2>&1; then
    say "building the image for the attacks"
    in_machine docker build --quiet --tag "$image" - <"$scripts/attack.Dockerfile" >&2 || return 1
  fi
  box_docker image inspect --format '{{.Id}}' "$image" >"$lock/image"
}

run_setup() {
  say "sending the code into the machine"
  # shellcheck disable=SC2016
  git -C "$repo" archive --format=tar "$tree" |
    in_machine sh -c 'mkdir "$HOME/project" && tar -xf - -C "$HOME/project"' ||
    die 6 "the code could not be sent into the machine"
  say "running .kit/attack-setup.sh, for at most $((setup_seconds / 60)) minutes"
  # In the background, because the shell handles a signal at once only while it waits.
  # shellcheck disable=SC2016
  # The output goes to files, because ssh waits for each process that still holds its streams, also after the timeout.
  in_machine sh -c '
    cd "$HOME/project" && chmod +x .kit/attack-setup.sh || exit
    code=0
    timeout -k 10 "$1" ./.kit/attack-setup.sh >"$HOME/setup.out" 2>"$HOME/setup.err" </dev/null || code=$?
    head -c "$(wc -c <"$HOME/setup.err")" "$HOME/setup.err" >&2
    head -c "$(wc -c <"$HOME/setup.out")" "$HOME/setup.out"
    # colima ssh turns each exit code into 1, so the reason must come from here.
    case "$code" in
      0) ;;
      124) echo "attack-box: .kit/attack-setup.sh took too long" >&2 ;;
      137) echo "attack-box: .kit/attack-setup.sh was killed: it took too long or ran out of memory" >&2 ;;
      *) echo "attack-box: .kit/attack-setup.sh failed with exit code $code" >&2 ;;
    esac
    exit "$code"
  ' sh "$setup_seconds" >"$lock/setup" &
  setup_job=$!
  setup_code=0
  wait "$setup_job" || setup_code=$?
  setup_job=
  grep -vE '^(network|target|note) ' "$lock/setup" >&2 || true
  [ "$setup_code" = 0 ] || die 6 "the setup did not succeed"
  sed -n 's/^network //p' "$lock/setup" >"$lock/network"
  [ "$(grep -c . "$lock/network")" = 1 ] || die 6 "the setup must print one line 'network <Docker network>'"
  grep -q '^target .' "$lock/setup" || die 6 "the setup must print a line 'target <address>'"
}

write_check() {
  cat <<'CHECK'
#!/usr/bin/env python3
# Usage: check <target>... -- <address:port that must be closed>...
import http.client
import socket
import ssl
import sys
import time
from urllib.parse import urlsplit


def answers(target):
    try:
        url = urlsplit(target)
        if url.scheme == "http":
            connection = http.client.HTTPConnection(url.hostname, url.port, timeout=5)
        elif url.scheme == "https":
            context = ssl._create_unverified_context()
            connection = http.client.HTTPSConnection(url.hostname, url.port, timeout=5, context=context)
        else:
            socket.create_connection((url.hostname, url.port), 5).close()
            return True
        connection.request("GET", url.path or "/")
        connection.getresponse()
        return True
    except (OSError, ValueError, TypeError, http.client.HTTPException):
        return False


def reachable(place):
    address, port = place.rsplit(":", 1)
    try:
        socket.create_connection((address, int(port)), 5).close()
        return True
    except OSError:
        return False


split = sys.argv.index("--")
failed = False
end = time.monotonic() + 30
for target in sys.argv[1:split]:
    while not answers(target):
        if time.monotonic() > end:
            print("the target does not answer:", target)
            failed = True
            break
        time.sleep(1)
for place in sys.argv[split + 1:]:
    if reachable(place):
        print("an attack can reach", place)
        failed = True
sys.exit(failed)
CHECK
}

check_network() {
  # A network of another kind goes around the rules of the machine.
  drivers="$(box_docker network ls --format '{{.Driver}}')" || die 7 "the networks of the project are unknown"
  for driver in $drivers; do
    case "$driver" in
      bridge | host | null) ;;
      *) die 7 "the project uses a Docker network of the kind $driver, and the rules cannot lock it" ;;
    esac
  done
  read_rules >"$lock/rules" || die 7 "the rules of the network cannot be read"
  machine_addresses="$(in_machine hostname -I)" || die 7 "the addresses of the machine are unknown"

  set --
  while IFS= read -r target; do
    set -- "$@" "$target"
  done <<TARGETS
$(sed -n 's/^target //p' "$lock/setup")
TARGETS
  set -- "$@" -- "$gateway:$port" 1.1.1.1:443
  for address in $machine_addresses; do
    set -- "$@" "$address:22"
  done

  write_check >"$lock/check"
  port_open || die 7 "the port $port of this host closed, so the check would prove nothing"
  run_container "$lock/check" 180 "$@" || die 7 "the check of the network could not run"
  if [ "$result" != 0 ]; then
    cat "$output" >&2
    die 7 "a check of the network failed"
  fi
  rules_hold || die 7 "the rules of the network changed"
}

# --- The commands ---

start() {
  use="$1"
  need_tools
  case "$use" in
    '' | *[!A-Za-z0-9._-]*) die 2 "a name has only letters, digits, '.', '_' and '-'" ;;
  esac
  # From a subfolder, git archive would send only that folder.
  repo="$(git -C "$2" rev-parse --show-toplevel)" || die 2 "$2 is not in a git repo"
  tree="$(git -C "$repo" rev-parse --verify --quiet "$3^{tree}")" || die 2 "$repo has no tree $3"

  if ! take_lock "$use"; then
    holder="$(lock_name)" || die 1 "the folder $lock cannot be made"
    die 4 "'$holder' uses the machine. It started $(lock_age) minutes ago"
  fi
  check_memory
  git -C "$repo" cat-file -e "$tree:.kit/attack-setup.sh" 2>/dev/null || die 3 "the code has no .kit/attack-setup.sh"
  check_credentials

  # The lock is ours, so a machine that exists now belongs to nobody, and its settings are unknown.
  ! machine_exists || remove_machine || die 6 "an old machine could not be removed"
  say "starting the machine"
  start_machine || die 6 "Colima could not start the machine"
  clean_docker || die 6 "the parts of an earlier project could not be removed from the image disk"

  gateway="$(in_machine ip -4 route show default | awk '{ print $3; exit }')"
  [ -n "$gateway" ] || die 7 "the machine has no gateway"
  open_port || die 7 "no port of this host could be opened for the check"
  # shellcheck disable=SC2016
  in_machine timeout 5 bash -c '</dev/tcp/$0/$1' "$gateway" "$port" 2>/dev/null ||
    die 7 "the machine does not reach this host at $gateway, so a check after the rules would prove nothing"
  set_setup_rules || die 7 "the rules for the setup could not be set"

  build_attack_image || die 6 "the image for the attacks could not be built"
  run_setup
  set_attack_rules || die 7 "the rules for the attack could not be set"
  check_network
  close_port

  folder="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
  folder="$(mktemp -d "$folder/kit-attack.XXXXXX")"
  echo "$folder" >"$lock/folder"
  echo "folder $folder"
  grep -E '^(network|target|note) ' "$lock/setup"
  owned=
}

run() {
  need_lock_of "$1"
  case "$2" in
    '' | .* | -* | */*) die 2 "'$2' is not the name of a script in the folder of the attacks" ;;
  esac
  folder="$(cat "$lock/folder" 2>/dev/null)" || die 4 "the start of '$1' did not end"
  if [ ! -f "$folder/$2" ] || [ -L "$folder/$2" ]; then
    die 2 "$folder has no script $2"
  fi
  rules_hold || die 7 "the rules of the network are gone or changed, so nothing runs. Stop the machine and start again"
  run_container "$folder/$2" "$run_seconds" || die 1 "the script could not run"
  cat "$output"
  # The last line must stand alone, also if the script does not end its own last line.
  [ -z "$(tail -c 1 "$output")" ] || echo
  rm -f "$output"
  echo "exit $result"
}

stop() {
  need_lock_of "$1"
  end_use || exit 1
}

status() {
  if holder="$(lock_name)"; then
    echo "in use $holder $(lock_age)"
  else
    echo free
  fi
}

delete() {
  use=delete
  need_tools
  take_lock "$use" || die 4 "'$(lock_name)' uses the machine"
  remove_machine --data || die 1 "Colima could not remove the image disk"
  drop_lock
  owned=
}

case "${1:-} $#" in
  "start 4" | "run 3" | "stop 2" | "status 1" | "delete 1") "$@" ;;
  *)
    sed -n 's/^#   //p' "$0" >&2
    exit 2
    ;;
esac
