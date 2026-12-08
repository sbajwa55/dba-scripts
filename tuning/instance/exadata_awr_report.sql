-- ============================================================================
-- exadata_awr_report.sql
-- Writes an AWR report (HTML) for one instance or, on RAC/Exadata, the
-- GLOBAL report for all instances, between two snapshots you choose.
-- On Exadata 12.2+ the HTML report includes the "Exadata" sections
-- (cell I/O, flash cache, Smart Scan, IORM, top cells/disks).
--
-- Run as : DBA (Diagnostics Pack licence needed)
-- Where  : CDB$ROOT for a whole-CDB report, or the PDB
-- Versions: 12.2, 18c, 19c, 21c, 23ai
-- Output : awr_<db>_<begin>_<end>.html in the current directory
-- Changes nothing. Read-only.
--
-- Bajwa Consulting Services - https://bajwaconsulting.com/scripts/
-- ============================================================================
set lines 200 pages 100 verify off feedback off heading on

select snap_id, instance_number inst,
       to_char(begin_interval_time,'YYYY-MM-DD HH24:MI') begin_time,
       to_char(end_interval_time,'HH24:MI') end_time
from   dba_hist_snapshot
where  dbid = (select dbid from v$database)
and    end_interval_time > systimestamp - interval '2' day
and    instance_number = sys_context('USERENV','INSTANCE')
order  by snap_id;

accept bsnap  prompt 'Begin snap_id: '
accept esnap  prompt 'End snap_id  : '
accept scope  default G prompt 'G = global (all RAC instances), I = this instance [G]: '

column dbid    new_value l_dbid    noprint
column dbname  new_value l_dbname  noprint
column fn      new_value l_fn      noprint
column instarg new_value l_instarg noprint
select d.dbid, lower(d.name) dbname,
       case upper('&scope') when 'I' then 'awr_report_html' else 'awr_global_report_html' end fn,
       case upper('&scope') when 'I' then sys_context('USERENV','INSTANCE')
            else 'cast(null as varchar2(100))' end instarg       -- null = all instances
from   v$database d;

set heading off pages 0 lines 1500 trimspool on termout off
spool awr_&l_dbname._&bsnap._&esnap..html
select output from table(dbms_workload_repository.&l_fn(&l_dbid, &l_instarg, &bsnap, &esnap));
spool off
set termout on heading on pages 100 lines 200 feedback on verify on
prompt
prompt Written: awr_&l_dbname._&bsnap._&esnap..html
prompt Read first: Load Profile, Top Timed Events, SQL ordered by Elapsed/Physical Reads,
prompt then the Exadata sections: Cell Server Statistics, Smart I/O, Flash Cache, IORM.
