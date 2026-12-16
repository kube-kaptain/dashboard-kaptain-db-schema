#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# test-docker-image.bash - postDockerTests hook: check each built image
# starts as the postgres user, and that the migrations apply.
#
# For every platform built:
#
#   - the image's own user is 999:999, not root
#
# And for the platform this machine runs natively, against a real Postgres
# started from the same image:
#
#   - every migration applies to an empty database
#   - a second run applies nothing, and ends well
#   - the tables the migrations make are there
#   - with no database to be found, it ends well when told to skip and fails
#     when told to fail
#
# The containers run as the Jobs run them: a read-only root and every
# capability dropped.
#
# Inputs (environment variables):
#   DOCKER_IMAGE_FULL_URI - The image built, without its platform suffix
#   DOCKER_PLATFORM       - The platforms built, comma separated
#   IMAGE_BUILD_COMMAND   - podman or docker (default: docker)
#
set -euo pipefail

DOCKER_IMAGE_FULL_URI="${DOCKER_IMAGE_FULL_URI:?DOCKER_IMAGE_FULL_URI is required}"
DOCKER_PLATFORM="${DOCKER_PLATFORM:?DOCKER_PLATFORM is required}"
IMAGE_BUILD_COMMAND="${IMAGE_BUILD_COMMAND:-docker}"

WANTED_USER="999:999"
SERVER_NAME="dashboard-kaptain-db-schema-test-$$"
TEST_PASSWORD="only-for-this-test"
# Names no one would choose, one of them needing quotes, to show that
# whatever names are given are the ones used.
SCHEMA_TEST_USER="schema_changes_for_this_test"
API_TEST_USER="rows-only for this test"
API_TEST_PASSWORD="the-api-user-only-for-this-test"
API_CHANGED_PASSWORD="the-api-user-after-a-change"
EXPECTED_TABLES="environment schema_migrations snapshot"

case "$(uname -m)" in
  x86_64|amd64) native_platform="linux/amd64" ;;
  aarch64|arm64) native_platform="linux/arm64" ;;
  *) native_platform="" ;;
esac

fail() {
  echo "FAILED: $1" >&2
  exit 1
}

remove_server() {
  "${IMAGE_BUILD_COMMAND}" rm -f "${SERVER_NAME}" > /dev/null 2>&1 || true
}
trap remove_server EXIT

# Run migrate in the image, beside the server, as a Job would run it.
#   migrate <image> <if no database> <host> [the api user's password]
migrate() {
  "${IMAGE_BUILD_COMMAND}" run --rm \
    --network "container:${SERVER_NAME}" \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    -e PGHOST="$3" -e PGPORT=5432 -e PGDATABASE=dashboard -e PGUSER="${SCHEMA_TEST_USER}" \
    -e PGPASSWORD="${TEST_PASSWORD}" -e API_USER="${API_TEST_USER}" -e API_PASSWORD="${4:-${API_TEST_PASSWORD}}" \
    -e IF_NO_DATABASE="$2" -e WAIT_SECONDS=60 \
    "$1"
}

# One statement as the api's user, over the server's own address and not
# the loopback one: Postgres trusts the loopback without asking for a
# password, which would show nothing.
#   as_api <password> <statement>
as_api() {
  local address
  address=$("${IMAGE_BUILD_COMMAND}" exec "${SERVER_NAME}" hostname -i | awk '{ print $1 }')
  "${IMAGE_BUILD_COMMAND}" exec -e PGPASSWORD="$1" -e PGCONNECT_TIMEOUT=10 "${SERVER_NAME}" \
    psql --host="${address}" --username="${API_TEST_USER}" --dbname=dashboard --no-psqlrc -v ON_ERROR_STOP=1 -Atc "$2" 2>&1
}

