#syntax=docker/dockerfile:1.2
FROM rust:1.95.0-bookworm AS builder

RUN rustup component add rustfmt

WORKDIR /zcash-walletd
COPY . .

RUN cargo build --locked --release

FROM debian:bookworm-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends sqlite3 ca-certificates \
    && update-ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /zcash-walletd/target/release/zcash-walletd /usr/local/bin/zcash-walletd
COPY --from=builder /zcash-walletd/Rocket.toml /root/Rocket.toml

WORKDIR /root
ENV RUST_LOG info
VOLUME /data

ENTRYPOINT ["zcash-walletd"]
