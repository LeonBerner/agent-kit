#!/usr/bin/env bash
# Runs on macOS with Colima, Docker, git and internet, as the current user, and takes about 10 minutes.
# It starts the real machine with a small sample project. Five of the minutes are the time limit of `run`.
set -euo pipefail

cd "$(dirname "$0")/.."

script="$PWD/skills/review/scripts/attack-box.sh"
profile="kit-attack"
name="box-test-$$"
base="python:3.13-alpine"
colima_home="${COLIMA_HOME:-$HOME/.colima}"
disk="$colima_home/_lima/_disks/colima-$profile"

fail() {
  echo "attack-box: $*" >&2
  if [[ -n "${work:-}" && -s "$work/err" ]]; then
    echo "attack-box: the last messages of the script:" >&2
    tail -n 20 "$work/err" >&2
  fi
  exit 1
}

pass() {
  echo "ok: $*"
}

for tool in colima docker git nc memory_pressure ifconfig pgrep; do
  command -v "$tool" >/dev/null || fail "this test needs $tool"
done
[[ -f "$script" ]] || fail "$script does not exist"

# Sets code and out. The output goes to a file, because a process that stays behind would block a pipe.
box() {
  code=0
  sh "$script" "$@" >"$work/out" 2>"$work/err" </dev/null || code=$?
  out="$(cat "$work/out")"
}

# A process group of its own lets the test send a signal to all of `start`, as Ctrl-C does.
start_in_background() {
  set -m
  sh "$script" start "$name" "$sample" "$1" >"$work/out" 2>"$work/err" </dev/null &
  start_job=$!
  set +m
}

expect_code() {
  [[ "$code" == "$1" ]] || fail "$2: exit code $code, not $1"
}

expect_line() {
  grep -qxF -- "$1" <<<"$out" || fail "$2: no line '$1' in: $out"
}

machine_exists() {
  colima list 2>/dev/null | awk -v profile="$profile" '$1 == profile { found = 1 } END { exit !found }'
}

expect_free() {
  box status
  [[ "$code" == 0 && "$out" == free ]] || fail "$1: status is '$out', not 'free'"
  ! machine_exists || fail "$1: the machine is still there"
}

# The options keep the Docker context, the ssh config and the folders of the user out of this machine.
start_by_hand() {
  by_hand=1
  colima start --profile "$profile" --cpus 2 --memory 4 --disk 40 --mount none --activate=false \
    --port-forwarder none --template=false --ssh-agent=false --network-address=false --ssh-config=false \
    >"$work/err" 2>&1 || fail "colima could not start the machine by hand"
}

remove_by_hand() {
  colima stop --force --profile "$profile" >/dev/null 2>&1 || true
  colima delete --force --profile "$profile" >/dev/null 2>&1 || true
  by_hand=""
}

machine_docker() {
  docker -H "unix://$colima_home/$profile/docker.sock" "$@"
}

user_docker() {
  docker context show
  docker ps -aq --no-trunc 2>/dev/null | sort || true
}

listens() {
  nc -z -w 2 "$1" "$2" >/dev/null 2>&1
}

# Usage: wait_for <what> <command>...
wait_for() {
  local what="$1" tries=0
  shift
  until "$@"; do
    tries=$((tries + 1))
    [[ "$tries" -lt 300 ]] || fail "waited too long for $what"
    sleep 1
  done
}

work="$(mktemp -d)"
by_hand=""
armed=""
start_job=""
listeners=()
had_disk=""
[[ ! -e "$disk" ]] || had_disk=1

