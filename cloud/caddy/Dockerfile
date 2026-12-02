# Stock caddy:2.10 has no rate-limit handler. This image adds one module.
# Build it on a laptop. The 1 GB cloud VMs do not have the RAM to compile it.
FROM caddy:2.10-builder AS builder
ARG RATELIMIT_REF=5625512f24f6f59d6f64fb3aafe5eecff0b286db
RUN xcaddy build --with github.com/mholt/caddy-ratelimit@${RATELIMIT_REF}

FROM caddy:2.10-alpine
COPY --from=builder /usr/bin/caddy /usr/bin/caddy
