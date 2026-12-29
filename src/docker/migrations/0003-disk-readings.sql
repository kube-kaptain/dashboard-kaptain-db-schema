-- Disk use joins CPU and memory as readings.
--
-- A report can now give two more figures for a pod, where its environment's
-- agent reads them: what its ephemeral storage holds, and what is used on
-- the volumes of its volume claims. Both are current use, so both are kept
-- here as readings and neither in a stored report.
--
-- This one works with the api before it. That api writes the columns it
-- knows and leaves these two empty.

-- In bytes, as a report gives them. Disk is ephemeral storage. Volume is
-- the pod's volume claims, summed.
alter table reading
  add column disk    bigint,
  add column volume  bigint;

-- A reading of any one of the four is a reading.
alter table reading drop constraint reading_check;
alter table reading add constraint reading_holds_a_figure
  check (cpu is not null or memory is not null or disk is not null or volume is not null);

-- No stored report may hold use of any kind. The check so far looks for
-- "use" under each resource, which finds a disk's too. A volume's use goes
-- by a name of its own, so the check is made again to look for that as
-- well. No stored report has one yet: no api has written it.
alter table snapshot drop constraint snapshot_report_holds_no_use;
alter table snapshot add constraint snapshot_report_holds_no_use check (
  not jsonb_path_exists(report, '$.units[*].workloads[*].pods[*].resources.*.use')
  and not jsonb_path_exists(report, '$.units[*].workloads[*].pods[*].resources.disk.volumeUse')
  and not jsonb_path_exists(report, '$.orphans[*].pods[*].resources.*.use')
  and not jsonb_path_exists(report, '$.orphans[*].pods[*].resources.disk.volumeUse')
);