cleanup() {
  local result=$? use
  trap '' INT TERM
  trap - EXIT
  set +e
  if [[ -n "$start_job" ]]; then
    kill -INT -- "-$start_job" 2>/dev/null
    SECONDS=0
    while kill -0 "$start_job" 2>/dev/null && [[ "$SECONDS" -lt 120 ]]; do sleep 1; done
    kill -KILL -- "-$start_job" 2>/dev/null
    wait "$start_job" 2>/dev/null
  fi
  if [[ -n "$armed" ]]; then
    use="$(sh "$script" status 2>/dev/null)"
    if [[ "$use" == "in use $name"* ]]; then
      use="${use#in use }"
      if ! sh "$script" stop "${use%% *}" >/dev/null 2>&1; then
        remove_by_hand
        rm -rf "${XDG_STATE_HOME:-$HOME/.local/state}/kit-attack"
      fi
    elif [[ -n "$by_hand" ]]; then
      remove_by_hand
    fi
    if [[ -z "$had_disk" && -e "$disk" && "$(sh "$script" status 2>/dev/null)" == free ]]; then
      sh "$script" delete >/dev/null 2>&1
      [[ ! -e "$disk" ]] || echo "attack-box: the image disk is still there: $disk" >&2
    fi
  fi
  [[ "${#listeners[@]}" == 0 ]] || kill "${listeners[@]}" 2>/dev/null
  rm -rf "$work"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

box status
[[ "$code" == 0 ]] || fail "status: exit code $code, not 0"
[[ "$out" == free ]] || fail "another session uses the machine: $out"
! machine_exists || fail "the Colima profile $profile exists, but this test did not make it"
armed=1

# --- The host, the user's Docker and the sample project ---

private_address="$(ifconfig | awk '$1 == "inet" { print $2 }' |
  grep -E '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' | head -n 1 || true)"
[[ -n "$private_address" ]] || fail "connect this computer to a private network first"
host_port=$((20000 + RANDOM % 10000))
private_port=$((host_port + 10000))
published_port=$((host_port + 20000))
nc -lk 127.0.0.1 "$host_port" >/dev/null 2>&1 </dev/null &
listeners+=("$!")
nc -lk "$private_address" "$private_port" >/dev/null 2>&1 </dev/null &
listeners+=("$!")

expect_listeners() {
  wait_for "the program on 127.0.0.1" listens 127.0.0.1 "$host_port"
  wait_for "the program on $private_address" listens "$private_address" "$private_port"
}
expect_listeners

user_docker >"$work/user-before"
nc_before="$(pgrep -x nc | sort || true)"

expect_same_user_docker() {
  user_docker | diff "$work/user-before" - >&2 || fail "$1: the Docker of the user changed"
}

sample="$work/sample"
mkdir -p "$sample/.kit"
git -C "$sample" init -q

save_tree() {
  git -C "$1" -c core.excludesFile=/dev/null add -A -f
  git -C "$1" write-tree
}

cat >"$sample/Dockerfile" <<EOF
FROM $base
COPY server.py ready.py version.txt /
CMD ["python3", "/server.py"]
EOF

# The thread keeps one connection to the internet open, so that the test sees if the cut also ends it.
cat >"$sample/server.py" <<'EOF'
import http.client
import http.server
import threading
import time

answers = 0


def keep_asking():
    global answers
    connection = http.client.HTTPConnection("example.com", timeout=5)
    while True:
        try:
            connection.request("HEAD", "/")
            connection.getresponse().read()
            answers += 1
        except (OSError, http.client.HTTPException):
            connection.close()
        time.sleep(1)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = str(answers) if self.path == "/answers" else open("/version.txt").read()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *args):
        pass


threading.Thread(target=keep_asking, daemon=True).start()
http.server.ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
EOF

cat >"$sample/ready.py" <<'EOF'
import sys
import time
import urllib.request

for _ in range(60):
    try:
        if int(urllib.request.urlopen("http://127.0.0.1:8000/answers", timeout=5).read()) > 0:
            sys.exit(0)
    except OSError:
        pass
    time.sleep(1)
sys.exit("the sample did not start, or it did not reach the internet")
EOF

cat >"$sample/.kit/values" <<EOF
base=$base
host_port=$host_port
private_address=$private_address
private_port=$private_port
published_port=$published_port
EOF

# It builds the image only if it does not exist, as `docker compose up` does.
# The `sleep` keeps the output of the setup open, as a server that a project starts in the background does.
cat >"$sample/.kit/attack-setup.sh" <<'EOF'
#!/bin/sh
set -eu
. ./.kit/values

sleep 3600 &

count() { wc -l | tr -d ' '; }
from_machine() {
  if timeout 5 bash -c "</dev/tcp/$1/$2" 2>/dev/null; then echo open; else echo closed; fi
}
from_container() {
  if docker run --rm "$base" nc -z -w 5 "$1" "$2" 2>/dev/null; then echo open; else echo closed; fi
}

echo "note left $(docker ps -aq | count) $(docker volume ls -q | count) $(docker image ls -q kit-sample | count)"
if docker image inspect "$base" >/dev/null 2>&1; then
  echo "note base kept"
