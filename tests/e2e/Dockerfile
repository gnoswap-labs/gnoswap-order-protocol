FROM golang:1.26.9-bookworm

ARG GNO_COMMIT
ARG GNOSWAP_COMMIT
ARG KEEPER_COMMIT

ENV GOTOOLCHAIN=local \
    GNOROOT=/app/tmp/gno \
    PATH=/app/tmp/bin:${PATH} \
    GNO_COMMIT=${GNO_COMMIT} \
    GNOSWAP_COMMIT=${GNOSWAP_COMMIT} \
    KEEPER_COMMIT=${KEEPER_COMMIT}

RUN apt-get update && apt-get install -y --no-install-recommends git python3 && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /app

# The context excludes tmp/bin and unrelated tmp data; only prepared source
# checkouts and their bootstrap git metadata are copied into the image.
COPY . /app

RUN set -eux; \
    test -n "$GNO_COMMIT"; \
    test -n "$GNOSWAP_COMMIT"; \
    test -n "$KEEPER_COMMIT"; \
    test "$(git --git-dir=/app/tmp/.bootstrap/gno.git rev-parse HEAD)" = "$GNO_COMMIT"; \
    test "$(git --git-dir=/app/tmp/.bootstrap/gnoswap.git rev-parse HEAD)" = "$GNOSWAP_COMMIT"; \
    test "$(git --git-dir=/app/tmp/.bootstrap/order-service.git rev-parse HEAD)" = "$KEEPER_COMMIT"

RUN cd /app/tmp/gno && go mod download
RUN cd /app/tests/e2e/dca_order && go mod download
RUN cd /app/tmp/order-service && go mod download

RUN mkdir -p /app/tmp/bin && \
    cd /app/tmp/gno && go build -o /app/tmp/bin/gno ./gnovm/cmd/gno
RUN cd /app/tmp/gno/gno.land/pkg/integration && \
    go test -c -o /app/tmp/bin/integration.test .
RUN cd /app/tmp/gno/contribs/gnodev && go build -o /app/tmp/bin/gnodev .
# The keeper under test, built from its own module and dependency pins.
RUN cd /app/tmp/order-service && \
    go build -o /app/tmp/bin/dca-keeper ./apps/dca-keeper/cmd/dca-keeper
RUN cd /app/tests/e2e/dca_order && \
    go build -o /app/tmp/bin/dca-order-test .

COPY tests/e2e/entrypoint.sh /usr/local/bin/dca-order-e2e
RUN chmod 0755 /usr/local/bin/dca-order-e2e

ENTRYPOINT ["/usr/local/bin/dca-order-e2e"]
