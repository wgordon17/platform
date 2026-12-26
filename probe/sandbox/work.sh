#!/bin/bash
# Timed developer work, offline. Prints one "name milliseconds" line per step.
set -euo pipefail
P=/usr/local/share/probe; W=${1:-/tmp/w}; rm -rf "$W"; mkdir -p "$W"; cd "$W"
export HOME="$W/home" UV_PYTHON=/usr/bin/python3 UV_PYTHON_DOWNLOADS=never UV_LINK_MODE=copy UV_OFFLINE=1 UV_CACHE_DIR="$W/uv-cache"
mkdir -p "$HOME"; git config --global --add safe.directory '*'
cp -r $P/uv-cache "$UV_CACHE_DIR"; cp -r $P/npm-cache "$W/npm-cache"
now() { local u; read -r u _ < /proc/uptime; echo $(( 10#${u/./} * 10 )); }
t() { local n=$1 s e; shift; s=$(now); "$@" >"$W/log" 2>&1 || { echo "FAILED step $n: $(tail -c 300 "$W/log" | tr "\n" " ")"; }; e=$(now); echo "$n $((e-s))"; }
t clone git clone -q $P/flask.git src
cd src; git checkout -q 3.1.2
t status_x20 bash -c 'for i in $(seq 20); do git status --short; done'
t venv_install bash -c 'uv venv .venv && uv pip install --python .venv/bin/python . pytest==8.3.5'
t pytest .venv/bin/python -m pytest -q -p no:cacheprovider --deselect tests/test_helpers.py::TestStreaming::test_async_view --deselect tests/test_reqctx.py::test_bad_environ_raises_bad_request tests
mkdir "$W/n"; cd "$W/n"; cp $P/package*.json .
t npm_ci npm ci --offline --cache "$W/npm-cache" --no-audit --no-fund
t rm_modules rm -rf node_modules
t cpu python3 -c 'sum(i*i for i in range(20_000_000))'
