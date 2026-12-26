FROM docker.io/library/golang:1.27.5-bookworm AS server
WORKDIR /src
COPY server.go .
RUN go mod init probe && CGO_ENABLED=0 go build -o /probe-server server.go

FROM docker.io/library/node:24-bookworm
# hadolint ignore=DL3008
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-venv iproute2 procps && rm -rf /var/lib/apt/lists/*
COPY --from=ghcr.io/astral-sh/uv:0.13.10 /uv /usr/local/bin/uv
COPY --from=server /probe-server /usr/local/bin/probe-server
COPY work.sh /usr/local/bin/work.sh
# Everything the timed work needs is baked in, so no test depends on network speed.
# hadolint ignore=DL3003,DL3016
RUN set -eux; P=/usr/local/share/probe; mkdir -p $P; \
    git clone --bare --depth 200 --branch 3.1.2 https://github.com/pallets/flask $P/flask.git; \
    git clone $P/flask.git /tmp/f; cd /tmp/f; git checkout -q 3.1.2; \
    UV_PYTHON=/usr/bin/python3 UV_PYTHON_DOWNLOADS=never UV_CACHE_DIR=$P/uv-cache uv venv /tmp/v; \
    UV_CACHE_DIR=$P/uv-cache VIRTUAL_ENV=/tmp/v uv pip install /tmp/f pytest==8.3.5; \
    mkdir /tmp/n; cd /tmp/n; npm init -y >/dev/null; npm install --cache $P/npm-cache typescript@5.9 eslint@9 webpack@5; \
    cp package.json package-lock.json $P/; rm -rf /tmp/f /tmp/v /tmp/n; chmod 755 /usr/local/bin/*; chmod -R a+rX $P
ENV PORT=80
USER 1000:1000
CMD ["/usr/local/bin/probe-server"]
