# The migrations, and the one program that applies them: psql, from the same
# upstream Postgres image the database itself is built on, so client and
# server are the same release.
#
# Nothing is run at build time, so neither architecture is built under
# emulation.
#
# The digest is the multi-platform index the tag named when committed and the
# last release ran. Docker pushes the tag again whenever it rebuilds the image,
# and the build then stops until this is adjusted to match.
FROM docker.io/library/postgres:18.7-trixie@sha256:ee424c089b6914364967a22e5a14775073126c4ac9e6b4b2e377d48dfea46f4f

COPY --chmod=0755 migrate /usr/local/bin/migrate
COPY migrations/ /migrations/

# The image's own postgres user, never root.
USER 999:999

ENTRYPOINT ["/usr/local/bin/migrate"]
