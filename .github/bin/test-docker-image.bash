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
#   - a database left at the first migration, with reports in it that hold
#     current use, is brought to the latest: every reading is kept with the
#     moment it was read, no stored report holds use any more and nothing
#     else in them is touched, and a report with use in it is refused from
#     then on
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
#   OUTPUT_SUB_PATH       - Build output directory (default: kaptain-out)
#
set -euo pipefail

DOCKER_IMAGE_FULL_URI="${DOCKER_IMAGE_FULL_URI:?DOCKER_IMAGE_FULL_URI is required}"
DOCKER_PLATFORM="${DOCKER_PLATFORM:?DOCKER_PLATFORM is required}"
IMAGE_BUILD_COMMAND="${IMAGE_BUILD_COMMAND:-docker}"
OUTPUT_SUB_PATH="${OUTPUT_SUB_PATH:-kaptain-out}"

WANTED_USER="999:999"
SERVER_NAME="dashboard-kaptain-db-schema-test-$$"
TEST_PASSWORD="only-for-this-test"
# Names no one would choose, one of them needing quotes, to show that
# whatever names are given are the ones used.
SCHEMA_TEST_USER="schema_changes_for_this_test"
API_TEST_USER="rows-only for this test"
API_TEST_PASSWORD="the-api-user-only-for-this-test"
API_CHANGED_PASSWORD="the-api-user-after-a-change"
EXPECTED_TABLES="environment reading schema_migrations snapshot"
# A second database on the same server, for bringing one that already holds
# reports from the first migration to the latest.
EARLIER_DATABASE="left_at_the_first_migration"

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

# Run migrate against the earlier database. Given a folder of this
# machine's, only the migrations in it are applied, which is how a database
# is left at an earlier one.
#   migrate_earlier <image> [folder of migrations]
migrate_earlier() {
  local only=()
  if [[ -n "${2:-}" ]]; then
    only=(-v "$2:/only-these-migrations:ro" -e MIGRATIONS_DIR=/only-these-migrations)
  fi
  "${IMAGE_BUILD_COMMAND}" run --rm \
    --network "container:${SERVER_NAME}" \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    -e PGHOST=127.0.0.1 -e PGPORT=5432 -e PGDATABASE="${EARLIER_DATABASE}" -e PGUSER="${SCHEMA_TEST_USER}" \
    -e PGPASSWORD="${TEST_PASSWORD}" -e API_USER="${API_TEST_USER}" -e API_PASSWORD="${API_TEST_PASSWORD}" \
    -e IF_NO_DATABASE=fail -e WAIT_SECONDS=60 \
    ${only[@]+"${only[@]}"} \
    "$1"
}

