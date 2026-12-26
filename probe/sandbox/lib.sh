# shellcheck shell=bash
# Shared helpers. Results go to results.txt, one line per check.
R=$PWD/results.txt
: > "$R"
say() { printf '%s\n' "$*" | tee -a "$R"; }
check() {
  local n=$1; shift
  if "$@" >/tmp/check.log 2>&1; then say "PASS  $n"; else say "FAIL  $n :: $(tail -c 300 /tmp/check.log | tr '\n' ' ')"; fi
}
deny() {
  local n=$1; shift
  if "$@" >/tmp/check.log 2>&1; then say "FAIL  $n (it was allowed) :: $(tail -c 200 /tmp/check.log | tr '\n' ' ')"
  else say "PASS  $n :: $(tail -c 160 /tmp/check.log | tr '\n' ' ')"; fi
}
ms() { date +%s%3N; }
stats() { sort -n | awk '{a[NR]=$1} END{if(NR) printf "min %d median %d max %d ms (n=%d)", a[1], a[int((NR+1)/2)], a[NR], NR; else printf "no samples"}'; }
# Working set of every container in a namespace, in MiB, read from the node.
mem() {
  docker exec "$NODE" crictl stats -o json 2>/dev/null | jq -r --arg ns "$1" '.stats[]
    | select(.attributes.labels["io.kubernetes.pod.namespace"]==$ns)
    | [.attributes.labels["io.kubernetes.pod.name"], .attributes.labels["io.kubernetes.container.name"], ((.memory.workingSetBytes.value|tonumber)/1048576|floor)] | @tsv'
}
