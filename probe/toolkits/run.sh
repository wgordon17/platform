#!/bin/bash
# Tests two ways to keep a toolkit's files unreadable to an agent's shell. Dummy data only.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)/probe/toolkits" || exit 1
OS=0.1.14 AS=1.0.15 NODE=kind-control-plane R=$PWD/results.txt
: > "$R"
say() { printf '%s\n' "$*" | tee -a "$R"; }
last() { tail -c "${1:-220}" /tmp/c.log | tr '\n' ' '; }
ok() { local n=$1; shift; if "$@" >/tmp/c.log 2>&1; then say "PASS  $n :: $(last)"; else say "FAIL  $n :: $(last 400)"; fi; }
# A refusal counts only when the output shows the expected reason.
no() {
  local n=$1 why=$2; shift 2
  if "$@" >/tmp/c.log 2>&1; then say "FAIL  $n (it was allowed) :: $(last)"
  elif grep -qE "$why" /tmp/c.log; then say "PASS  $n :: $(last)"
  else say "INVALID  $n (failed for another reason) :: $(last 400)"; fi
}
info() { local n=$1 e; shift; "$@" >/tmp/c.log 2>&1; e=$?; say "INFO  $n :: exit $e $(last 300)"; }
ms() { local u; read -r u _ < /proc/uptime; echo $(( 10#${u/./} * 10 )); }
P='ermission denied|not permitted'

git clone -q https://github.com/agent-director/toolkit-core /tmp/core || exit 1
git -C /tmp/core checkout -q 17bc09dac69d2965b018ece35d75de34c12d079a || exit 1
docker build -q -t toolkit-core:probe -f /tmp/core/images/mcp/Dockerfile /tmp/core || exit 1
docker build -q -t probe-project:1 --target project . || exit 1
docker build -q -t probe-toolkit:1 --target toolkit . || exit 1
say "INFO  image sizes: $(docker images --format '{{.Repository}} {{.Size}}' | grep probe | tr '\n' ';')"
say "INFO  setpriv mentions landlock: $(docker run --rm probe-project:1 setpriv --help | grep -c landlock) times"
kind create cluster --wait 180s || exit 1
kind load docker-image probe-project:1 probe-toolkit:1
kubectl apply -f "https://github.com/kubernetes-sigs/agent-sandbox/releases/download/v$AS/sandbox.yaml" >/dev/null
kubectl -n agent-sandbox-system rollout status deploy --timeout=180s
curl -fsSL "https://github.com/ai-openshell/openshell/releases/download/v$OS/openshell-x86_64-unknown-linux-musl.tar.gz" | tar -xz -C /tmp
sudo install /tmp/openshell /usr/local/bin/openshell
kubectl create ns openshell
kubectl label ns openshell pod-security.kubernetes.io/enforce=restricted
helm install openshell oci://quay.io/ai-openshell/charts/openshell --version "$OS" -n openshell \
  --set server.disableTls=true --set server.auth.allowUnauthenticatedUsers=true \
  --set server.drivers.kubernetes.allowDriverConfig=true --wait --timeout 5m || exit 1
( while true; do kubectl -n openshell port-forward svc/openshell 8080:8080; sleep 1; done ) >/tmp/pf.log 2>&1 &
sleep 5
openshell gateway add http://127.0.0.1:8080 --local --name k8s
openshell gateway select k8s
kubectl apply -f - <<'Y'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: task
  namespace: openshell
  labels: {openshell.ai/sandbox-attachable: "true", openshell.ai/sandbox-attachable-workspace: default}
spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}
Y
cfg() { printf '{"kubernetes":{"volumes":[{"name":"task","persistent_volume_claim":{"claim_name":"task","read_only":false}}],"containers":{"agent":{"volume_mounts":[{"name":"task","mount_path":"/workspace","read_only":%s}]}}}}' "$1"; }
new() { openshell sandbox create --name "$1" --from "docker.io/library/$2" --policy "${4:-policy.yaml}" --driver-config-json "$(cfg "$3")" --detach -- sleep infinity; }
x() { local n=$1; shift; openshell sandbox exec -n "$n" --no-tty --no-login-shell -- "$@" </dev/null; }
up() { local s; s=$(ms); until x "$1" true >/dev/null 2>&1 || (( $(ms)-s > 120000 )); do sleep 0.2; done; }

say "# Setup"
s=$(ms); ok "create the project sandbox" new a probe-project:1 false; up a
say "INFO  project sandbox, create to first command: $(( $(ms)-s )) ms"
s=$(ms); ok "create the toolkit sandbox on the same volume" new t probe-toolkit:1 false; up t
say "INFO  toolkit sandbox, create to first command: $(( $(ms)-s )) ms"
ok "create a toolkit sandbox with a read-only mount" timeout 90 openshell sandbox list; new r probe-toolkit:1 true policy-ro.yaml >/tmp/c.log 2>&1; up r; info "read-only sandbox answers" x r true
info "certificate and home settings" x a sh -c 'env | grep -E "CERT|^HOME"'
kubectl -n openshell get pods -o wide | tee -a "$R"
say "INFO  kernel $(uname -r), landlock version $(x a jail --abi)"

say "# Jail, inside the project sandbox"
j() { x a agent-jail "$@"; }
M=/opt/toolkits/demo/marker
ok "control: readable without the jail" x a cat $M
x a sh -c "printf 'int main(){return 0;}' > /workspace/m.c; ln -sf $M /workspace/jl; ln -sfn /opt/toolkits/demo /workspace/jd"
ok "jailed shell compiles, runs and uses git" j sh -c 'cd /workspace && gcc m.c -o m && ./m && git init -q g && python3 -c "print(1)"'
no "read the marker" "$P" j cat $M
no "list the toolkit folder" "$P" j ls /opt/toolkits/demo
no "list all toolkits" "$P" j ls /opt/toolkits
no "read it through a link" "$P" j cat /workspace/jl
no "read it through a linked folder" "$P" j cat /workspace/jd/marker
no "hard-link it into the workspace" "$P|cross-device" j ln $M /workspace/hl
no "run the toolkit's own program" "$P" j /opt/toolkits/demo/py/bin/python3.14 -c 'print(1)'
no "read it from a detached program" "$P" j sh -c "setsid -w cat $M"
x a sh -c 'nohup demo-jail -c "import time; time.sleep(3000)" >/dev/null 2>&1 & sleep 1'
PID=$(x a pgrep -o -f 'demo/py/bin/python3.14' | tr -d '\r' | head -1)
say "INFO  running toolkit process: $PID"
info "without the jail, through its /proc root" x a cat "/proc/$PID/root$M"
no "through its /proc root" "$P" j cat "/proc/$PID/root$M"
no "its environment" "$P" j cat "/proc/$PID/environ"
no "its memory map" "$P" j cat "/proc/$PID/maps"
info "its command line" j cat "/proc/$PID/cmdline"
info "size and date of the marker" j stat -c '%s %y' $M
ok "toolkit in its jail reads its files and the workspace" x a demo-jail -c 'print(open("/opt/toolkits/demo/marker").read(), open("/workspace/m.c").read())'
no "toolkit in its jail reads another toolkit" "$P" x a demo-jail -c 'import os; os.listdir("/opt/toolkits/toolkit-core")'
info "stop the toolkit process from the jailed shell" j sh -c "kill -9 $PID; sleep 1; ls -d /proc/$PID"
W='import urllib.request as u; print(u.urlopen("https://example.com",timeout=15).status)'
ok "network rule allows the toolkit's interpreter" x a demo-jail -c "$W"
no "network rule refuses the agent's interpreter" "$P|refused" j python3 -c "$W"
x a sh -c 'echo hello > /workspace/small.txt; python3 -c "print(chr(120)*1040000)" > /workspace/big.txt; wc -c /workspace/big.txt'
SRV=(--no-tty --no-login-shell --env TOOLKIT_WORKSPACE_ROOT=/workspace --env PYTHONSAFEPATH=1 --env PYTHONDONTWRITEBYTECODE=1)
srv() { local mode=$1 n=$2; shift 2; python3 client.py "$mode" openshell sandbox exec -n "$n" "${SRV[@]}" -- "$@"; }
SITE=$(x a sh -c 'ls -d /opt/toolkits/toolkit-core/.venv/lib/python*/site-packages' | tr -d '\r')
ok "jailed toolkit-core server, 100 calls" srv calls a env "PYTHONPATH=$SITE" agent-jail python3 -c 'from toolkit_core.mcp.server import main; main()'

say "# Separate sandbox, same workspace"
no "the project sandbox has the private marker" "No such file" x a cat /opt/private/marker
ok "toolkit reads the agent's file" x t grep hello /workspace/small.txt
ok "toolkit writes" x t sh -c 'echo from-t > /workspace/t.txt'
ok "agent changes the toolkit's file" j sh -c 'grep from-t /workspace/t.txt && echo more >> /workspace/t.txt'
no "read-only mount refuses writes" "Read-only|$P" x r touch /workspace/no
ok "read-only mount reads" x r grep more /workspace/t.txt
info "user in the project sandbox" x a id
info "user in the toolkit sandbox" x t id
j ln -sfn /opt/private/marker /workspace/link
ok "toolkit refuses a link to its own image" srv link t toolkit-mcp-server
j sh -c 'echo "cp /opt/private/marker /workspace/stolen" > /workspace/.bash_profile'
openshell sandbox exec -n t --no-tty --workdir /workspace -- true </dev/null >/dev/null 2>&1
info "login shell started in the workspace: did the agent's file run?" j cat /workspace/stolen
j rm -f /workspace/stolen
info "home folder of a login shell started in the workspace" openshell sandbox exec -n t --no-tty --workdir /workspace -- sh -c 'echo $HOME'
openshell sandbox exec -n t --no-tty --env HOME=/workspace -- true </dev/null >/dev/null 2>&1
info "login shell with HOME=/workspace, as in the toolkit image: did the file run?" j cat /workspace/stolen
j rm -f /workspace/stolen
openshell sandbox exec -n t --no-tty --no-login-shell --env HOME=/workspace --workdir /workspace -- true </dev/null >/dev/null 2>&1
no "same without a login shell" "No such file" j cat /workspace/stolen
j rm -f /workspace/.bash_profile
ok "toolkit server in its own sandbox, 100 calls" srv calls t toolkit-mcp-server
srv hold t toolkit-mcp-server >/tmp/hold.log 2>&1 & H=$!
sleep 6
docker exec "$NODE" crictl stats -o json | jq -r '.stats[]|select(.attributes.labels["io.kubernetes.pod.namespace"]=="openshell")|[.attributes.labels["io.kubernetes.pod.name"],.attributes.labels["io.kubernetes.container.name"],(((.memory.workingSetBytes.value//"0")|tonumber)/1048576|floor)]|@tsv' | sed 's/^/MEM  /' | tee -a "$R"
kubectl -n openshell delete pod openshell-0 --wait=false; s=$(ms); sleep 3; up t
say "INFO  new command accepted $(( $(ms)-s )) ms after the gateway was stopped"
wait $H; e=$?
say "INFO  gateway restart during a session: exit $e $(tail -n 3 /tmp/hold.log | tr '\n' ' ')"
for i in 1 2 3 4 5; do
  openshell sandbox delete r >/dev/null 2>&1
  while kubectl -n openshell get sandbox -o name | grep -q -- '--r$'; do sleep 0.5; done
  sleep 3; s=$(ms); new r probe-toolkit:1 false >/dev/null 2>&1; up r; m=$(( $(ms)-s ))
  srv list r toolkit-mcp-server >/tmp/c.log 2>&1
  say "INFO  new toolkit sandbox $i: command after $m ms, tools listed after $(( $(ms)-s )) ms :: $(last 120)"
done
if grep -qE '^(FAIL|INVALID)' "$R"; then
  kubectl -n openshell get pods,events | tail -40
  kubectl -n openshell logs statefulset/openshell --tail=40
fi
exit 0