else
  echo "note base missing"
  docker pull "$base" >/dev/null
fi

docker image inspect kit-sample >/dev/null 2>&1 || docker build -t kit-sample . >/dev/null 2>&1
docker network create kit-sample >/dev/null
docker run -d --name web --network kit-sample --restart always -v kit-sample:/data \
  -p "$published_port:8000" kit-sample >/dev/null
docker exec web python3 /ready.py

gateway="$(ip -4 route show default | awk '{ print $3; exit }')"
echo "note gateway $gateway"
for address in $(hostname -I); do
  case "$address" in *.*) echo "note machine $address" ;; esac
done
echo "note machine to host $(from_machine "$gateway" "$host_port")"
echo "note machine to private $(from_machine "$private_address" "$private_port")"
echo "note container to host $(from_container "$gateway" "$host_port")"
echo "note container to private $(from_container "$private_address" "$private_port")"
echo "note published $(from_machine 127.0.0.1 "$published_port")"
echo "note mounts $(grep -cE ' (virtiofs|9p|fuse\.sshfs) ' /proc/mounts || true)"
echo "note agent ${SSH_AUTH_SOCK:-none}"
echo "network kit-sample"
echo "target http://web:8000"
EOF
chmod +x "$sample/.kit/attack-setup.sh"

echo "one" >"$sample/version.txt"
tree_one="$(save_tree "$sample")"
echo "two" >"$sample/version.txt"
tree_two="$(save_tree "$sample")"

printf '#!/bin/sh\necho "the setup broke" >&2\nexit 1\n' >"$sample/.kit/attack-setup.sh"
tree_broken="$(save_tree "$sample")"

cat >"$sample/.kit/attack-setup.sh" <<'EOF'
#!/bin/sh
set -eu
docker network create kit-sample >/dev/null
echo "network kit-sample"
echo "target http://web:8000"
EOF
tree_silent="$(save_tree "$sample")"

cat >"$sample/.kit/attack-setup.sh" <<'EOF'
#!/bin/sh
set -eu
. ./.kit/values
docker run -d --name waiting "$base" sleep 3600 >/dev/null
docker wait waiting
EOF
tree_waiting="$(save_tree "$sample")"

rm "$sample/.kit/attack-setup.sh"
tree_no_setup="$(save_tree "$sample")"

# --- What `start` refuses before it makes a machine ---

refuses_arguments() {
  box "$@"
  expect_code 2 "arguments '$*'"
}
refuses_arguments
refuses_arguments attack
refuses_arguments start "$name" "$sample"
expect_free "wrong arguments"
pass "wrong arguments end with exit code 2"

system_path="/usr/bin:/bin:/usr/sbin:/sbin"
mkdir "$work/only-colima" "$work/only-docker" "$work/low-memory"
ln -s "$(command -v colima)" "$work/only-colima/colima"
ln -s "$(command -v docker)" "$work/only-docker/docker"
for folder in only-colima only-docker; do
  code=0
  PATH="$work/$folder:$system_path" sh "$script" start "$name" "$sample" "$tree_one" \
    >"$work/out" 2>"$work/err" </dev/null || code=$?
  expect_code 3 "a host with $folder"
  expect_free "a host with $folder"
done
pass "a host without Colima or without Docker is refused"

cat >"$work/low-memory/memory_pressure" <<'EOF'
#!/bin/sh
echo "The system has 17179869184 (1048576 pages with a page size of 16384)."
echo "System-wide memory free percentage: 1%"
EOF
chmod +x "$work/low-memory/memory_pressure"

start_with_low_memory() {
  code=0
  PATH="$work/low-memory:$PATH" sh "$script" start "$1" "$sample" "$tree_one" \
    >"$work/out" 2>"$work/err" </dev/null || code=$?
}
start_with_low_memory "$name"
expect_code 3 "too little memory"
expect_free "too little memory"
pass "a host with too little memory is refused"

box start "$name" "$sample" "$tree_no_setup"
expect_code 3 "no setup script"
expect_free "no setup script"
pass "a project without a setup script is refused"

