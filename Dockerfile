FROM rust:1.100.1-bookworm AS chef
RUN cargo install cargo-chef --version 0.1.78 --locked
WORKDIR /app
ENV SQLX_OFFLINE=true

FROM chef AS planner
COPY . .
RUN cargo chef prepare --recipe-path recipe.json

FROM chef AS builder
COPY --from=planner /app/recipe.json recipe.json
# Keep compiled dependencies in an ordinary layer, exported by CI's mode=max
# cache. Source edits and revision arguments below do not invalidate this layer.
RUN cargo chef cook --locked --release --package health-ledger --recipe-path recipe.json

COPY Cargo.toml Cargo.lock ./
COPY .sqlx .sqlx
COPY migrations migrations
COPY crates crates
COPY app app
# Git sha of the build; served as the x-deployment-revision header.
ARG BUILD_REVISION=development
ENV BUILD_REVISION=${BUILD_REVISION}
RUN cargo build --locked --release -p health-ledger

FROM golang:1.27-bookworm AS picooc
WORKDIR /src
COPY app/worker/picooc/go.mod app/worker/picooc/go.sum ./
RUN go mod download
COPY app/worker/picooc/*.go ./
RUN go test -mod=readonly ./... && CGO_ENABLED=0 go build -mod=readonly -trimpath -o /out/health-ledger-picooc . \
    && mkdir -p /out/licenses \
    && cp "$(go list -m -f '{{.Dir}}' github.com/AlexxIT/SmartScaleConnect)/LICENSE" /out/licenses/SmartScaleConnect \
    && cp "$(go list -m -f '{{.Dir}}' github.com/google/uuid)/LICENSE" /out/licenses/google-uuid

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl python3-venv python3-psycopg2 python3-requests python3-cryptography python3-defusedxml poppler-utils tesseract-ocr-eng tesseract-ocr \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --create-home app
WORKDIR /app
COPY --from=picooc /out/licenses /usr/share/doc/health-ledger-picooc/licenses
COPY --from=picooc /out/health-ledger-picooc /usr/local/bin/health-ledger-picooc
COPY --from=builder /app/target/release/health-ledger /usr/local/bin/health-ledger
COPY app/worker/requirements.txt /tmp/health-worker-requirements.txt
RUN python3 -m venv --system-site-packages /opt/health-worker \
    && /opt/health-worker/bin/pip install --no-cache-dir -r /tmp/health-worker-requirements.txt
ENV PATH="/opt/health-worker/bin:${PATH}"
COPY app/worker /app/worker
# Uploads without a bucket land here; mount a volume or set STORAGE_S3_* in production.
RUN mkdir -p /app/storage && chown app:app /app/storage
ENV BIND_ADDR=0.0.0.0:3000
ENV STORAGE_LOCAL_DIR=/app/storage
USER app
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD curl --fail --silent http://127.0.0.1:3000/healthz || exit 1
ENTRYPOINT ["/bin/sh", "/app/worker/serve.sh"]