# In the earlier database, as the user for schema changes: one statement, or
# with no statement whatever is given on standard input.
#   in_earlier [statement]
in_earlier() {
  if [[ $# -gt 0 ]]; then
    "${IMAGE_BUILD_COMMAND}" exec -e PGPASSWORD="${TEST_PASSWORD}" "${SERVER_NAME}" \
      psql --host=127.0.0.1 --username="${SCHEMA_TEST_USER}" --dbname="${EARLIER_DATABASE}" --no-psqlrc \
      -v ON_ERROR_STOP=1 -Atc "$1" 2>&1
  else
    "${IMAGE_BUILD_COMMAND}" exec -i -e PGPASSWORD="${TEST_PASSWORD}" "${SERVER_NAME}" \
      psql --host=127.0.0.1 --username="${SCHEMA_TEST_USER}" --dbname="${EARLIER_DATABASE}" --no-psqlrc --quiet \
      -v ON_ERROR_STOP=1 -At -f - 2>&1
  fi
}

# In the earlier database, as the api's user, whatever is given on standard
# input.
api_in_earlier() {
  local address
  address=$("${IMAGE_BUILD_COMMAND}" exec "${SERVER_NAME}" hostname -i | awk '{ print $1 }')
  "${IMAGE_BUILD_COMMAND}" exec -i -e PGPASSWORD="${API_TEST_PASSWORD}" -e PGCONNECT_TIMEOUT=10 "${SERVER_NAME}" \
    psql --host="${address}" --username="${API_TEST_USER}" --dbname="${EARLIER_DATABASE}" --no-psqlrc --quiet \
    -v ON_ERROR_STOP=1 -At -f - 2>&1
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
  for applied in 0001-initial 0002-readings 0003-disk-readings; do
    if [[ "${first}" != *"Applied ${applied}"* ]]; then
      fail "the first run did not say it applied ${applied}: ${first}"
    fi
  done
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
  rows=$(as_api "${API_TEST_PASSWORD}" "select (select count(*) from snapshot) + (select count(*) from reading)") \
    || fail "the api's user cannot read rows: ${rows}"
  written=$(as_api "${API_TEST_PASSWORD}" "begin; delete from reading; delete from snapshot; delete from environment; rollback; select 'ok'") \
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

  # A database left at the first migration, holding reports with current use
  # in them, as every database did before readings were kept apart. Two
  # stretches of one environment, and a third report with no pods at all.
  work_dir="$(pwd)/${OUTPUT_SUB_PATH}/test-docker-image/${platform_suffix}"
  mkdir -p "${work_dir}/first-only"
  cp src/docker/migrations/0001-initial.sql "${work_dir}/first-only/"

  made=$("${IMAGE_BUILD_COMMAND}" exec -e PGPASSWORD="${TEST_PASSWORD}" "${SERVER_NAME}" \
    psql --host=127.0.0.1 --username="${SCHEMA_TEST_USER}" --dbname=dashboard --no-psqlrc -v ON_ERROR_STOP=1 \
    -c "create database ${EARLIER_DATABASE}" 2>&1) || fail "could not make a second database: ${made}"
  left=$(migrate_earlier "${test_image}" "${work_dir}/first-only") || fail "the first migration alone did not apply: ${left}"
  if [[ "${left}" != *"Applied 0001-initial"* || "${left}" == *"0002-readings"* ]]; then
    fail "the earlier database was not left at the first migration: ${left}"
  fi

  cat > "${work_dir}/reports-with-use.sql" <<'SQL'
insert into environment (name, kind, agent_version, sample_period_seconds, retention_days, first_report_at, last_report_at)
values ('run-shop-test', 'environment', '1.3', 60, 21, '2026-12-10T09:20:00Z', '2026-12-10T09:33:00Z');

insert into snapshot (environment, first_seen, last_seen, state_hash, report) values
('run-shop-test', '2026-12-10T09:20:00Z', '2026-12-10T09:20:00Z', 'no-pods', $json$
{ "apiVersion": "kaptain.org/dashboard-report/1.3", "observedAt": "2026-12-10T09:20:00Z",
  "environment": { "name": "run-shop-test", "kind": "environment", "version": "1.7.0" },
  "units": [] }
$json$),
('run-shop-test', '2026-12-10T09:30:00Z', '2026-12-10T09:31:00Z', 'first', $json$
{ "apiVersion": "kaptain.org/dashboard-report/1.3", "observedAt": "2026-12-10T09:31:00Z",
  "environment": { "name": "run-shop-test", "kind": "environment", "version": "1.8.0" },
  "units": [ { "kind": "product", "name": "shop-product", "workloads": [
    { "kind": "Deployment", "name": "shop-web", "found": true, "pods": [
      { "name": "web-a", "phase": "Running", "ready": true, "restarts": 0, "resources": {
          "cpu": { "request": 250, "limit": 1000, "use": 180 },
          "memory": { "request": 268435456, "use": 301989888 },
          "disk": { "request": 104857600 } } },
      { "name": "web-b", "phase": "Running", "ready": true, "restarts": 0, "resources": { "cpu": { "request": 250 } } },
      { "name": "web-c", "phase": "Running", "ready": true, "restarts": 0, "resources": { "cpu": { "use": 7 } } },
      { "name": "web-d", "phase": "Pending", "ready": false, "restarts": 0 } ] },
    { "kind": "Deployment", "name": "shop-worker", "found": false } ] } ],
  "orphans": [ { "kind": "Pod", "name": "debug-shell", "found": true, "pods": [
    { "name": "debug-shell", "phase": "Running", "ready": true, "restarts": 0, "resources": { "memory": { "use": 1048576 } } } ] } ] }
$json$),
('run-shop-test', '2026-12-10T09:32:00Z', '2026-12-10T09:33:00Z', 'second', $json$
{ "apiVersion": "kaptain.org/dashboard-report/1.3", "observedAt": "2026-12-10T09:33:00Z",
  "environment": { "name": "run-shop-test", "kind": "environment", "version": "1.8.0" },
  "units": [ { "kind": "product", "name": "shop-product", "workloads": [
    { "kind": "Deployment", "name": "shop-web", "found": true, "pods": [
      { "name": "web-a", "phase": "Running", "ready": true, "restarts": 1, "resources": {
          "cpu": { "request": 250, "limit": 1000, "use": 220 },
          "memory": { "request": 268435456, "use": 311000000 } } } ] } ] } ] }
$json$);
SQL
  loaded=$(in_earlier < "${work_dir}/reports-with-use.sql") || fail "could not put reports in the earlier database: ${loaded}"

  brought=$(migrate_earlier "${test_image}") || fail "a database holding reports was not brought to the latest: ${brought}"
  if [[ "${brought}" != *"Applied 0002-readings"* ]]; then
    fail "bringing the earlier database to the latest did not apply 0002-readings: ${brought}"
  fi

  # Every reading that was there, each timed at the last report of its
  # stretch, which is when it was read. A pod with no use has no reading.
  wanted_readings="09:31 debug-shell - 1048576, 09:31 web-a 180 301989888, 09:31 web-c 7 -, 09:33 web-a 220 311000000"
  readings=$(in_earlier "select string_agg(to_char(observed_at at time zone 'UTC', 'HH24:MI') || ' ' || pod || ' ' || coalesce(cpu::text, '-') || ' ' || coalesce(memory::text, '-'), ', ' order by observed_at, pod) from reading") \
    || fail "could not read the readings: ${readings}"
  if [[ "${readings}" != "${wanted_readings}" ]]; then
    fail "the readings kept are '${readings}', and should be '${wanted_readings}'"
  fi

  # No stored report holds use any more, and nothing else in them changed.
  holding=$(in_earlier "select count(*) from snapshot where report::text like '%\"use\"%'") || fail "could not look for use in the reports: ${holding}"
  if [[ "${holding}" != "0" ]]; then
    fail "${holding} stored report(s) still hold use"
  fi
  cat > "${work_dir}/reports-wanted.sql" <<'SQL'
select case when report = $json$
{ "apiVersion": "kaptain.org/dashboard-report/1.3", "observedAt": "2026-12-10T09:20:00Z",
  "environment": { "name": "run-shop-test", "kind": "environment", "version": "1.7.0" },
  "units": [] }
$json$::jsonb then 'same' else 'the report with no pods became: ' || report::text end
from snapshot where state_hash = 'no-pods';

select case when report = $json$
{ "apiVersion": "kaptain.org/dashboard-report/1.3", "observedAt": "2026-12-10T09:31:00Z",
  "environment": { "name": "run-shop-test", "kind": "environment", "version": "1.8.0" },
  "units": [ { "kind": "product", "name": "shop-product", "workloads": [
    { "kind": "Deployment", "name": "shop-web", "found": true, "pods": [
      { "name": "web-a", "phase": "Running", "ready": true, "restarts": 0, "resources": {
          "cpu": { "request": 250, "limit": 1000 },
          "memory": { "request": 268435456 },
          "disk": { "request": 104857600 } } },
      { "name": "web-b", "phase": "Running", "ready": true, "restarts": 0, "resources": { "cpu": { "request": 250 } } },
      { "name": "web-c", "phase": "Running", "ready": true, "restarts": 0, "resources": { "cpu": {} } },
      { "name": "web-d", "phase": "Pending", "ready": false, "restarts": 0 } ] },
    { "kind": "Deployment", "name": "shop-worker", "found": false } ] } ],
  "orphans": [ { "kind": "Pod", "name": "debug-shell", "found": true, "pods": [
    { "name": "debug-shell", "phase": "Running", "ready": true, "restarts": 0, "resources": { "memory": {} } } ] } ] }
$json$::jsonb then 'same' else 'the first stretch became: ' || report::text end
from snapshot where state_hash = 'first';
SQL
  kept=$(in_earlier < "${work_dir}/reports-wanted.sql") || fail "could not compare the reports: ${kept}"
  if [[ "${kept}" != "same"$'\n'"same" ]]; then
    fail "a stored report changed in more than its use: ${kept}"
  fi
  echo "  a database holding reports is brought to the latest: ${readings}"
  echo "  and its reports hold no use and are otherwise as they were"

  # From then on a report with use in it is refused, for a pod of a
  # workload and for one nothing owns, and one without is taken.
  held=$(in_earlier "select convalidated from pg_constraint where conname = 'snapshot_report_holds_no_use'") || fail "could not read the check: ${held}"
  if [[ "${held}" != "t" ]]; then
    fail "the check on stored reports is not held to every row: ${held}"
  fi
  cat > "${work_dir}/refused-in-a-workload.sql" <<'SQL'
insert into snapshot (environment, first_seen, last_seen, state_hash, report) values
('run-shop-test', '2026-12-10T09:40:00Z', '2026-12-10T09:40:00Z', 'refused', $json$
{ "units": [ { "kind": "product", "name": "shop-product", "workloads": [ { "kind": "Deployment", "name": "shop-web", "found": true,
  "pods": [ { "name": "web-a", "resources": { "memory": { "use": 5 } } } ] } ] } ] }
$json$);
SQL
  cat > "${work_dir}/refused-in-an-orphan.sql" <<'SQL'
update snapshot set report = $json$
{ "units": [], "orphans": [ { "kind": "Pod", "name": "debug-shell", "found": true,
  "pods": [ { "name": "debug-shell", "resources": { "cpu": { "use": 5 } } } ] } ] }
$json$ where state_hash = 'no-pods';
SQL
  cat > "${work_dir}/refused-disk-in-a-workload.sql" <<'SQL'
insert into snapshot (environment, first_seen, last_seen, state_hash, report) values
('run-shop-test', '2026-12-10T09:40:00Z', '2026-12-10T09:40:00Z', 'refused', $json$
{ "units": [ { "kind": "product", "name": "shop-product", "workloads": [ { "kind": "Deployment", "name": "shop-web", "found": true,
  "pods": [ { "name": "web-a", "resources": { "disk": { "request": 104857600, "use": 5 } } } ] } ] } ] }
$json$);
SQL
  cat > "${work_dir}/refused-volume-in-a-workload.sql" <<'SQL'
insert into snapshot (environment, first_seen, last_seen, state_hash, report) values
('run-shop-test', '2026-12-10T09:40:00Z', '2026-12-10T09:40:00Z', 'refused', $json$
{ "units": [ { "kind": "product", "name": "shop-product", "workloads": [ { "kind": "StatefulSet", "name": "shop-search", "found": true,
  "pods": [ { "name": "shop-search-0", "resources": { "disk": { "volume": 10737418240, "volumeUse": 5 } } } ] } ] } ] }
$json$);
SQL
  cat > "${work_dir}/refused-volume-in-an-orphan.sql" <<'SQL'
update snapshot set report = $json$
{ "units": [], "orphans": [ { "kind": "Pod", "name": "debug-shell", "found": true,
  "pods": [ { "name": "debug-shell", "resources": { "disk": { "volumeUse": 5 } } } ] } ] }
$json$ where state_hash = 'no-pods';
SQL
  cat > "${work_dir}/taken.sql" <<'SQL'
begin;
insert into snapshot (environment, first_seen, last_seen, state_hash, report) values
('run-shop-test', '2026-12-10T09:40:00Z', '2026-12-10T09:40:00Z', 'taken', $json$
{ "units": [ { "kind": "product", "name": "shop-product", "workloads": [ { "kind": "Deployment", "name": "shop-web", "found": true,
  "pods": [ { "name": "web-a", "resources": { "cpu": { "request": 250 }, "memory": {}, "disk": { "request": 104857600, "volume": 10737418240 } } } ] } ] } ] }
$json$);
insert into reading (environment, observed_at, pod, cpu, memory) values ('run-shop-test', '2026-12-10T09:40:00Z', 'web-a', 190, null);
insert into reading (environment, observed_at, pod, disk) values ('run-shop-test', '2026-12-10T09:40:00Z', 'web-disk-only', 31457280);
insert into reading (environment, observed_at, pod, volume) values ('run-shop-test', '2026-12-10T09:40:00Z', 'web-volume-only', 4294967296);
rollback;
select 'ok';
SQL
  cat > "${work_dir}/refused-reading-of-nothing.sql" <<'SQL'
insert into reading (environment, observed_at, pod) values ('run-shop-test', '2026-12-10T09:40:00Z', 'web-a');
SQL
  if said=$(api_in_earlier < "${work_dir}/refused-reading-of-nothing.sql"); then
    fail "a reading with no figure in it was kept: ${said}"
  fi
  if [[ "${said}" != *"reading_holds_a_figure"* ]]; then
    fail "a reading with no figure in it was turned away for another reason: ${said}"
  fi
  for refused in refused-in-a-workload refused-in-an-orphan refused-disk-in-a-workload refused-volume-in-a-workload refused-volume-in-an-orphan; do
    if said=$(api_in_earlier < "${work_dir}/${refused}.sql"); then
      fail "a report with use in it was stored (${refused}): ${said}"
    fi
    if [[ "${said}" != *"snapshot_report_holds_no_use"* ]]; then
      fail "a report with use in it was turned away for another reason (${refused}): ${said}"
    fi
  done
  taken=$(api_in_earlier < "${work_dir}/taken.sql") || fail "a report without use, and its reading, were not taken: ${taken}"
  if [[ "${taken}" != "ok" ]]; then
    fail "a report without use, and its reading, were not taken: ${taken}"
  fi
  echo "  from then on a report with use in it is refused, disk and volume use too, and one without is taken with its readings"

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
