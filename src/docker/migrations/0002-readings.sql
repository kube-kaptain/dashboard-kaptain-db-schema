-- Current use is split off from state, and kept as readings of its own.
--
-- Until now a pod's CPU and memory use was kept only inside the report of
-- its stretch, and a stretch keeps one report, its latest. So a stretch of
-- six hours held one reading, from its last minute, and whoever looked at
-- any earlier moment in it was shown that reading as if it were theirs.
--
-- From here on every reading is kept, with the moment it was read, and no
-- stored report holds any use at all.
--
-- This one does not work with the api version before it, and is not meant
-- to: that api writes use inside its reports, and from the moment this is
-- applied such a report is refused. Its reports are lost until the api that
-- writes readings takes its place. An agent whose report is refused sends
-- the next one a period later. Going back to that api means going back on
-- this.
--
-- The order below matters. The check goes on before anything is moved, and
-- adding it locks the table until this migration commits. So no report
-- with use in it can arrive while the rest runs, or after.

-- One reading of one pod: what it was using when its environment's agent
-- last looked. In millicores and bytes, as a report gives them. A pod no
-- use could be read for has no row.
create table reading (
  environment  text not null references environment (name) on delete cascade,
  -- When the report it came in was made, by the agent's clock
  observed_at  timestamptz not null,
  pod          text not null,
  cpu          bigint,
  memory       bigint,
  -- One pod over time is a walk along this
  primary key (environment, pod, observed_at),
  check (cpu is not null or memory is not null)
);

-- "What was every pod of this environment using at this moment", and
-- clearing what is older than an environment keeps.
create index reading_environment_observed_at on reading (environment, observed_at desc);

-- No stored report may hold use. Not valid, so that it binds every write
-- from now on without first being held to the rows already here, which
-- all break it until the lines below have run.
alter table snapshot add constraint snapshot_report_holds_no_use check (
  not jsonb_path_exists(report, '$.units[*].workloads[*].pods[*].resources.*.use')
  and not jsonb_path_exists(report, '$.orphans[*].pods[*].resources.*.use')
) not valid;

-- Every reading there is: one for each pod of each stretch, from the report
-- the stretch kept, timed at when that report was made.
insert into reading (environment, observed_at, pod, cpu, memory)
select
  s.environment,
  s.last_seen,
  pods.pod ->> 'name',
  (pods.pod #>> '{resources,cpu,use}')::bigint,
  (pods.pod #>> '{resources,memory,use}')::bigint
from snapshot s
cross join lateral (
  select pod from jsonb_path_query(s.report, '$.units[*].workloads[*].pods[*]') as pod
  union all
  select pod from jsonb_path_query(s.report, '$.orphans[*].pods[*]') as pod
) pods
where pods.pod #> '{resources,cpu,use}' is not null
   or pods.pod #> '{resources,memory,use}' is not null
on conflict do nothing;

-- A report with the use taken out of every pod in it, and nothing else
-- touched. For this migration only: they go when its session ends.
create function pg_temp.pod_without_use(pod jsonb) returns jsonb language sql immutable as $$
  select case
    when jsonb_typeof(pod -> 'resources') = 'object' then
      jsonb_set(pod, '{resources}', (
        select coalesce(
          jsonb_object_agg(key, case when jsonb_typeof(value) = 'object' then value - 'use' else value end),
          '{}'::jsonb)
        from jsonb_each(pod -> 'resources')))
    else pod
  end
$$;

create function pg_temp.workload_without_use(workload jsonb) returns jsonb language sql immutable as $$
  select case
    when jsonb_typeof(workload -> 'pods') = 'array' then
      jsonb_set(workload, '{pods}', (
        select coalesce(jsonb_agg(pg_temp.pod_without_use(pod) order by place), '[]'::jsonb)
        from jsonb_array_elements(workload -> 'pods') with ordinality as listed(pod, place)))
    else workload
  end
$$;

create function pg_temp.workloads_without_use(workloads jsonb) returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(pg_temp.workload_without_use(workload) order by place), '[]'::jsonb)
  from jsonb_array_elements(workloads) with ordinality as listed(workload, place)
$$;

create function pg_temp.unit_without_use(unit jsonb) returns jsonb language sql immutable as $$
  select case
    when jsonb_typeof(unit -> 'workloads') = 'array' then
      jsonb_set(unit, '{workloads}', pg_temp.workloads_without_use(unit -> 'workloads'))
    else unit
  end
$$;

create function pg_temp.report_without_use(report jsonb) returns jsonb language sql immutable as $$
  select jsonb_set(
    case
      when jsonb_typeof(report -> 'orphans') = 'array' then
        jsonb_set(report, '{orphans}', pg_temp.workloads_without_use(report -> 'orphans'))
      else report
    end,
    '{units}',
    (select coalesce(jsonb_agg(pg_temp.unit_without_use(unit) order by place), '[]'::jsonb)
     from jsonb_array_elements(report -> 'units') with ordinality as listed(unit, place)))
$$;

update snapshot
set report = pg_temp.report_without_use(report)
where jsonb_path_exists(report, '$.units[*].workloads[*].pods[*].resources.*.use')
   or jsonb_path_exists(report, '$.orphans[*].pods[*].resources.*.use');

-- Every row has now been held to it.
alter table snapshot validate constraint snapshot_report_holds_no_use;
