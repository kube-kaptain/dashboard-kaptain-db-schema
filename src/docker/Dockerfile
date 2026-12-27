# The migrations, and the one program that applies them: psql, from the same
# upstream Postgres image the database itself is built on, so client and
# server are the same release.
#
# Nothing is run at build time, so neither architecture is built under
# emulation.
#
# Consumes our in-house postgres retag for stability and layer cache efficiency
#
# The digest is for/from the multi-platform index/manifest.
FROM ghcr.io/kube-kaptain/image/image-postgres:18.7.1@sha256:bdf8e705171bea5df0217d03560b9927bbd0874d6e1e724c2a2fa7874849af62

COPY --chmod=0755 migrate /usr/local/bin/migrate
COPY migrations/ /migrations/

# The image's own postgres user, never root.
USER 999:999

ENTRYPOINT ["/usr/local/bin/migrate"]