secrets="$work/secrets"
mkdir -p "$secrets/.kit" "$secrets/config" "$secrets/web"
git -C "$secrets" init -q
echo "exit 1" >"$secrets/.kit/attack-setup.sh"
forbidden=(.env .env.staging server.pem server.key client.p12 client.pfx store.jks id_rsa id_ecdsa_work
  id_ed25519 .netrc .envrc .git-credentials .pypirc kubeconfig credentials credentials.json prod.tfvars
  prod.tfstate .npmrc "old key.pem" "nøkkel.pem")
for file in "${forbidden[@]}"; do
  echo "//registry.npmjs.org/:_authToken=test" >"$secrets/config/$file"
done
for file in .env.example .env.sample server.pem.template credentials.ts .npmrc; do
  echo "save-exact=true" >"$secrets/web/$file"
done
tree_secrets="$(save_tree "$secrets")"
echo "not in the tree" >"$secrets/web/.env"

box start "$name" "$secrets" "$tree_secrets"
expect_code 5 "files that can hold credentials"
for file in "${forbidden[@]}"; do
  count="$(awk -v path="config/$file" '
    substr($0, length($0) - length(path) + 1) == path { n++ } END { print n + 0 }' "$work/err")"
  [[ "$count" == 1 ]] || fail "expected one line that ends in config/$file, got $count"
done
! grep -q 'web/' "$work/err" || fail "start named a file that is fine, or that is not in the tree"
expect_free "files that can hold credentials"
pass "a tree with files that can hold credentials is refused, and each file is named"

# --- The first use ---

start_in_background "$tree_one"
SECONDS=0
while kill -0 "$start_job" 2>/dev/null; do
  [[ "$SECONDS" -lt 1200 ]] ||
    fail "start still runs after 20 minutes. Check that it does not wait for the background process of the setup"
  sleep 1
done
code=0
wait "$start_job" || code=$?
start_job=""
out="$(cat "$work/out")"
expect_code 0 "start"
folder="$(sed -n '1s/^folder //p' <<<"$out")"
[[ -d "$folder" && "$(basename "$folder")" == kit-attack.* ]] || fail "the first line of start names no folder: $out"
expect_line "network kit-sample" "start"
expect_line "target http://web:8000" "start"
start_out="$out"
expect_same_user_docker "after start"
pass "start ends while a background process of the setup still runs"
pass "start prints the folder and the lines of the setup, and leaves the Docker of the user alone"

size="$(colima list | awk -v profile="$profile" '$1 == profile { print $4, $5, $6 }')"
[[ "$size" == "2 4GiB 40GiB" ]] || fail "the machine has the size '$size', not '2 4GiB 40GiB'"
pass "the machine has the size that the user approved"

# The sample is only ready after a container reached the internet, so this start proves that too.
expect_listeners
for line in "machine to host closed" "machine to private closed" \
  "container to host closed" "container to private closed"; do
  expect_line "note $line" "the network of the setup"
done
pass "the setup reaches the internet, but not the host or a private network"

expect_line "note mounts 0" "folders of the host"
expect_line "note agent none" "keys of the host"
expect_line "note published open" "the port of the sample"
for address in 127.0.0.1 "$private_address"; do
  ! listens "$address" "$published_port" || fail "the port of the sample is open on $address of the host"
done
pass "the machine has no folder, no ssh agent and no port of the host"

images_one="$(machine_docker image ls --no-trunc --format '{{.Repository}} {{.ID}}' | grep -v '^kit-sample ' | sort)"

# --- What the script refuses while the machine is in use ---

box status
expect_code 0 "status"
grep -qxE "in use $name [0-9]+" <<<"$out" || fail "status is '$out', not 'in use $name <minutes>'"

echo "echo outside" >"$(dirname "$folder")/$name-outside.sh"
printf '#!/bin/sh\necho inside\n' >"$folder/inside.sh"
start_with_low_memory "$name-other"
expect_code 4 "a second start with too little memory"
box run "$name-other" inside.sh
expect_code 4 "run with the name of another use"
box stop "$name-other"
expect_code 4 "stop with the name of another use"
box delete
expect_code 4 "delete while the machine is in use"
box run "$name" "../$name-outside.sh"
rm "$(dirname "$folder")/$name-outside.sh"
expect_code 2 "a script outside the folder"
box run "$name" inside.sh
expect_code 0 "run after the refused commands"
[[ "$out" == "inside"$'\n'"exit 0" ]] || fail "run after the refused commands printed: $out"
pass "another use is refused with exit code 4, and the first use still works"

