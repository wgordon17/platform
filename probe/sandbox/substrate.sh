#!/bin/bash
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 1
. probe/sandbox/lib.sh
V=v1.1.0 NODE=kind-control-plane A=probe IMG=ghcr.io/agent-substrate/substrate
say "# Agent Substrate $V, $CLASS"
git clone -q --depth 1 -b $V https://github.com/agent-substrate/substrate /tmp/s || exit 1
( cd /tmp/s && hack/create-kind-cluster.sh ) || exit 1
kubectl version | tee -a "$R"
export ATE_INSTALL_KIND=true
( cd /tmp/s && go build -o /tmp/ate-setup ./cmd/ate-setup && go build -o /tmp/kubectl-ate ./cmd/kubectl-ate ) || exit 1
sudo install /tmp/kubectl-ate /usr/local/bin/
s=$(ms)
if ! ( cd /tmp/s && /tmp/ate-setup deploy ate-system --image-repo $IMG --image-tag $V --credential-provider='{"name":"k8s.io"}' \
    --ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/ate-system/sa/atenet-client ) > install.log 2>&1; then
  tail -60 install.log; say "FAIL  install :: $(tail -c 300 install.log | tr '\n' ' ')"; kubectl get pods -A; exit 0
fi
say "PASS  install, $(( ($(ms)-s)/1000 )) s"
docker build -q -t localhost:5001/probe-work:1 probe/sandbox && docker push -q localhost:5001/probe-work:1
D=$(docker inspect --format '{{index .RepoDigests 0}}' localhost:5001/probe-work:1)
kubectl create ns probe
kubectl apply -f - <<P
apiVersion: ate.dev/v1
kind: WorkerPool
metadata: {name: probe, namespace: probe, labels: {workload: probe}}
spec:
  replicas: 2
  workerImage: $IMG/ateworker-$CLASS:$V
  sandboxClasses: [{name: $CLASS}]
  template: {resources: {limits: {cpu: "3", memory: 4Gi}, requests: {cpu: 200m, memory: 1Gi}}}
P
kubectl ate create atespace $A
cat > t.yaml <<P
metadata: {atespace: $A, name: work}
workerSelector: {matchLabels: {workload: probe}}
containers:
- name: w
  image: $D
  wakeupProbe: {httpGet: {path: /readyz, port: 80}, timeoutSeconds: 60}
resources: {limits: {cpuMillicores: 2000, memoryBytes: 3221225472}}
snapshotConfig: {preferredFidelity: SNAPSHOT_FIDELITY_MEMORY}
P
check "template" kubectl ate create actor-template -f t.yaml
kubectl -n probe rollout status deploy --timeout=300s
kubectl -n probe get pods -o wide | tee -a "$R"
kubectl -n probe get pod -o json | jq -c '.items[0].spec.containers[0].securityContext, .items[0].spec.securityContext' | tee -a "$R"
sleep 90
kubectl ate get actor-template work -a $A -o yaml | tail -20 | tee -a "$R"
say "INFO  worker memory with no sandbox (MiB):"
mem probe | tee -a "$R"

NEXT=8100
declare -A PORT
new() {
  kubectl ate create actor "$1" -a $A --template work "${@:2}" || return 1
  NEXT=$((NEXT+1)); PORT[$1]=$NEXT
  kubectl ate proxy actor "$1" "$NEXT:80" -a $A >"/tmp/px-$1.log" 2>&1 &
  sleep 2
}
x() {
  local n=$1 b r; shift
  b=$(jq -nc '{Command:$ARGS.positional}' --args -- "$@")
  r=$(curl -sS -m 600 -d "$b" "http://127.0.0.1:${PORT[$n]}/process") || return 1
  jq -e 'has("code")' >/dev/null 2>&1 <<<"$r" || { echo "$r"; return 1; }
  jq -rj .out <<<"$r"
  return "$(jq '.code|if . < 0 then 1 else . end' <<<"$r")"
}
if new a >/tmp/check.log 2>&1; then say "PASS  create"; else say "FAIL  create :: $(tail -c 300 /tmp/check.log)"; fi
s=$(ms)
until x a true >/dev/null 2>&1 || (( $(ms)-s > 180000 )); do sleep 0.2; done
say "INFO  first wake to first command: $(( $(ms)-s )) ms"
x a uname -a | tee -a "$R"
x a id | tee -a "$R"

say "## Network"
deny "network blocked by default" x a curl -sS -m 10 http://example.com -o /dev/null
deny "cannot reach the Kubernetes API" x a curl -sSk -m 10 https://10.96.0.1/version
deny "direct IP blocked" x a curl -fsS -m 10 http://1.1.1.1 -o /dev/null

say "## Credentials (dummy value)"
MARK="probe-$RANDOM-$RANDOM"
kubectl -n probe create secret generic echo --from-literal=token="$MARK"
kubectl -n ate-system create configmap k8s-credential-provider-namespace-policy \
  --from-literal=namespace-policy.yaml="$(printf 'policies:\n- atespace: %s\n  allowedNamespaces:\n  - probe\n' $A)" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n ate-system rollout restart deploy/k8s-credential-provider
kubectl -n ate-system rollout status deploy/k8s-credential-provider --timeout=120s
cat > e.yaml <<'Y'
rules:
- http:
    hostnames: ["example.com"]
