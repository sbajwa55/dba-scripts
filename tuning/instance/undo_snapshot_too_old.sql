-- =============================================================
-- Script   : undo_snapshot_too_old.sql
-- Purpose  : ORA-01555 "snapshot too old" (YouTube "Script of the
--            Week" #7): undo settings and size, when ORA-01555 hit,
--            longest query vs undo retention kept, suggested
--            UNDO_RETENTION and undo size, the SQL that caused it,
--            ORA-01555 in the alert log, long queries running now,
--            Cartesian joins in the cursor cache, stale statistics.
--            Each section says what "good" looks like.
-- Section  : Tuning / Instance
-- Database : Oracle 12.2, 19c, 21c (CDB or non-CDB; RAC and Exadata)
-- Run as   : SYSTEM or a user with SELECT_CATALOG_ROLE
-- Where    : CDB$ROOT or non-CDB. On RAC run it on each instance
--            (V$UNDOSTAT and V$SQLAREA are per instance).
-- Changes  : None (read-only). The fixes are printed, not run.
-- Licence  : No extra pack needed (no ASH/AWR)
-- Client   : SQL*Plus      Usage: SQL> @undo_snapshot_too_old.sql
-- Settings : days      (alert log days to search, 4)
--            long_min  (a query running this many minutes is "long", 30)
-- Author   : Sandeep S. Bajwa · bajwaconsulting.com
-- =============================================================
-- ---------- Save current SQL*Plus settings ---------------------
SET TERMOUT OFF
STORE SET undo_snapshot_too_old_saved_settings.sql REPLACE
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

DEFINE days     = 4
DEFINE long_min = 30

COLUMN hdr_db  NEW_VALUE v_db  NOPRINT
COLUMN hdr_con NEW_VALUE v_con NOPRINT
SELECT SYS_CONTEXT('USERENV','DB_NAME') hdr_db, SYS_CONTEXT('USERENV','CON_NAME') hdr_con FROM dual;
TTITLE LEFT 'ORA-01555 snapshot too old   ' _DATE SKIP 1 LEFT 'Database: ' v_db '   Container: ' v_con SKIP 1 LEFT '=============================================' SKIP 1

-- ---------- 1. Undo settings ---------------------------------
COLUMN name  FORMAT a24 HEADING 'Parameter'
COLUMN value FORMAT a30 HEADING 'Value'
PROMPT
PROMPT 1. Undo parameters (good: undo_management AUTO; undo_retention above your longest query)
SELECT name, value
FROM   v$parameter
WHERE  name IN ('undo_management', 'undo_retention', 'undo_tablespace', 'db_block_size')
ORDER  BY name;

COLUMN con_id    FORMAT 990    HEADING 'Con'
COLUMN ts_name   FORMAT a20    HEADING 'Undo tablespace'
COLUMN retention FORMAT a12    HEADING 'Retention'
COLUMN size_gb   FORMAT 99,990.0 HEADING 'Size GB'
COLUMN max_gb    FORMAT 99,990.0 HEADING 'Max GB'
COLUMN autoext   FORMAT a7     HEADING 'Autoext'
PROMPT
PROMPT    Undo tablespaces (good: AUTOEXTEND YES with room to grow, or a fixed size big enough for section 3)
SELECT t.con_id,
       t.tablespace_name                                AS ts_name,
       t.retention,
       ROUND(SUM(f.bytes) / POWER(1024, 3), 1)          AS size_gb,
       ROUND(SUM(GREATEST(f.maxbytes, f.bytes)) / POWER(1024, 3), 1) AS max_gb,
       MAX(f.autoextensible)                            AS autoext
FROM   cdb_tablespaces t
       JOIN cdb_data_files f
         ON f.tablespace_name = t.tablespace_name AND f.con_id = t.con_id
WHERE  t.contents = 'UNDO'
GROUP  BY t.con_id, t.tablespace_name, t.retention
ORDER  BY t.con_id, t.tablespace_name;

-- ---------- 2. When did ORA-01555 happen? --------------------
COLUMN int_start    FORMAT a15         HEADING 'Interval start'
COLUMN maxquerylen  FORMAT 9,999,990   HEADING 'Longest|query s'
COLUMN tuned_ret    FORMAT 9,999,990   HEADING 'Undo kept|(tuned) s'
COLUMN ssolderrcnt  FORMAT 9,990       HEADING 'ORA-01555'
COLUMN nospace      FORMAT 9,990       HEADING 'Out of|space'
COLUMN unxpsteal    FORMAT 9,999,990   HEADING 'Unexpired|stolen'
COLUMN maxqueryid   FORMAT a13         HEADING 'Longest SQL_ID'
PROMPT
PROMPT 2. Ten-minute intervals with ORA-01555 or undo out of space, last ~4 days (good: no rows)
SELECT TO_CHAR(begin_time, 'DD-MON HH24:MI') AS int_start,
       maxquerylen,
       tuned_undoretention                   AS tuned_ret,
       ssolderrcnt,
       nospaceerrcnt                         AS nospace,
       unxpstealcnt                          AS unxpsteal,
       maxqueryid
FROM   v$undostat
WHERE  ssolderrcnt > 0 OR nospaceerrcnt > 0
ORDER  BY begin_time DESC;

-- ---------- 3. Longest query vs undo kept --------------------
COLUMN longest_min   FORMAT 999,990.0 HEADING 'Longest|query min'
COLUMN min_kept_min  FORMAT 999,990.0 HEADING 'Least undo|kept min'
COLUMN errs          FORMAT 9,990     HEADING 'ORA-01555|total'
COLUMN nospace_tot   FORMAT 9,990     HEADING 'Out of|space'
COLUMN suggest_ret   FORMAT 9,999,990 HEADING 'Suggested|undo_retention s'
COLUMN need_gb       FORMAT 99,990.0  HEADING 'Undo GB needed|at peak rate'
PROMPT
PROMPT 3. Summary of the last ~4 days (good: least undo kept > longest query, 0 errors)
PROMPT    Suggested undo_retention = longest query + 20%, rounded up to 5 minutes.
PROMPT    Undo GB needed = suggested retention x peak undo blocks per second x block size.
SELECT ROUND(MAX(u.maxquerylen) / 60, 1)          AS longest_min,
       ROUND(MIN(u.tuned_undoretention) / 60, 1)  AS min_kept_min,
       SUM(u.ssolderrcnt)                         AS errs,
       SUM(u.nospaceerrcnt)                       AS nospace_tot,
       CEIL(MAX(u.maxquerylen) * 1.2 / 300) * 300 AS suggest_ret,
       ROUND(CEIL(MAX(u.maxquerylen) * 1.2 / 300) * 300
             * MAX(u.undoblks / NULLIF((u.end_time - u.begin_time) * 86400, 0))
             * MAX(p.bs) / POWER(1024, 3), 1)     AS need_gb
FROM   v$undostat u
       CROSS JOIN (SELECT TO_NUMBER(value) bs FROM v$parameter WHERE name = 'db_block_size') p;

-- ---------- 4. The SQL behind it -----------------------------
COLUMN sql_id    FORMAT a13        HEADING 'SQL_ID'
COLUMN times     FORMAT 9,990      HEADING 'Intervals'
COLUMN max_s     FORMAT 9,999,990  HEADING 'Longest s'
COLUMN errs_with FORMAT 9,990      HEADING 'ORA-01555|in those'
COLUMN sql_text  FORMAT a80        HEADING 'SQL text (start)' WORD_WRAPPED
PROMPT
PROMPT 4. Longest-running SQL in each interval (MAXQUERYID) - fix the top ones first
PROMPT    (good: no SQL runs longer than undo_retention; text is blank if it left the cursor cache)
SELECT u.maxqueryid                        AS sql_id,
       COUNT(*)                            AS times,
       MAX(u.maxquerylen)                  AS max_s,
       SUM(u.ssolderrcnt)                  AS errs_with,
       MAX(s.sql_text)                     AS sql_text
FROM   v$undostat u
       LEFT JOIN (SELECT sql_id, MAX(SUBSTR(sql_text, 1, 160)) sql_text
                  FROM   v$sqlarea GROUP BY sql_id) s
         ON s.sql_id = u.maxqueryid
WHERE  u.maxqueryid IS NOT NULL
AND    u.maxquerylen >= 60
GROUP  BY u.maxqueryid
ORDER  BY SUM(u.ssolderrcnt) DESC, MAX(u.maxquerylen) DESC
FETCH FIRST 10 ROWS ONLY;

-- ---------- 5. Alert log -------------------------------------
COLUMN when_    FORMAT a15  HEADING 'When'
COLUMN sqlid    FORMAT a13  HEADING 'SQL_ID'
COLUMN duration FORMAT a10  HEADING 'Query s'
COLUMN msg      FORMAT a90  HEADING 'Message' WORD_WRAPPED
PROMPT
PROMPT 5. ORA-01555 in the alert log, last &days days (good: no rows)
SELECT TO_CHAR(originating_timestamp, 'DD-MON HH24:MI:SS')                  AS when_,
       REGEXP_SUBSTR(message_text, 'SQL ID: ([a-z0-9]+)', 1, 1, NULL, 1)     AS sqlid,
       REGEXP_SUBSTR(message_text, 'Query Duration=([0-9]+)', 1, 1, NULL, 1) AS duration,
       SUBSTR(REPLACE(message_text, CHR(10), ' '), 1, 180)                   AS msg
FROM   v$diag_alert_ext
WHERE  originating_timestamp > SYSTIMESTAMP - &days
AND    message_text LIKE '%ORA-01555%'
ORDER  BY originating_timestamp DESC
FETCH FIRST 30 ROWS ONLY;

-- ---------- 6. Long queries running now ----------------------
COLUMN sid       FORMAT 99990   HEADING 'SID'
COLUMN username  FORMAT a16     HEADING 'User'
COLUMN running   FORMAT 9,990.0 HEADING 'Running|min'
COLUMN ret_min   FORMAT 9,990.0 HEADING 'undo_retention|min'
COLUMN risk      FORMAT a12     HEADING 'Risk'
COLUMN program   FORMAT a30     HEADING 'Program' TRUNCATED
PROMPT
PROMPT 6. User queries active longer than &long_min minutes (good: no rows, or all well below undo_retention)
SELECT s.sid,
       s.username,
       s.sql_id,
       ROUND(s.last_call_et / 60, 1)                  AS running,
       ROUND(TO_NUMBER(p.value) / 60, 1)              AS ret_min,
       CASE WHEN s.last_call_et > TO_NUMBER(p.value) THEN 'AT RISK' ELSE 'ok' END AS risk,
       s.program
FROM   v$session s
       CROSS JOIN (SELECT value FROM v$parameter WHERE name = 'undo_retention') p
WHERE  s.type = 'USER'
AND    s.status = 'ACTIVE'
AND    s.last_call_et > &long_min * 60
ORDER  BY s.last_call_et DESC;

-- ---------- 7. Cartesian joins -------------------------------
COLUMN execs   FORMAT 9,999,990   HEADING 'Execs'
COLUMN ela_s   FORMAT 9,999,990.0 HEADING 'Elapsed s|per exec'
PROMPT
PROMPT 7. SQL in the cursor cache with MERGE JOIN CARTESIAN in its plan (good: no rows, or only tiny tables)
PROMPT    Usually a missing join condition or a missing column of a multi-column key.
SELECT a.sql_id,
       a.executions                                                    AS execs,
       ROUND(a.elapsed_time / 1e6 / GREATEST(a.executions, 1), 1)      AS ela_s,
       SUBSTR(a.sql_text, 1, 160)                                      AS sql_text
FROM   v$sqlarea a
WHERE  a.sql_id IN (SELECT p.sql_id
                    FROM   v$sql_plan p
                    WHERE  p.operation = 'MERGE JOIN'
                    AND    p.options   = 'CARTESIAN')
AND    a.parsing_schema_name NOT IN ('SYS', 'SYSTEM')
ORDER  BY a.elapsed_time / GREATEST(a.executions, 1) DESC
FETCH FIRST 10 ROWS ONLY;

-- ---------- 8. Stale statistics ------------------------------
COLUMN owner   FORMAT a20    HEADING 'Owner'
COLUMN stale   FORMAT 99,990 HEADING 'Stale'
COLUMN missing FORMAT 99,990 HEADING 'Never|analyzed'
PROMPT
PROMPT 8. Application schemas with stale or missing table statistics (good: no rows)
PROMPT    Details per table: tuning/sql/stats_health.sql in this repo.
SELECT s.con_id,
       s.owner,
       SUM(CASE WHEN s.stale_stats = 'YES' THEN 1 ELSE 0 END)   AS stale,
       SUM(CASE WHEN s.last_analyzed IS NULL THEN 1 ELSE 0 END) AS missing
FROM   cdb_tab_statistics s
       JOIN cdb_users u
         ON u.username = s.owner AND u.con_id = s.con_id
WHERE  u.oracle_maintained = 'N'
AND    s.object_type = 'TABLE'
AND    s.table_name NOT LIKE 'BIN$%'
GROUP  BY s.con_id, s.owner
HAVING SUM(CASE WHEN s.stale_stats = 'YES' OR s.last_analyzed IS NULL THEN 1 ELSE 0 END) > 0
ORDER  BY SUM(CASE WHEN s.stale_stats = 'YES' OR s.last_analyzed IS NULL THEN 1 ELSE 0 END) DESC;

-- ---------- 9. Fixes (printed, not run) ----------------------
PROMPT
PROMPT 9. Fixes - review, test, then run the ones that fit
PROMPT
PROMPT    Fix 1  Raise undo_retention above the longest query (section 3 "Suggested"):
PROMPT           ALTER SYSTEM SET undo_retention = 7200 SCOPE=BOTH SID='*';
PROMPT    Fix 2  Give undo room to keep it (section 3 "Undo GB needed"; out of space must stay 0):
PROMPT           ALTER TABLESPACE undotbs1 ADD DATAFILE SIZE 10G AUTOEXTEND ON MAXSIZE 32G;
PROMPT    Fix 3  Guarantee retention - careful: when undo is full, DML fails with ORA-30036:
PROMPT           ALTER TABLESPACE undotbs1 RETENTION GUARANTEE;
PROMPT    Fix 4  Make the SQL from sections 4-7 finish sooner:
PROMPT           - Cartesian product: add the missing join condition
PROMPT           - Missing join key: join on every column of the key
PROMPT           - Function on an indexed column, e.g. TRUNC(order_date) = ...:
PROMPT             use a range: order_date >= :d AND order_date < :d + 1
PROMPT           - Stale statistics: EXEC DBMS_STATS.GATHER_TABLE_STATS('SCHEMA','TABLE');
PROMPT           - COMMIT inside a cursor loop: commit once after the loop
PROMPT           Plan of one SQL_ID: SELECT * FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR('<sql_id>'));
PROMPT           or tuning/sql/sql_details.sql in this repo.
PROMPT

-- ---------- Restore SQL*Plus settings --------------------------
TTITLE OFF
BTITLE OFF
CLEAR BREAKS
CLEAR COMPUTES
CLEAR COLUMNS
UNDEFINE v_db v_con days long_min
SET TERMOUT OFF
@undo_snapshot_too_old_saved_settings.sql
SET TERMOUT ON
-- Linux/Unix; on Windows change "rm -f" to "del"
HOST rm -f undo_snapshot_too_old_saved_settings.sql
