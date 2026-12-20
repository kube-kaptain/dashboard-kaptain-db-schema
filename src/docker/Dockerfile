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
FROM docker.io/library/postgres:18.7-trixie@sha256:5bf055c7e002b432aea71501b03b09c53097f68e4456a87529efb48637fae579

COPY --chmod=0755 migrate /usr/local/bin/migrate
COPY migrations/ /migrations/

# The image's own postgres user, never root.
USER 999:999

ENTRYPOINT ["/usr/local/bin/migrate"]