- http:
    hostnames: ["postman-echo.com"]
    effects:
      replaceHeaders:
      - {header: X-Probe, credentialUri: "ate-secret://k8s.io/default/probe/echo/token"}
Y
check "egress policy" kubectl ate create egress-policy a -a $A -f e.yaml
sleep 15
check "allowed host works" x a curl -fsS -m 20 http://example.com -o /dev/null
deny "other host still refused" x a curl -fsS -m 20 http://example.org -o /dev/null
check "real value added on the way out" x a sh -c 'curl -sS -m 20 -H "X-Probe: none" http://postman-echo.com/get | tee /tmp/r | grep '"$MARK"' || { cat /tmp/r; exit 1; }'
deny "real value visible in the sandbox environment" x a sh -c "env | grep $MARK"

say "## Work inside the sandbox (ms)"
for r in 1 2 3; do x a work.sh /tmp/w 2>\&1; done | awk 'NF==2 \&\& $2 ~ /^[0-9]+$/ {if(!($1 in v)) o[++k]=$1; v[$1]=v[$1]" "$2; next} {print} END{for(i=1;i<=k;i++) print o[i] ":" v[o[i]]}' | tee -a "$R"
say "## Work on the sandbox disk instead of its temporary folder (ms)"
for r in 1 2 3; do x a work.sh /home/node/w 2>\&1; done | awk 'NF==2 \&\& $2 ~ /^[0-9]+$/ {if(!($1 in v)) o[++k]=$1; v[$1]=v[$1]" "$2; next} {print} END{for(i=1;i<=k;i++) print o[i] ":" v[o[i]]}' | tee -a "$R"
say "INFO  worker memory after work, one sandbox (MiB):"
mem probe | tee -a "$R"
say "## Work in a plain container, same node (ms)"
kubectl run plain --image="$D" --overrides="{\"spec\":{\"containers\":[{\"name\":\"plain\",\"image\":\"$D\",\"command\":[\"sleep\",\"infinity\"],\"resources\":{\"requests\":{\"cpu\":\"100m\",\"memory\":\"256Mi\"},\"limits\":{\"cpu\":\"2\",\"memory\":\"3Gi\"}}}]}}"
kubectl wait pod/plain --for=condition=Ready --timeout=180s
for r in 1 2 3; do kubectl exec plain -- work.sh /tmp/w 2>\&1; done | awk 'NF==2 \&\& $2 ~ /^[0-9]+$/ {if(!($1 in v)) o[++k]=$1; v[$1]=v[$1]" "$2; next} {print} END{for(i=1;i<=k;i++) print o[i] ":" v[o[i]]}' | tee -a "$R"
kubectl delete pod plain --now

say "## Pause and wake, with a program running"
x a sh -c 'rm -rf /tmp/w /home/node/w; echo keep > /home/node/keep; nohup sh -c "i=0; while true; do i=\$((i+1)); echo \$i > /tmp/count; sleep 0.2; done" >/dev/null 2>&1 & echo $! > /tmp/pid'
sleep 3
before=$(x a cat /tmp/count); pid=$(x a cat /tmp/pid)
: > /tmp/sp; : > /tmp/st
for i in $(seq 10); do
  s=$(ms); kubectl ate suspend actor a -a $A >/tmp/o 2>&1 || cat /tmp/o; echo $(( $(ms)-s )) >> /tmp/sp
  sleep 3
  s=$(ms); x a true >/tmp/o 2>&1 || cat /tmp/o; echo $(( $(ms)-s )) >> /tmp/st
done
say "INFO  pause: $(stats < /tmp/sp)"
say "INFO  wake to first command: $(stats < /tmp/st)"
check "files kept" x a grep keep /home/node/keep
check "same program still running (pid $pid, counter $before then $(x a cat /tmp/count))" x a kill -0 "$pid"
kubectl ate suspend actor a -a $A --mode=sync
sleep 10
say "INFO  worker memory, sandbox paused (MiB):"
mem probe | tee -a "$R"
say "INFO  files on the node: $(docker exec $NODE du -sh /var/lib/ate /var/lib/atelet 2>/dev/null | tr '\n' ' ')"

say "## Copy a prepared sandbox"
check "tag" kubectl ate create tag ready -a $A --actor a
s=$(ms)
new b --tag ready >/tmp/o 2>&1 || cat /tmp/o
check "copy has the files" x b grep keep /home/node/keep
say "INFO  copy ready after $(( $(ms)-s )) ms (2 s of that is waiting for the proxy)"

say "## Disconnect during a command"
curl -sS -m 3 -d '{"Command":["sh","-c","sleep 8; echo done > /home/node/after"]}' "http://127.0.0.1:${PORT[a]}/process" >/dev/null 2>&1
sleep 10
check "command finished after the client left" x a cat /home/node/after
for i in a b; do kubectl ate delete actor $i -a $A; done

say "## What the platform itself uses (MiB)"
for n in ate-system podcertificate-controller-system; do mem $n | awk '{t+=$3; print} END{print "total", t}' | tee -a "$R"; done
if grep -q '^FAIL' "$R"; then
  kubectl get pods -A
  kubectl -n probe logs -l ate.dev/worker-pool --tail=40
  kubectl -n ate-system logs deploy/ate-api-server --tail=30
fi
exit 0