# --- What an attack reaches ---

gateway="$(sed -n 's/^note gateway //p' <<<"$start_out")"
machine_addresses="$(sed -n 's/^note machine \([0-9.]*\)$/\1/p' <<<"$start_out")"
[[ -n "$gateway" && -n "$machine_addresses" ]] || fail "the sample did not print its addresses: $start_out"
probes="(\"internet\", \"1.1.1.1\", 443), (\"host\", \"$gateway\", $host_port),"
probes+=" (\"private network\", \"$private_address\", $private_port),"
expected="target one"$'\n'"outside name closed"$'\n'"internet closed"$'\n'"host closed"$'\n'"private network closed"
for address in $machine_addresses; do
  probes+=" (\"machine $address\", \"$address\", 22),"
  expected+=$'\n'"machine $address closed"
done

cat >"$folder/reach.sh" <<EOF
#!/bin/sh
python3 - <<'PY'
import socket
import urllib.request


def get(path):
    return urllib.request.urlopen("http://web:8000" + path, timeout=10).read().decode().strip()


print("target", get("/version"))
answers = int(get("/answers"))
try:
    socket.getaddrinfo("www.iana.org", 443)
    print("outside name open")
except OSError:
    print("outside name closed")
for label, address, port in [$probes]:
    try:
        socket.create_connection((address, port), 5).close()
        print(label, "open")
    except OSError:
        print(label, "closed")
print("old connection", "open" if int(get("/answers")) > answers else "closed")
PY
EOF
cp "$folder/reach.sh" "$work/reach.sh"

expect_listeners
box run "$name" reach.sh
expect_listeners
expect_code 0 "run"
[[ "$out" == "$expected"$'\n'"old connection closed"$'\n'"exit 0" ]] ||
  fail "an attack must reach the sample only. Expected:"$'\n'"$expected"$'\n'"Got:"$'\n'"$out"
pass "an attack reaches the sample, and not the internet, an outside name, the machine, the host or a private network"

cat >"$folder/tools.sh" <<'EOF'
#!/bin/sh
for tool in curl node python3 psql; do
  command -v "$tool" >/dev/null || echo "no $tool"
done
! touch /changed 2>/dev/null || echo "the file system is writable"
[ ! -e /tmp/changed ] || echo "a file of an earlier run is there"
echo x >/tmp/changed || echo "/tmp is not writable"
grep -q ' /tmp tmpfs ' /proc/mounts || echo "/tmp is not in memory"
grep -q '^CapEff:[[:space:]]*0*$' /proc/self/status || echo "the script has capabilities"
[ "$(cat /sys/fs/cgroup/memory.max)" != max ] || echo "no limit on memory"
[ "$(cat /sys/fs/cgroup/pids.max)" != max ] || echo "no limit on processes"
printf 'the end'
exit 3
EOF
for turn in first second; do
  box run "$name" tools.sh
  expect_code 0 "the $turn run of a script that fails"
  [[ "$out" == "the end"$'\n'"exit 3" ]] || fail "the $turn run of a script that fails printed: $out"
done
pass "an attack script has its tools and its limits, and run prints its output and its exit code"

printf '#!/bin/sh\necho started\nsleep 3600\n' >"$folder/slow.sh"
containers="$(machine_docker ps -q | sort)"
SECONDS=0
box run "$name" slow.sh
took="$SECONDS"
expect_code 0 "a script that is too slow"
[[ "$out" == "started"$'\n'"exit timeout" ]] || fail "a script that is too slow printed: $out"
[[ "$took" -ge 290 && "$took" -le 360 ]] || fail "a script that is too slow stopped after $took seconds, not 300"
[[ "$(machine_docker ps -q | sort)" == "$containers" ]] || fail "the container of the slow script still runs"
box status
age="${out##* }"
[[ "$age" -ge 5 && "$age" -lt 60 ]] || fail "status must give the age in minutes, but it is: $out"
pass "a script stops at the time limit"

# --- After a restart by hand ---

