-- ============================================================================
-- exadata_awr_cell_waits.sql
-- Top wait events from AWR between two snapshots, Exadata cell waits first.
-- Shows waits, total time, average wait and % of DB wait time per instance.
--
-- Run as : a user with SELECT on DBA_HIST_* (Diagnostics Pack licence needed)
-- Where  : CDB$ROOT or the PDB; any RAC instance
-- Versions: 12.2, 18c, 19c, 21c, 23ai  (Exadata; also works off Exadata)
-- Changes nothing. Read-only.
--
-- Bajwa Consulting Services - https://bajwaconsulting.com/scripts/
-- ============================================================================
set lines 200 pages 100 verify off feedback off
col instance_number head "Inst" for 9999
col event   for a45
col wclass  head "Class" for a13
col waits   for 999,999,999
col time_s  head "Time (s)" for 9,999,999.9
col avg_ms  head "Avg (ms)" for 99,990.99
col pct     head "% Wait" for 990.9
col cell    head "Cell?" for a5

prompt
prompt Recent snapshots:
select snap_id, instance_number inst,
       to_char(begin_interval_time,'YYYY-MM-DD HH24:MI') begin_time,
       to_char(end_interval_time,'HH24:MI') end_time
from   dba_hist_snapshot
where  dbid = (select dbid from v$database)
and    end_interval_time > systimestamp - interval '1' day
order  by snap_id, instance_number;

accept bsnap prompt 'Begin snap_id: '
accept esnap prompt 'End snap_id  : '

with ev as (
  select e.instance_number, e.event_name, e.wait_class,
         e.total_waits - b.total_waits                 waits,
         (e.time_waited_micro - b.time_waited_micro)/1e6 time_s
  from   dba_hist_system_event e
  join   dba_hist_system_event b
         on  b.dbid = e.dbid and b.instance_number = e.instance_number
         and b.event_id = e.event_id and b.snap_id = &bsnap
  where  e.snap_id = &esnap
  and    e.dbid = (select dbid from v$database)
  and    e.wait_class <> 'Idle'
  -- skip instances restarted between the two snapshots (counters reset)
  and    not exists (select 1 from dba_hist_snapshot s1, dba_hist_snapshot s2
                     where s1.dbid = e.dbid and s2.dbid = e.dbid
                     and   s1.instance_number = e.instance_number
                     and   s2.instance_number = e.instance_number
                     and   s1.snap_id = &bsnap and s2.snap_id = &esnap
                     and   s1.startup_time <> s2.startup_time)
)
select instance_number, event_name event, wait_class wclass, waits, time_s,
       round(time_s*1000/nullif(waits,0),2) avg_ms,
       round(100*ratio_to_report(time_s) over (partition by instance_number),1) pct,
       case when event_name like 'cell%' then 'YES' end cell
from   ev
where  time_s > 0
order  by instance_number, time_s desc
fetch first 60 rows only;

prompt
prompt How to read it:
prompt   cell smart table/index scan  -> Smart Scan is working (offloaded full scans)
prompt   cell multiblock physical read-> full scan NOT offloaded (buffered read)
prompt   cell single block physical read -> index/rowid access; check avg ms (flash ~<1 ms)
prompt   cell list of blocks physical read -> index range scan prefetch / batched rowid
prompt   gc ... waits                 -> RAC block shipping; check services and hot blocks
set feedback on verify on
