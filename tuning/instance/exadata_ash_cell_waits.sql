-- ============================================================================
-- exadata_ash_cell_waits.sql
-- What is waiting on the Exadata cells RIGHT NOW (last N minutes of ASH):
--   1. top wait events (all classes)
--   2. top SQL_IDs on cell waits, with the event they wait on
--   3. which storage cell the waits go to (P1 = cell hash)
--
-- Run as : DBA (Diagnostics Pack licence needed for ASH)
-- Where  : CDB$ROOT sees all PDBs; any RAC instance (uses GV$)
-- Versions: 12.2, 18c, 19c, 21c, 23ai
-- Changes nothing. Read-only.
--
-- Bajwa Consulting Services - https://bajwaconsulting.com/scripts/
-- ============================================================================
set lines 200 pages 100 verify off
col event     for a42
col sql_id    for a14
col cell_path for a30
col samples   head "ASH samples" for 9,999,990
col pct       head "%" for 990.9
col est_secs  head "~DB secs" for 9,999,990

accept mins default 30 prompt 'Minutes of ASH to look at [30]: '

prompt
prompt 1. Top events (CPU shown as "ON CPU")
select nvl(event,'ON CPU') event, count(*) samples,
       round(100*ratio_to_report(count(*)) over (),1) pct
from   gv$active_session_history
where  sample_time > systimestamp - numtodsinterval(&mins,'MINUTE')
group  by nvl(event,'ON CPU')
order  by samples desc
fetch first 15 rows only;

prompt
prompt 2. Top SQL on cell waits
select sql_id, event, count(*) samples,
       round(100*ratio_to_report(count(*)) over (),1) pct
from   gv$active_session_history
where  sample_time > systimestamp - numtodsinterval(&mins,'MINUTE')
and    event like 'cell%'
group  by sql_id, event
order  by samples desc
fetch first 20 rows only;

prompt
prompt 3. Cell waits by storage cell (one cell much higher = check that cell)
select c.cell_path, a.event, count(*) samples,
       round(100*ratio_to_report(count(*)) over (),1) pct
from   gv$active_session_history a
left   join v$cell c on c.cell_hashval = a.p1
where  a.sample_time > systimestamp - numtodsinterval(&mins,'MINUTE')
and    a.event like 'cell%'
and    a.event not like 'cell smart%'      -- smart scans: P1 is not always one cell
group  by c.cell_path, a.event
order  by samples desc
fetch first 30 rows only;

prompt
prompt Next step: for a SQL_ID above run
prompt   select dbms_sqltune.report_sql_monitor(sql_id=>'<sql_id>', type=>'TEXT') from dual;
prompt and check the "Cell Offload Efficiency" column per plan line.
set verify on
