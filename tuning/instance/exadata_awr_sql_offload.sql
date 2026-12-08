-- ============================================================================
-- exadata_awr_sql_offload.sql
-- Top SQL from AWR history by Exadata offload-eligible I/O, with the
-- percentage the cells saved (Smart Scan filtering, storage indexes, HCC).
-- Use it to find big reports that are NOT being offloaded (low % saved).
--
-- Run as : DBA (Diagnostics Pack licence needed)
-- Where  : CDB$ROOT or the PDB
-- Versions: 12.2, 18c, 19c, 21c, 23ai (Exadata)
-- Changes nothing. Read-only.
--
-- Bajwa Consulting Services - https://bajwaconsulting.com/scripts/
-- ============================================================================
set lines 220 pages 100 verify off
col sql_id      for a14
col execs       for 999,999,990
col phys_gb     head "Phys read GB" for 999,990.9
col elig_gb     head "Offload elig GB" for 999,990.9
col ic_gb       head "Interconnect GB" for 999,990.9
col pct_saved   head "% saved by cells" for 990.9
col sql_text    for a60 trunc

accept days default 7 prompt 'Days of AWR history [7]: '

select q.sql_id,
       sum(q.executions_delta)                                   execs,
       round(sum(q.physical_read_bytes_delta)/power(1024,3),1)   phys_gb,
       round(sum(q.io_offload_elig_bytes_delta)/power(1024,3),1) elig_gb,
       round(sum(q.io_interconnect_bytes_delta)/power(1024,3),1) ic_gb,
       round(100*(1 - sum(q.io_offload_return_bytes_delta)
                      / nullif(sum(q.io_offload_elig_bytes_delta),0)),1) pct_saved,
       (select replace(dbms_lob.substr(t.sql_text,60,1),chr(10),' ')
        from dba_hist_sqltext t
        where t.dbid = q.dbid and t.sql_id = q.sql_id and rownum = 1)  sql_text
from   dba_hist_sqlstat q
join   dba_hist_snapshot s
       on s.dbid = q.dbid and s.snap_id = q.snap_id and s.instance_number = q.instance_number
where  q.dbid = (select dbid from v$database)
and    s.begin_interval_time > sysdate - &days
group  by q.dbid, q.sql_id
having sum(q.physical_read_bytes_delta) > 1024*1024*1024      -- reads over 1 GB
order  by phys_gb desc
fetch first 25 rows only;

prompt
prompt Reading it:
prompt   elig_gb near 0 but phys_gb high -> not a Smart Scan (index access or buffered
prompt                                      full scan); check the plan for STORAGE FULL
prompt   pct_saved under ~50              -> filters not selective, or columns not projected
prompt   pct_saved over 90                -> cells are doing the work; good
set verify on
