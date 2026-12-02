# Stock caddy:2.10 has no rate-limit handler. This image adds one module.
# Build it on a laptop. The 1 GB cloud VMs do not have the RAM to compile it.
FROM caddy:2.10-builder@sha256:01668408cc26e2e00c9d067c30cb43b2ba14ad1f2808beda55503cb2a31f59dc AS builder
ARG RATELIMIT_REF=5625512f24f6f59d6f64fb3aafe5eecff0b286db
RUN xcaddy build --with github.com/mholt/caddy-ratelimit@${RATELIMIT_REF}

FROM caddy:2.10-alpine@sha256:4c6e91c6ed0e2fa03efd5b44747b625fec79bc9cd06ac5235a779726618e530d
COPY --from=builder /usr/bin/caddy /usr/bin/caddy
