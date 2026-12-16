-- The first schema: every environment that has reported, and what each said.
--
-- A migration is applied inside one transaction by migrate, so it has no
-- begin or commit of its own. Once released it is never edited: a change is
-- a new file with the next number, and it has to work with the api version
-- before it, which is still running when it is applied.

-- An environment that has reported at least once. What it is called and how
-- it is shown comes from the api's config, not from here.
create table environment (
  name                   text primary key,
  -- environment or run-platform
  kind                   text not null,
  agent_version          text not null,
  -- How often its agent says it reports, and how long it asks for its
  -- history to be kept. Both as of its latest report.
  sample_period_seconds  integer not null check (sample_period_seconds > 0),
  retention_days         integer not null check (retention_days > 0),
  first_report_at        timestamptz not null,
  last_report_at         timestamptz not null
);

-- One row for each stretch over which an environment went on reporting the
-- same state.
--
-- A report is whole: everything the agent saw at one moment. Most reports
-- say what the one before said, so they are not each kept. A stretch begins
-- with the first report of a state and is extended by each one after it that
-- says the same, until one differs, which begins the next.
--
-- A stretch also ends where the reports stop. If an environment goes quiet
-- for longer than the api allows and then comes back, it begins a new
-- stretch even if nothing changed. The gap between the two is then the
-- record that it was out of date, and for how long.
create table snapshot (
  environment  text not null references environment (name) on delete cascade,
  -- When the first and the latest report of the stretch were made, by the
  -- agent's clock
  first_seen   timestamptz not null,
  last_seen    timestamptz not null,
  -- A digest of the report with what changes from moment to moment left
  -- out: when it was made, and current use. Two reports with the same digest
  -- say the same state.
  state_hash   text not null,
  -- The latest report of the stretch, as it was pushed. Current use in it is
  -- as of last_seen.
  report       jsonb not null,
  primary key (environment, first_seen),
  check (last_seen >= first_seen)
);

-- "What did this environment say at this moment" walks back from the moment.
create index snapshot_environment_last_seen on snapshot (environment, last_seen desc);