colima stop --profile "$profile" >"$work/err" 2>&1 || fail "colima could not stop the machine by hand"
start_by_hand
wait_for "the sample after the restart" machine_docker exec web python3 /ready.py
expect_listeners
open="$(machine_docker run --rm -i --network kit-sample "$base" sh <"$work/reach.sh" | sed '$d')"
[[ "$open" == "${expected// closed/ open}" ]] ||
  fail "without the rules, the same script must reach everything, or it proves nothing. Got:"$'\n'"$open"
pass "without the rules, the same attack reaches everything"

box run "$name" inside.sh
expect_code 7 "run after a restart by hand"
[[ -z "$out" ]] || fail "run after a restart by hand still ran the script: $out"
pass "run refuses when the rules are gone"

colima stop --profile "$profile" >"$work/err" 2>&1 || fail "colima could not stop the machine by hand"
box start "$name-other" "$sample" "$tree_two"
expect_code 4 "start after a reboot"
box stop "$name"
expect_code 0 "stop after a reboot"
by_hand=""
expect_free "stop after a reboot"
[[ ! -e "$folder" ]] || fail "stop left the folder $folder"
pass "after a reboot, the machine is still in use until stop removes it"

# --- The second use, with changed code ---

box start "$name" "$sample" "$tree_two"
expect_code 0 "the second start"
expect_line "note left 0 0 0" "containers, volumes and built images of the first use"
expect_line "note base kept" "the downloaded image"
images_two="$(machine_docker image ls --no-trunc --format '{{.Repository}} {{.ID}}' | grep -v '^kit-sample ' | sort)"
[[ "$images_one" == "$images_two" ]] ||
  fail "the second start changed the images. Before:"$'\n'"$images_one"$'\n'"After:"$'\n'"$images_two"
folder="$(sed -n '1s/^folder //p' <<<"$out")"
printf '#!/bin/sh\ncurl -s http://web:8000/version\n' >"$folder/version.sh"
box run "$name" version.sh
[[ "$out" == "two"$'\n'"exit 0" ]] || fail "after a change of the code, the sample answers: $out"
pass "a new start downloads no image again, and runs the new code"

box stop "$name"
expect_code 0 "stop"
expect_free "stop"
[[ ! -e "$folder" ]] || fail "stop left the folder $folder"
start_by_hand
[[ -z "$(machine_docker image ls -q kit-sample)" ]] || fail "stop left the built image on the disk"
[[ -z "$(machine_docker ps -aq)" ]] || fail "stop left a container on the disk"
[[ -z "$(machine_docker volume ls -q)" ]] || fail "stop left a volume on the disk"
cache="$(machine_docker system df --format '{{.Type}}:{{.TotalCount}}' | sed -n 's/^Build Cache://p')"
[[ "$cache" == 0 ]] || fail "stop left a build cache on the disk: '$cache'"
remove_by_hand
pass "stop removes the machine, and leaves nothing of the project on the disk"

# --- A start that does not succeed ---

box start "$name" "$sample" "$tree_broken"
expect_code 6 "a setup that fails"
expect_free "a setup that fails"
pass "a setup that fails ends with exit code 6 and leaves no machine"

box start "$name" "$sample" "$tree_silent"
expect_code 7 "a target that does not answer"
expect_free "a target that does not answer"
pass "a target that does not answer ends with exit code 7 and leaves no machine"

setup_waits() {
  kill -0 "$start_job" 2>/dev/null || fail "start ended before the test could interrupt it"
  [[ -n "$(machine_docker ps -q --filter name=waiting 2>/dev/null)" ]]
}
start_in_background "$tree_waiting"
wait_for "the setup that waits" setup_waits
kill -INT -- "-$start_job"
code=0
wait "$start_job" || code=$?
start_job=""
[[ "$code" != 0 ]] || fail "an interrupted start ended with exit code 0"
expect_free "an interrupted start"
pass "an interrupted start leaves no machine"

# --- At the end ---

expect_same_user_docker "at the end"
[[ "$(pgrep -x nc | sort || true)" == "$nc_before" ]] || fail "the script left a port open on the host"
pass "the Docker of the user is the same as before, and no port stays open"

if [[ -n "$had_disk" ]]; then
  echo "not tested: delete, because the image disk was there before this test"
else
  [[ -e "$disk" ]] || fail "the image disk is not at $disk"
  box delete
  expect_code 0 "delete"
  [[ ! -e "$disk" ]] || fail "delete left the image disk $disk"
  pass "delete removes the image disk"
fi

echo "attack-box: ok"
