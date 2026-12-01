# syntax=docker/dockerfile:1

FROM rust:1-bookworm AS rust-builder

WORKDIR /build
COPY rust/Cargo.toml ./
COPY rust/src ./src
RUN cargo build --release --features all

FROM ruby:4.0-bookworm

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       build-essential \
       pkg-config \
       libsqlite3-dev \
       sqlite3 \
    && rm -rf /var/lib/apt/lists/*

ARG TARGETARCH
ARG DUCKDB_VERSION=1.5.5
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64|arm64) ;; \
      *) echo "Unsupported architecture: ${TARGETARCH}"; exit 1 ;; \
    esac; \
    curl -fsSL \
      -o /tmp/libduckdb.zip \
      "https://github.com/duckdb/duckdb/releases/download/v${DUCKDB_VERSION}/libduckdb-linux-${TARGETARCH}.zip" \
    && mkdir -p /tmp/libduckdb \
    && unzip /tmp/libduckdb.zip -d /tmp/libduckdb \
    && cp /tmp/libduckdb/duckdb.h /usr/local/include/ \
    && cp /tmp/libduckdb/duckdb.hpp /usr/local/include/ \
    && cp /tmp/libduckdb/libduckdb.so /usr/local/lib/ \
    && ldconfig \
    && rm -rf /tmp/libduckdb /tmp/libduckdb.zip

WORKDIR /rdf-config
COPY . ./
ENV BUNDLE_GEMFILE=/rdf-config/Gemfile.docker
ENV RUBYLIB=/rdf-config/lib
RUN bundle config set build.duckdb \
      "--with-duckdb-include=/usr/local/include --with-duckdb-lib=/usr/local/lib" \
    && bundle install
RUN mkdir -p rust/target/release
COPY --from=rust-builder /build/target/release/rdf-config rust/target/release/
RUN chmod +x rust/target/release/rdf-config

ENTRYPOINT ["bundle", "exec"]
