# Ironwood Production Upgrade Runbook

This runbook upgrades only `zcash_walletd`. Do not run `btcpay-down.sh` or stop
the rest of BTCPay Server for this change.

The commands below assume `/root/btcpayserver-docker` and the generated service
name `zcash_walletd`. Confirm both on production before the maintenance window.

## Safety Rules

- Schedule a supervised 60-minute maintenance window.
- Do not begin without a recent provider snapshot and encrypted BTCPay backup.
- Deploy an immutable image digest, never `latest`.
- Record the exact old image ID, image reference, Compose override, container
  name, and wallet volume before changing anything.
- Never print or copy the wallet viewing key into logs or notes.
- Test with a brand-new invoice. Do not rescan historical Ironwood blocks in
  production: older missed payments were manually credited and replaying their
  callbacks could credit them twice.

## 1. Release the Candidate

Build and publish the tested `linux/amd64` image from the NanoGPT fork. Record
the registry-provided digest as `NEW_IMAGE`:

```bash
NEW_IMAGE='ghcr.io/nano-gpt-com/zcash-walletd@sha256:<digest>'
```

The candidate must pass, from a clean checkout:

```bash
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test --no-fail-fast
docker build --platform linux/amd64 -f docker/Dockerfile .
```

## 2. Confirm Production Topology

Run as root on the BTCPay VPS. These commands locate configuration; inspect only
the relevant image and volume lines and do not print environment values.

```bash
cd /root/btcpayserver-docker
source /etc/profile.d/btcpay-env.sh

grep -R --line-number -E 'image:.*zcash-walletd' \
  Generated docker-compose-generator/docker-fragments --include '*.yml'

docker ps --filter name=zcash_walletd \
  --format '{{.Names}} {{.Image}} {{.ID}} {{.Status}}'

docker volume ls --format '{{.Name}}' | grep 'zec_wallet'
```

Before proceeding, record:

- the actual Compose file and existing custom image override;
- the actual container name;
- the actual wallet volume or project name;
- the current image reference and image ID.

Tag the locally cached old image so registry changes cannot prevent rollback:

```bash
OLD_IMAGE_ID="$(docker inspect --format '{{.Image}}' generated-zcash_walletd-1)"
docker image tag "$OLD_IMAGE_ID" zcash-walletd:pre-ironwood-rollback
docker image inspect zcash-walletd:pre-ironwood-rollback \
  --format '{{.Id}} {{.Architecture}}/{{.Os}}'
```

## 3. Stop and Back Up Walletd

Stop only the Zcash wallet service using the production Compose definition:

```bash
docker compose -f "$BTCPAY_DOCKER_COMPOSE" stop zcash_walletd
docker ps -a --filter name=zcash_walletd --format '{{.Names}} {{.Status}}'
```

Create a root-only copy of the complete wallet `/data` directory. This includes
the database and configuration needed for a deterministic rollback.

```bash
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUP_DIR="/root/zcash-walletd-backups/$STAMP"
install -d -m 700 "$BACKUP_DIR/data"
docker cp generated-zcash_walletd-1:/data/. "$BACKUP_DIR/data/"
tar -C "$BACKUP_DIR" -czf "$BACKUP_DIR/zcash-walletd-data.tar.gz" data
sha256sum "$BACKUP_DIR/zcash-walletd-data.tar.gz" \
  > "$BACKUP_DIR/zcash-walletd-data.tar.gz.sha256"
sha256sum -c "$BACKUP_DIR/zcash-walletd-data.tar.gz.sha256"
```

Keep this backup until the upgrade has run successfully for at least several
days and a newer full BTCPay backup has completed.

## 4. Upgrade Walletd

Change only the existing custom `zcash_walletd` image override to `NEW_IMAGE`.
Do not edit an arbitrary generated file if production already supplies the
override through a custom fragment.

Pull and verify the image before starting it:

```bash
docker pull "$NEW_IMAGE"
docker image inspect "$NEW_IMAGE" \
  --format '{{.Id}} {{.Architecture}}/{{.Os}}'
```

The architecture must be `amd64/linux`. Then recreate only walletd:

```bash
docker compose -f "$BTCPAY_DOCKER_COMPOSE" up -d --no-deps zcash_walletd
docker ps --filter name=zcash_walletd \
  --format '{{.Names}} {{.Image}} {{.Status}}'
```

## 5. Verify

Watch startup and catch-up without printing container configuration:

```bash
docker logs --timestamps --since 10m --follow generated-zcash_walletd-1
```

Confirm all of the following:

- the database migration completes without an error;
- scanning advances and catches up to the lightwalletd tip;
- no new `Unknown transaction format` warning appears;
- the wallet process remains healthy without a restart loop;
- existing pre-Ironwood invoice creation still works.

Create a brand-new, small Zcash invoice and pay it from an Ironwood-capable
wallet. Verify, in order:

1. walletd detects the new transaction;
2. BTCPay marks the new invoice paid/settled;
3. NanoGPT creates one completed deposit transaction;
4. the user's balance increases exactly once by the expected received value.

Do not treat the wallet UI alone as proof of end-to-end crediting.

## 6. Roll Back

Roll back if migration fails, scanning does not catch up, the process loops, or
the end-to-end test is not healthy within 30 to 45 minutes.

1. Stop only `zcash_walletd`.
2. Restore the image override to `zcash-walletd:pre-ironwood-rollback`.
3. Replace `/data` with the stopped pre-upgrade backup.
4. Start only `zcash_walletd` and verify pre-Ironwood deposits.

```bash
docker compose -f "$BTCPAY_DOCKER_COMPOSE" stop zcash_walletd

# After confirming BACKUP_DIR points to the intended pre-upgrade backup:
docker run --rm --volumes-from generated-zcash_walletd-1 \
  debian:bookworm-slim sh -c 'find /data -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +'
docker cp "$BACKUP_DIR/data/." generated-zcash_walletd-1:/data/

docker compose -f "$BTCPAY_DOCKER_COMPOSE" up -d --no-deps zcash_walletd
docker logs --timestamps --since 10m generated-zcash_walletd-1
```

The Ironwood migration is designed to remain readable by version 1.1.9, but
restoring the complete pre-upgrade `/data` backup is the preferred deterministic
rollback path.

After rollback, confirm invoice creation, wallet scanning, and one small
pre-Ironwood test deposit before ending the maintenance window.
