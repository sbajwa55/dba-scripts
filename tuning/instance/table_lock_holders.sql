-- =============================================================
-- Script   : table_lock_holders.sql
-- Purpose  : ORA-00054 "resource busy and acquire with NOWAIT"
--            (YouTube "Script of the Week"): who holds a lock on one
--            table, what they are running (or ran last), how old and
--            how big their open transaction is, a kill-or-wait hint,
--            who is queued behind them, and the KILL commands
--            (printed, not run). Blocking-tree scripts show nothing
--            for ORA-00054 because a NOWAIT statement never waits.
-- Section  : Tuning / Instance
-- Database : Oracle 12.2, 19c, 21c (CDB or non-CDB; RAC and Exadata)
-- Run as   : SYSTEM or a user with SELECT_CATALOG_ROLE
-- Where    : The PDB (or non-CDB) that holds the table. RAC: covers
--            all instances (GV$ views).
-- Changes  : None (read-only)
-- Licence  : No extra pack needed (no ASH/AWR)
-- Client   : SQL*Plus      Usage: SQL> @table_lock_holders.sql <OWNER> <TABLE>
-- Settings : Owner and table name are the two arguments.
-- Author   : Sandeep S. Bajwa · bajwaconsulting.com
-- =============================================================
DEFINE owner = '&1'
DEFINE tab   = '&2'
-- ---------- Save current SQL*Plus settings ---------------------
SET TERMOUT OFF
STORE SET table_lock_holders_saved_settings.sql REPLACE
SET TERMOUT ON

SET PAGESIZE 200
SET LINESIZE 220
SET FEEDBACK OFF
SET VERIFY OFF
SET HEADING ON
SET TRIMOUT ON
SET TRIMSPOOL ON
SET TAB OFF
SET UNDERLINE =

COLUMN hdr_db  NEW_VALUE v_db  NOPRINT
COLUMN hdr_con NEW_VALUE v_con NOPRINT
SELECT SYS_CONTEXT('USERENV','DB_NAME') hdr_db, SYS_CONTEXT('USERENV','CON_NAME') hdr_con FROM dual;
TTITLE LEFT 'Lock holders on &owner..&tab   ' _DATE SKIP 1 LEFT 'Database: ' v_db '   Container: ' v_con SKIP 1 LEFT '=============================================' SKIP 1

-- ---------- 1. Who holds a lock on the table -----------------
COLUMN who       FORMAT a12      HEADING 'Inst:SID'
COLUMN serial#   FORMAT 999990   HEADING 'Serial#'
COLUMN username  FORMAT a16      HEADING 'User'
COLUMN status    FORMAT a8       HEADING 'Status'
COLUMN lmode     FORMAT a14      HEADING 'Lock mode'
COLUMN idle_min  FORMAT 99,990.0 HEADING 'Idle|min'
COLUMN machine   FORMAT a24      HEADING 'Machine' TRUNCATED
COLUMN program   FORMAT a28      HEADING 'Program' TRUNCATED
PROMPT
PROMPT 1. Sessions holding a lock on &owner..&tab (good: no rows - then retry the DDL)
SELECT s.inst_id || ':' || s.sid                    AS who,
       s.serial#,
       s.username,
       s.status,
       DECODE(l.locked_mode, 1,'Null', 2,'Row share', 3,'Row exclusive', 4,'Share',
                             5,'Share row ex', 6,'Exclusive', TO_CHAR(l.locked_mode)) AS lmode,
       ROUND(s.last_call_et / 60, 1)                AS idle_min,
       s.machine,
       s.program
FROM   gv$locked_object l
       JOIN dba_objects o ON o.object_id = l.object_id
       JOIN gv$session  s ON s.inst_id = l.inst_id AND s.sid = l.session_id
WHERE  o.owner       = UPPER('&owner')
AND    o.object_name = UPPER('&tab')
ORDER  BY s.last_call_et DESC;

