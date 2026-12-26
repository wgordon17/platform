#!/bin/bash
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 1
. probe/sandbox/lib.sh
OS=0.1.14 AS=1.0.15 NODE=kind-control-plane
say "# OpenShell $OS on Agent Sandbox $AS"
docker build -q -t probe-work:1 probe/sandbox || exit 1
kind create cluster --wait 180s || exit 1
kind load docker-image probe-work:1
kubectl version | tee -a "$R"
kubectl apply -f "https://github.com/kubernetes-sigs/agent-sandbox/releases/download/v$AS/sandbox.yaml" >/dev/null
kubectl -n agent-sandbox-system rollout status deploy --timeout=180s
curl -fsSL "https://github.com/ai-openshell/openshell/releases/download/v$OS/openshell-x86_64-unknown-linux-musl.tar.gz" | tar -xz -C /tmp
sudo install /tmp/openshell /usr/local/bin/openshell
kubectl create ns openshell
# Restricted Pod Security stands in for OpenShift's restricted-v2 here. It is not the same check.
kubectl label ns openshell pod-security.kubernetes.io/enforce=restricted
helm install openshell oci://quay.io/ai-openshell/charts/openshell --version "$OS" -n openshell \
  --set server.disableTls=true --set server.auth.allowUnauthenticatedUsers=true --wait --timeout 5m \
  || kubectl -n openshell get pods,events
kubectl -n openshell port-forward svc/openshell 8080:8080 >/tmp/pf.log 2>&1 &
sleep 5
openshell gateway add http://127.0.0.1:8080 --local --name k8s
openshell gateway select k8s
check "gateway answers" openshell status

new() { local n=$1; shift; openshell sandbox create --name "$n" --from docker.io/library/probe-work:1 --detach "$@" -- sleep infinity; }
x() { local n=$1; shift; openshell sandbox exec -n "$n" --no-tty --no-login-shell -- "$@"; }

s=$(ms)
check "create sandbox" new a --cpu 2 --memory 3Gi
until x a true >/dev/null 2>&1 || (( $(ms)-s > 180000 )); do sleep 0.3; done
say "INFO  first create to first command: $(( $(ms)-s )) ms"
kubectl -n openshell get pods -o wide | tee -a "$R"
kubectl -n openshell get pod -o json | jq -c '.items[]|{n:.metadata.name,sc:[.spec.containers[]|{n:.name,s:.securityContext}]}' | tee -a "$R"
x a id | tee -a "$R"

say "## Network and files"
deny "network blocked by default" x a curl -sS -m 10 https://example.com -o /dev/null
deny "cannot reach the Kubernetes API" x a curl -sSk -m 10 https://10.96.0.1/version
deny "direct IP blocked, bypassing proxy settings" x a env -u HTTPS_PROXY -u https_proxy curl -sS -m 10 --noproxy '*' https://1.1.1.1 -o /dev/null
deny "system files not writable" x a touch /usr/x
check "allow one host" openshell policy update a --rule-name ex --binary /usr/bin/curl --add-endpoint example.com:443:read-only:rest:enforce --wait
check "allowed host works" x a curl -fsS -m 20 https://example.com -o /dev/null
deny "write method refused on a read-only rule" x a curl -fsS -m 20 -X POST https://example.com -o /dev/null
deny "another program refused on the same host" x a python3 -c 'import urllib.request as u; u.urlopen("https://example.com",timeout=10).read()'

say "## Credentials (dummy value)"
cat > /tmp/p.yaml <<'P'
id: echo
display_name: Echo
credentials:
  - {name: api_token, env_vars: [ECHO_TOKEN], required: true, auth_style: bearer, header_name: Authorization}
endpoints:
  - {host: postman-echo.com, port: 443, protocol: rest, access: read-only, enforcement: enforce}
binaries: [/usr/bin/curl]
P
check "credential profile imports" openshell profile import -f /tmp/p.yaml
MARK="probe-$RANDOM-$RANDOM"
export ECHO_TOKEN=$MARK
check "credential stored" openshell provider create --name e --type echo --credential ECHO_TOKEN
check "sandbox with credential" new b --provider e
sleep 5
check "second sandbox answers" x b true
deny "real value visible in the sandbox environment" x b sh -c "env | grep $MARK"
check "real value added on the way out" x b sh -c 'curl -fsS -m 20 -H "Authorization: Bearer $ECHO_TOKEN" https://postman-echo.com/get | grep '"$MARK"

