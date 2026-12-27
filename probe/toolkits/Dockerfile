# toolkit-core:probe is built from the public agent-director/toolkit-core repository.
FROM toolkit-core:probe AS core

# The project image: tools, toolkit-core, and a second toolkit with a marker file.
FROM python:3.14-slim-trixie AS project
# hadolint ignore=DL3008
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev linux-libc-dev git curl procps && rm -rf /var/lib/apt/lists/*
COPY jail.c /tmp/jail.c
RUN gcc -O2 -static -o /usr/local/bin/jail /tmp/jail.c && rm /tmp/jail.c
COPY --chmod=755 agent-jail demo-jail /usr/local/bin/
COPY --from=core /app /opt/toolkits/toolkit-core
RUN mkdir -p /opt/toolkits/demo /workspace && chmod 777 /workspace \
    && cp -a /usr/local /opt/toolkits/demo/py && echo MARKER-demo > /opt/toolkits/demo/marker
USER 10001:10001

# A separate toolkit image: toolkit-core stands in for a private toolkit, plus a marker file.
FROM toolkit-core:probe AS toolkit
USER root
ENV HOME=/tmp TMPDIR=/tmp
RUN mkdir -p /opt/private && echo MARKER-private > /opt/private/marker
USER 10001:10001