-- ---------- 2. What they run and their open transaction ------
COLUMN sql_id    FORMAT a13          HEADING 'SQL_ID'
COLUMN txn_min   FORMAT 99,990.0     HEADING 'Txn open|min'
COLUMN undo_rows FORMAT 999,999,990  HEADING 'Undo rows|to roll back'
COLUMN undo_mb   FORMAT 99,990.0     HEADING 'Undo MB'
COLUMN hint      FORMAT a34          HEADING 'Kill or wait?'
COLUMN sql_text  FORMAT a70          HEADING 'SQL running now (or last run)' WORD_WRAPPED
PROMPT
PROMPT 2. What each holder is running, and what killing it would roll back
PROMPT    INACTIVE + idle a long time + few undo rows = usually a forgotten COMMIT (contact owner, then kill).
PROMPT    ACTIVE, or many undo rows = a real job; rolling it back can take as long as it ran (wait or ask).
SELECT s.inst_id || ':' || s.sid                                        AS who,
       s.status,
       NVL(s.sql_id, s.prev_sql_id)                                     AS sql_id,
       ROUND((SYSDATE - t.start_date) * 1440, 1)                        AS txn_min,
       t.used_urec                                                      AS undo_rows,
       ROUND(t.used_ublk * p.bs / POWER(1024, 2), 1)                    AS undo_mb,
       CASE WHEN t.addr IS NULL                     THEN 'no open txn (DDL/LOCK TABLE?)'
            WHEN s.status = 'ACTIVE'                THEN 'running: wait or ask owner'
            WHEN t.used_urec > 1000000              THEN 'big rollback if killed: wait'
            WHEN s.last_call_et > 600               THEN 'forgotten COMMIT? contact, kill'
            ELSE 'recent: give it a minute' END                         AS hint,
       (SELECT SUBSTR(q.sql_text, 1, 200) FROM gv$sql q
        WHERE  q.inst_id = s.inst_id AND q.sql_id = NVL(s.sql_id, s.prev_sql_id)
        AND    ROWNUM = 1)                                              AS sql_text
FROM   gv$locked_object l
       JOIN dba_objects o ON o.object_id = l.object_id
       JOIN gv$session  s ON s.inst_id = l.inst_id AND s.sid = l.session_id
       LEFT JOIN gv$transaction t ON t.inst_id = s.inst_id AND t.addr = s.taddr
       CROSS JOIN (SELECT TO_NUMBER(value) bs FROM v$parameter WHERE name = 'db_block_size') p
WHERE  o.owner       = UPPER('&owner')
AND    o.object_name = UPPER('&tab')
ORDER  BY t.start_date;

-- ---------- 3. Who is queued behind them ---------------------
COLUMN blocker  FORMAT a12      HEADING 'Blocked by'
COLUMN event    FORMAT a34      HEADING 'Waiting on'
COLUMN wait_s   FORMAT 9,999,990 HEADING 'Waiting s'
PROMPT
PROMPT 3. Sessions waiting behind the lock holders (good: no rows; a queue means users are stuck now)
PROMPT    For a full tree across the database run tuning/instance/blocking_lock_tree.sql.
SELECT w.inst_id || ':' || w.sid                       AS who,
       w.username,
       w.blocking_instance || ':' || w.blocking_session AS blocker,
       w.event,
       w.seconds_in_wait                                AS wait_s,
       w.sql_id
FROM   gv$session w
WHERE  (w.blocking_instance, w.blocking_session) IN
       (SELECT l.inst_id, l.session_id
        FROM   gv$locked_object l JOIN dba_objects o ON o.object_id = l.object_id
        WHERE  o.owner = UPPER('&owner') AND o.object_name = UPPER('&tab'))
ORDER  BY w.seconds_in_wait DESC;

-- ---------- 4. Commands (printed, not run) -------------------
COLUMN kill_cmd FORMAT a70 HEADING 'Command to end a holder (review first!)'
PROMPT
SELECT DISTINCT 'ALTER SYSTEM KILL SESSION ' || CHR(39) || s.sid || ',' || s.serial# || ',@' || s.inst_id
       || CHR(39) || ' IMMEDIATE;' AS kill_cmd
FROM   gv$locked_object l
       JOIN dba_objects o ON o.object_id = l.object_id
       JOIN gv$session  s ON s.inst_id = l.inst_id AND s.sid = l.session_id
WHERE  o.owner = UPPER('&owner') AND o.object_name = UPPER('&tab');

PROMPT
PROMPT Avoid ORA-00054 next time:
PROMPT   Let DDL wait instead of failing:  ALTER SESSION SET ddl_lock_timeout = 60;
PROMPT   Use online operations:            CREATE INDEX ... ONLINE;  ALTER TABLE ... MOVE ONLINE;
PROMPT   OLTP: run DDL in a quiet window.  DSS/ETL: chain loads and maintenance with DBMS_SCHEDULER.
PROMPT Killing a session rolls back its open transaction. Watch it with:
PROMPT   SELECT used_urec FROM gv$transaction WHERE addr = (SELECT taddr FROM gv$session WHERE sid = <sid>);
PROMPT

-- ---------- Restore SQL*Plus settings --------------------------
TTITLE OFF
BTITLE OFF
CLEAR BREAKS
CLEAR COMPUTES
CLEAR COLUMNS
UNDEFINE v_db v_con owner tab 1 2
SET TERMOUT OFF
@table_lock_holders_saved_settings.sql
SET TERMOUT ON
-- Linux/Unix; on Windows change "rm -f" to "del"
HOST rm -f table_lock_holders_saved_settings.sql