say "## Work inside the sandbox (ms)"
for r in 1 2 3; do x a work.sh /sandbox/w 2>\&1; done | awk 'NF==2 \&\& $2 ~ /^[0-9]+$/ {if(!($1 in v)) o[++k]=$1; v[$1]=v[$1]" "$2; next} {print} END{for(i=1;i<=k;i++) print o[i] ":" v[o[i]]}' | tee -a "$R"
say "## Work in a plain container, same node (ms)"
kubectl run plain --image=docker.io/library/probe-work:1 --overrides='{"spec":{"containers":[{"name":"plain","image":"docker.io/library/probe-work:1","imagePullPolicy":"IfNotPresent","command":["sleep","infinity"],"resources":{"requests":{"cpu":"100m","memory":"256Mi"},"limits":{"cpu":"2","memory":"3Gi"}}}]}}'
kubectl wait pod/plain --for=condition=Ready --timeout=60s
for r in 1 2 3; do kubectl exec plain -- work.sh /tmp/w 2>\&1; done | awk 'NF==2 \&\& $2 ~ /^[0-9]+$/ {if(!($1 in v)) o[++k]=$1; v[$1]=v[$1]" "$2; next} {print} END{for(i=1;i<=k;i++) print o[i] ":" v[o[i]]}' | tee -a "$R"
kubectl delete pod plain --now

say "## Memory (MiB working set)"
for i in c d e; do new $i; done
sleep 20
mem openshell | tee -a "$R"

say "## Stop and start"
x a sh -c 'rm -rf /sandbox/w; echo keep > /sandbox/keep; nohup sleep 99999 >/dev/null 2>&1 &'
: > /tmp/st; : > /tmp/sp
for i in $(seq 10); do
  s=$(ms)
  openshell sandbox stop a >/tmp/o 2>&1 || cat /tmp/o
  while x a true >/dev/null 2>&1 && (( $(ms)-s < 90000 )); do sleep 0.3; done
  echo $(( $(ms)-s )) >> /tmp/sp
  sleep 5; s=$(ms)
  openshell sandbox start a >/tmp/o 2>&1 || cat /tmp/o
  until x a true >/dev/null 2>&1 || (( $(ms)-s > 120000 )); do sleep 0.2; done
  if ! x a true >/dev/null 2>&1; then
    say "FAIL  restart $i did not come back"
    kubectl -n openshell get pods -o wide | tee -a "$R"
    kubectl -n openshell describe pod default--a | sed -n '/^Conditions/,/^Volumes/p;/^Events/,$p' | tee -a "$R"
    kubectl describe node | sed -n '/^Allocated/,/^Events/p' | tee -a "$R"
    kubectl -n openshell logs -l openshell.ai/component=supervisor --tail=40
    break
  fi
  echo $(( $(ms)-s )) >> /tmp/st
done
say "INFO  stop: $(stats < /tmp/sp)"
say "INFO  start to first command: $(stats < /tmp/st)"
check "files kept after stop and start" x a grep keep /sandbox/keep
deny "background program still running after stop and start" x a pgrep -f 'sleep 9999[9]'
check "suspend with memory" openshell sandbox suspend a

say "## Disconnect during a command"
timeout 3 openshell sandbox exec -n b --no-tty --no-login-shell -- sh -c 'sleep 8; echo done > /sandbox/after' >/dev/null 2>&1
sleep 10
check "command finished after the client left" x b cat /sandbox/after

say "## Controller off"
kubectl -n agent-sandbox-system scale deploy --all --replicas=0 >/dev/null
sleep 5
check "running sandbox still answers" x b true
kubectl -n agent-sandbox-system scale deploy --all --replicas=1 >/dev/null

check "delete" openshell sandbox delete a b c d e
sleep 30
say "INFO  objects left: $(kubectl -n openshell get sandbox,pod,pvc,svc -o name | tr '\n' ' ')"
say "## What the platform itself uses (MiB)"
for n in openshell agent-sandbox-system; do mem $n | tee -a "$R"; done
say "## NetworkPolicies"
kubectl -n openshell get networkpolicy -o json | jq -c '.items[]|{n:.metadata.name,s:.spec}' | tee -a "$R"
if grep -q '^FAIL' "$R"; then kubectl -n openshell get pods,events | tail -40; kubectl -n openshell logs statefulset/openshell --tail=60; fi
exit 0