IFS=',' read -ra platforms <<< "${DOCKER_PLATFORM}"
for platform in "${platforms[@]}"; do
  platform_suffix="${platform//\//-}"
  if [[ ${#platforms[@]} -gt 1 ]]; then
    test_image="${DOCKER_IMAGE_FULL_URI}-${platform_suffix}"
  else
    test_image="${DOCKER_IMAGE_FULL_URI}"
  fi
  echo "${platform}: ${test_image}"

  image_user=$("${IMAGE_BUILD_COMMAND}" inspect --format '{{.Config.User}}' "${test_image}")
  if [[ "${image_user}" != "${WANTED_USER}" ]]; then
    fail "the image's user is '${image_user}', and should be ${WANTED_USER}"
  fi
  echo "  starts as ${image_user}"

  if [[ "${platform}" != "${native_platform}" ]]; then
    echo "  not this machine's own platform: user checked, migrations not run"
    continue
  fi

  # A Postgres to migrate, from the same image: it is the upstream image
  # with the migrations added, so the server is in it.
  remove_server
  "${IMAGE_BUILD_COMMAND}" run -d --name "${SERVER_NAME}" \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    --tmpfs /var/lib/postgresql:rw,size=512m,mode=1777 \
    --tmpfs /var/run/postgresql:rw,size=8m,mode=1777 \
    --tmpfs /tmp:rw,size=128m,mode=1777 \
    -e POSTGRES_DB=dashboard -e POSTGRES_USER="${SCHEMA_TEST_USER}" -e POSTGRES_PASSWORD="${TEST_PASSWORD}" \
    --entrypoint docker-entrypoint.sh "${test_image}" postgres > /dev/null

  first=$(migrate "${test_image}" fail 127.0.0.1) || fail "the migrations did not apply to an empty database: ${first}"
  if [[ "${first}" != *"Applied 0001-initial"* ]]; then
    fail "the first run did not say it applied 0001-initial: ${first}"
  fi
  echo "  applies to an empty database: $(tail -n 1 <<< "${first}")"

  second=$(migrate "${test_image}" fail 127.0.0.1) || fail "a second run failed: ${second}"
  if [[ "${second}" != *"(0 applied this run)"* ]]; then
    fail "a second run applied something again: ${second}"
  fi
  echo "  a second run applies nothing"

  tables=$("${IMAGE_BUILD_COMMAND}" exec -e PGPASSWORD="${TEST_PASSWORD}" "${SERVER_NAME}" \
    psql --host=127.0.0.1 --username="${SCHEMA_TEST_USER}" --dbname=dashboard -Atc \
    "select string_agg(tablename, ' ' order by tablename) from pg_tables where schemaname = 'public'")
  if [[ "${tables}" != "${EXPECTED_TABLES}" ]]; then
    fail "the tables are '${tables}', and should be '${EXPECTED_TABLES}'"
  fi
  echo "  made the tables: ${tables}"

  # The api's user: rows are its to read and write, and the schema is not
  # its to touch.
  rows=$(as_api "${API_TEST_PASSWORD}" "select count(*) from snapshot") || fail "the api's user cannot read rows: ${rows}"
  written=$(as_api "${API_TEST_PASSWORD}" "begin; delete from snapshot; delete from environment; rollback; select 'ok'") \
    || fail "the api's user cannot write rows: ${written}"
  echo "  the api's user, named '${API_TEST_USER}' as asked, reads and writes rows"

  for forbidden in \
    "create table not_the_apis (a int)" \
    "drop table snapshot" \
    "alter table snapshot add column not_the_apis int" \
    "truncate snapshot" \
    "insert into schema_migrations (version) values ('9999-not-the-apis')" \
    "delete from schema_migrations" \
    "create role not_the_apis" \
    "alter role \"${API_TEST_USER}\" superuser"; do
    if as_api "${API_TEST_PASSWORD}" "${forbidden}" > /dev/null; then
      fail "the api's user was allowed to: ${forbidden}"
    fi
  done
  echo "  the api's user cannot change the schema, the record of migrations, or any user"

  if as_api "not-the-password" "select 1" > /dev/null; then
    fail "the api's user got in with the wrong password"
  fi
  changed=$(migrate "${test_image}" fail 127.0.0.1 "${API_CHANGED_PASSWORD}") || fail "a run with a new password for the api's user failed: ${changed}"
  if as_api "${API_TEST_PASSWORD}" "select 1" > /dev/null; then
    fail "the api's user still gets in with the password it had before"
  fi
  as_api "${API_CHANGED_PASSWORD}" "select 1" > /dev/null || fail "the api's user does not get in with its new password"
  echo "  a run with a new password changes the api's user's password"

  skipped=$(migrate "${test_image}" skip no-such-database.invalid) || fail "with no database and told to skip, it failed: ${skipped}"
  if [[ "${skipped}" != *"nothing to migrate"* ]]; then
    fail "with no database and told to skip, it did not say so: ${skipped}"
  fi
  echo "  with no database, told to skip: ends well"

  if migrate "${test_image}" fail no-such-database.invalid > /dev/null 2>&1; then
    fail "with no database and told to fail, it ended well"
  fi
  echo "  with no database, told to fail: fails"

  remove_server
done

echo "The image starts as the postgres user and its migrations apply"
