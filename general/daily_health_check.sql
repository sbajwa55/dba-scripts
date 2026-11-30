-- =============================================================
-- Script   : daily_health_check.sql
-- Purpose  : Ten quick checks in one run (YouTube "Script of the Week"
--            #6): instance and database status, alert log errors,
--            tablespace usage, recovery area space, last 24 hours of
--            RMAN backups, invalid objects, blocking sessions, current
--            waits, Data Guard lag, and a reminder for listener/disk
--            checks. Each section says what "good" looks like.
-- Section  : General
-- Database : Oracle 12.2, 19c, 21c (CDB or non-CDB; RAC and Exadata)
-- Run as   : SYSTEM or a user with SELECT_CATALOG_ROLE
-- Where    : CDB$ROOT (sees every PDB through the CDB_ views) or a
--            non-CDB. Run it on the standby too for the Data Guard lag.
-- Changes  : None (read-only)
-- Licence  : No extra pack needed (uses V$SESSION, not ASH/AWR)
-- Client   : SQL*Plus      Usage: SQL> @daily_health_check.sql
-- Settings : pct_warn  (tablespace % used that counts as a warning, 85)
--            fra_warn  (recovery area % used that counts as a warning, 80)
--            hours     (how far back to look in the alert log and backups, 24)
-- Author   : Sandeep S. Bajwa · bajwaconsulting.com
-- =============================================================
-- ---------- Save current SQL*Plus settings ---------------------
SET TERMOUT OFF
STORE SET daily_health_check_saved_settings.sql REPLACE
SET TERMOUT ON

SET PAGESIZE 200
SET LINESIZE 200
SET FEEDBACK OFF
SET VERIFY OFF
SET HEADING ON
SET TRIMOUT ON
SET TRIMSPOOL ON
SET TAB OFF
SET UNDERLINE =

DEFINE pct_warn = 85
DEFINE fra_warn = 80
DEFINE hours    = 24

COLUMN hdr_db  NEW_VALUE v_db  NOPRINT
COLUMN hdr_con NEW_VALUE v_con NOPRINT
SELECT SYS_CONTEXT('USERENV','DB_NAME') hdr_db, SYS_CONTEXT('USERENV','CON_NAME') hdr_con FROM dual;
TTITLE LEFT 'Daily health check   ' _DATE SKIP 1 LEFT 'Database: ' v_db '   Container: ' v_con SKIP 1 LEFT '=============================================' SKIP 1

-- ---------- 1. Is it up and open? ----------------------------
COLUMN inst_id         FORMAT 999  HEADING 'Inst'
COLUMN instance_name   FORMAT a16  HEADING 'Instance'
COLUMN host_name       FORMAT a30  HEADING 'Host'
COLUMN status          FORMAT a12  HEADING 'Status'
COLUMN database_status FORMAT a10  HEADING 'DB status'
COLUMN startup_time    FORMAT a17  HEADING 'Started'
PROMPT
PROMPT 1. Instances (good: Status OPEN, DB status ACTIVE on every instance)
SELECT inst_id, instance_name, host_name, status, database_status,
       TO_CHAR(startup_time,'YYYY-MM-DD HH24:MI') startup_time
FROM   gv$instance
ORDER  BY inst_id;

COLUMN name          FORMAT a10 HEADING 'Database'
COLUMN open_mode     FORMAT a20 HEADING 'Open mode'
COLUMN database_role FORMAT a17 HEADING 'Role'
COLUMN log_mode      FORMAT a12 HEADING 'Log mode'
COLUMN force_logging FORMAT a8  HEADING 'Force log'
COLUMN flashback_on  FORMAT a10 HEADING 'Flashback'
SELECT name, open_mode, database_role, log_mode, force_logging, flashback_on
FROM   v$database;

COLUMN pdb_name   FORMAT a30 HEADING 'PDB'
COLUMN pdb_open   FORMAT a12 HEADING 'Open mode'
COLUMN restricted FORMAT a10 HEADING 'Restricted'
PROMPT
PROMPT    PDBs (good: READ WRITE and not restricted; no rows on a non-CDB)
SELECT name pdb_name, open_mode pdb_open, restricted
FROM   v$pdbs
WHERE  name <> 'PDB$SEED'
ORDER  BY name;

-- ---------- 2. Errors in the alert log -----------------------
COLUMN ts      FORMAT a17  HEADING 'Time'
COLUMN con     FORMAT 999  HEADING 'Con'
COLUMN message FORMAT a120 HEADING 'Message' WORD_WRAPPED
PROMPT
PROMPT 2. ORA- errors in the alert log, last &hours hours (good: no rows)
SELECT TO_CHAR(originating_timestamp,'YYYY-MM-DD HH24:MI') ts,
       con_id con,
       SUBSTR(message_text,1,240) message
FROM   v$diag_alert_ext
WHERE  originating_timestamp > SYSTIMESTAMP - NUMTODSINTERVAL(&hours,'HOUR')
AND    message_text LIKE '%ORA-%'
ORDER  BY originating_timestamp DESC
FETCH FIRST 40 ROWS ONLY;

-- ---------- 3. Tablespace usage ------------------------------
COLUMN container       FORMAT a20      HEADING 'Container'
COLUMN tablespace_name FORMAT a30      HEADING 'Tablespace'
COLUMN used_gb         FORMAT 9,990.9  HEADING 'Used GB'
COLUMN max_gb          FORMAT 99,990.9 HEADING 'Max GB'
COLUMN pct             FORMAT 990.9    HEADING 'Used %'
COLUMN flag            FORMAT a6       HEADING 'Check'
PROMPT
PROMPT 3. Tablespace usage against the maximum size incl. autoextend (good: all OK, below &pct_warn%)
SELECT NVL(c.name, SYS_CONTEXT('USERENV','CON_NAME')) container,
       m.tablespace_name,
       m.used_space   * t.block_size / POWER(1024,3) used_gb,
       m.tablespace_size * t.block_size / POWER(1024,3) max_gb,
       m.used_percent pct,
       CASE WHEN m.used_percent >= &pct_warn THEN 'WARN' ELSE 'OK' END flag
FROM   cdb_tablespace_usage_metrics m
JOIN   cdb_tablespaces t ON t.tablespace_name = m.tablespace_name AND t.con_id = m.con_id
LEFT   JOIN v$containers c ON c.con_id = m.con_id
ORDER  BY m.used_percent DESC
FETCH FIRST 30 ROWS ONLY;

-- ---------- 4. Recovery area space ---------------------------
COLUMN fra_name  FORMAT a40     HEADING 'Recovery area'
COLUMN limit_gb  FORMAT 9,990.9 HEADING 'Limit GB'
COLUMN used_gb   FORMAT 9,990.9 HEADING 'Used GB'
COLUMN recl_gb   FORMAT 9,990.9 HEADING 'Reclaimable GB'
COLUMN pct_used  FORMAT 990.9   HEADING 'Used %'
COLUMN pct_net   FORMAT 990.9   HEADING 'Net used %'
PROMPT
PROMPT 4. Fast recovery area (good: Net used % below &fra_warn%; a full FRA stops the database)
SELECT name fra_name,
       space_limit/POWER(1024,3) limit_gb,
       space_used/POWER(1024,3) used_gb,
       space_reclaimable/POWER(1024,3) recl_gb,
       ROUND(space_used/NULLIF(space_limit,0)*100,1) pct_used,
       ROUND((space_used-space_reclaimable)/NULLIF(space_limit,0)*100,1) pct_net,
       CASE WHEN (space_used-space_reclaimable)/NULLIF(space_limit,0)*100 >= &fra_warn THEN 'WARN' ELSE 'OK' END flag
FROM   v$recovery_file_dest;

COLUMN file_type FORMAT a24   HEADING 'File type'
COLUMN pu        FORMAT 990.9 HEADING 'Used %'
COLUMN pr        FORMAT 990.9 HEADING 'Reclaimable %'
COLUMN nf        FORMAT 99,990 HEADING 'Files'
SELECT file_type, percent_space_used pu, percent_space_reclaimable pr, number_of_files nf
FROM   v$recovery_area_usage
WHERE  percent_space_used > 0
ORDER  BY percent_space_used DESC;

-- ---------- 5. Backups in the last N hours -------------------
COLUMN started  FORMAT a17 HEADING 'Started'
COLUMN ended    FORMAT a17 HEADING 'Ended'
COLUMN btype    FORMAT a14 HEADING 'Type'
COLUMN bstatus  FORMAT a24 HEADING 'Status'
COLUMN out_size FORMAT a10 HEADING 'Output'
COLUMN dur      FORMAT a10 HEADING 'Duration'
PROMPT
PROMPT 5. RMAN backups in the last &hours hours (good: at least one DB or archivelog backup, all COMPLETED)
SELECT TO_CHAR(start_time,'YYYY-MM-DD HH24:MI') started,
       TO_CHAR(end_time,'YYYY-MM-DD HH24:MI')   ended,
       input_type btype, status bstatus,
       output_bytes_display out_size, time_taken_display dur
FROM   v$rman_backup_job_details
WHERE  start_time > SYSDATE - &hours/24
ORDER  BY start_time;

COLUMN last_full FORMAT a17 HEADING 'Last DB backup'
COLUMN last_arch FORMAT a17 HEADING 'Last archivelog'
SELECT TO_CHAR(MAX(CASE WHEN input_type LIKE 'DB%' AND status LIKE 'COMPLETED%' THEN end_time END),'YYYY-MM-DD HH24:MI') last_full,
       TO_CHAR(MAX(CASE WHEN input_type = 'ARCHIVELOG' AND status LIKE 'COMPLETED%' THEN end_time END),'YYYY-MM-DD HH24:MI') last_arch
FROM   v$rman_backup_job_details;

-- ---------- 6. Invalid objects -------------------------------
COLUMN owner       FORMAT a26    HEADING 'Owner'
COLUMN object_type FORMAT a24    HEADING 'Type'
COLUMN cnt         FORMAT 99,990 HEADING 'Invalid'
PROMPT
PROMPT 6. Invalid objects (good: no rows, or the same known few as yesterday)
SELECT NVL(c.name, SYS_CONTEXT('USERENV','CON_NAME')) container, o.owner, o.object_type, COUNT(*) cnt
FROM   cdb_objects o
LEFT   JOIN v$containers c ON c.con_id = o.con_id
WHERE  o.status = 'INVALID'
GROUP  BY NVL(c.name, SYS_CONTEXT('USERENV','CON_NAME')), o.owner, o.object_type
ORDER  BY 1, 4 DESC
FETCH FIRST 40 ROWS ONLY;

-- ---------- 7. Blocking sessions -----------------------------
COLUMN sid       FORMAT 99999 HEADING 'SID'
COLUMN inst      FORMAT 999   HEADING 'Inst'
COLUMN username  FORMAT a20   HEADING 'User'
COLUMN blocker   FORMAT a12   HEADING 'Blocked by'
COLUMN event     FORMAT a40   HEADING 'Waiting on'
COLUMN wait_s    FORMAT 9,999,990 HEADING 'Seconds'
PROMPT
PROMPT 7. Blocked sessions (good: no rows; Blocked by = instance:SID)
SELECT s.inst_id inst, s.sid, s.username,
       s.blocking_instance || ':' || s.blocking_session blocker,
       s.event, s.seconds_in_wait wait_s
FROM   gv$session s
WHERE  s.blocking_session IS NOT NULL
ORDER  BY s.seconds_in_wait DESC;

-- ---------- 8. What is it waiting on now? --------------------
COLUMN wait_class FORMAT a16    HEADING 'Wait class'
COLUMN sessions   FORMAT 99,990 HEADING 'Sessions'
PROMPT
PROMPT 8. Active sessions by wait right now (good: a few, mostly CPU or User I/O)
SELECT inst_id inst,
       CASE WHEN state = 'WAITING' THEN event ELSE 'ON CPU' END event,
       CASE WHEN state = 'WAITING' THEN wait_class ELSE 'CPU' END wait_class,
       COUNT(*) sessions
FROM   gv$session
WHERE  status = 'ACTIVE'
AND    type   = 'USER'
AND    (wait_class <> 'Idle' OR state <> 'WAITING')
GROUP  BY inst_id,
       CASE WHEN state = 'WAITING' THEN event ELSE 'ON CPU' END,
       CASE WHEN state = 'WAITING' THEN wait_class ELSE 'CPU' END
ORDER  BY sessions DESC
FETCH FIRST 15 ROWS ONLY;

-- ---------- 9. Data Guard lag --------------------------------
COLUMN dg_name  FORMAT a24 HEADING 'Statistic'
COLUMN dg_value FORMAT a20 HEADING 'Value (+DD HH:MI:SS)'
COLUMN dg_time  FORMAT a20 HEADING 'Measured at'
PROMPT
PROMPT 9. Data Guard lag (run on the standby; good: both lags a few seconds. No rows on a primary without Data Guard)
SELECT name dg_name, value dg_value, time_computed dg_time
FROM   v$dataguard_stats
WHERE  name IN ('transport lag','apply lag');

COLUMN dest_id   FORMAT 99  HEADING 'Dest'
COLUMN dest_name FORMAT a20 HEADING 'Destination'
COLUMN dstatus   FORMAT a10 HEADING 'Status'
COLUMN derror    FORMAT a60 HEADING 'Error' WORD_WRAPPED
PROMPT    Archive destinations with errors (run on the primary; good: no rows)
SELECT dest_id, dest_name, status dstatus, error derror
FROM   v$archive_dest
WHERE  status NOT IN ('VALID','INACTIVE','DEFERRED')
OR     error IS NOT NULL;

-- ---------- 10. Listener and disk space ----------------------
PROMPT
PROMPT 10. From the OS prompt on the database server (good: listener READY, file systems below 85%):
PROMPT     lsnrctl status
PROMPT     df -h /u01 /u02            (Oracle home, data and archive file systems)
PROMPT     du -sh $ORACLE_BASE/diag   (trace and audit files grow quietly)
PROMPT     See os/archivelog_fs_watch.ksh and os/adr_purge_cleanup.ksh in this repo.
PROMPT
PROMPT Fixes:  recompile invalid objects  SQL> @?/rdbms/admin/utlrp.sql
PROMPT         free the FRA               RMAN> DELETE NOPROMPT ARCHIVELOG ALL BACKED UP 1 TIMES TO DEVICE TYPE DISK;
PROMPT

-- ---------- Restore SQL*Plus settings --------------------------
TTITLE OFF
BTITLE OFF
CLEAR BREAKS
CLEAR COMPUTES
CLEAR COLUMNS
UNDEFINE v_db v_con pct_warn fra_warn hours
SET TERMOUT OFF
@daily_health_check_saved_settings.sql
SET TERMOUT ON
-- Linux/Unix; on Windows change "rm -f" to "del"
HOST rm -f daily_health_check_saved_settings.sql
