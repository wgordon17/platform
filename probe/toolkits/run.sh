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

say "# Diagnosis"
new t probe-toolkit:1 false >/dev/null 2>&1; up t
new r probe-toolkit:1 true policy-ro.yaml >/tmp/r.log 2>&1 &
sleep 45
kubectl -n openshell get pods -o wide | tee -a "$R"
kubectl -n openshell get pod default--r -o json | jq -c '.spec|{v:.volumes,m:[.containers[].volumeMounts]}' | tee -a "$R"
kubectl -n openshell logs default--r --all-containers --tail=40 2>&1 | cut -c1-700 | tee -a "$R"
for n in $(kubectl -n openshell get pods --sort-by=.metadata.creationTimestamp -o name | grep supervisor | tail -1); do kubectl -n openshell logs "$n" --tail=40 2>&1 | cut -c1-700 | tee -a "$R"; done
openshell logs r 2>&1 | tail -20 | cut -c1-500 | tee -a "$R"
say "# Login shell"
x t sh -c 'echo "echo PROFILE-RAN; touch /workspace/ran" > /workspace/.bash_profile'
info "file written" x t cat /workspace/.bash_profile
info "HOME=/workspace, login shell" openshell sandbox exec -n t --no-tty --env HOME=/workspace -- sh -c 'echo "home $HOME"; ls /workspace/ran'
info "HOME=/workspace, no login shell" x t sh -c 'rm -f /workspace/ran'
info "again without a login shell" openshell sandbox exec -n t --no-tty --no-login-shell --env HOME=/workspace -- sh -c 'echo "home $HOME"; ls /workspace/ran'
exit 0
