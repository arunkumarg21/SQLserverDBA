/*
    DBA Diaries #7 - 13-lock-escalation-xe.sql
    SQL Server: capture lock escalation events with Extended Events.

    Why: DMVs show a snapshot. The lock_escalation event is evidence -
    it fires when escalation actually happens. Microsoft guidance:
    if no lock_escalation events occur during your blocking window,
    lock escalation is not the cause of that blocking.

    Scope: SQL Server and Azure SQL Managed Instance (server-scoped
    session). Azure SQL Database uses database-scoped event sessions
    with different syntax - do not run this there unchanged.

    Permission needed: ALTER ANY EVENT SESSION (or equivalent).
    Review before running in production. The session below is small:
    one event, ring buffer target. For long-term capture, use a file
    target instead - the ring buffer rolls over and old events are lost.

    Steps:
    1. Create and start the session (run once).
    2. Wait for / reproduce the blocking window.
    3. Read events back with the query at the end.
    4. Stop and drop the session when done (commands at the end,
       commented out so nothing is dropped by accident).
*/

-- 1) Create the session ------------------------------------------------------
IF NOT EXISTS (
    SELECT 1
    FROM sys.server_event_sessions
    WHERE name = N'DBA_Diaries_LockEscalation'
)
BEGIN
    CREATE EVENT SESSION [DBA_Diaries_LockEscalation]
    ON SERVER
    ADD EVENT sqlserver.lock_escalation
    (
        ACTION
        (
            sqlserver.session_id,
            sqlserver.database_name,
            sqlserver.sql_text
        )
    )
    ADD TARGET package0.ring_buffer
    (
        SET max_memory = 4096   -- KB
    )
    WITH
    (
        MAX_DISPATCH_LATENCY = 5 SECONDS,
        TRACK_CAUSALITY = OFF,
        STARTUP_STATE = OFF
    );
END
GO

-- 2) Start it ----------------------------------------------------------------
IF NOT EXISTS (
    SELECT 1
    FROM sys.dm_xe_sessions
    WHERE name = N'DBA_Diaries_LockEscalation'
)
BEGIN
    ALTER EVENT SESSION [DBA_Diaries_LockEscalation]
    ON SERVER
    STATE = START;
END
GO

-- 3) Read captured escalation events -----------------------------------------
--    Run after the blocking window. Each row = one escalation event.
--    event_data XML holds the details (object, lock count, reason:
--    lock threshold vs memory threshold) plus the actions above.
WITH RingBuffer AS
(
    SELECT CAST(t.target_data AS XML) AS target_xml
    FROM sys.dm_xe_sessions AS s
    JOIN sys.dm_xe_session_targets AS t
        ON t.event_session_address = s.address
    WHERE s.name = N'DBA_Diaries_LockEscalation'
      AND t.target_name = N'ring_buffer'
)
SELECT
    n.value('(@timestamp)[1]', 'datetime2') AS event_time_utc,
    n.query('.')                            AS event_data
FROM RingBuffer
CROSS APPLY target_xml.nodes(
    '/RingBufferTarget/event[@name="lock_escalation"]'
) AS q(n)
ORDER BY event_time_utc DESC;
GO

-- 4) Cleanup when finished (uncomment deliberately) ---------------------------
-- ALTER EVENT SESSION [DBA_Diaries_LockEscalation] ON SERVER STATE = STOP;
-- DROP EVENT SESSION [DBA_Diaries_LockEscalation] ON SERVER;

-- How to use the evidence:
-- * Events at the blocking time + head blocker holding OBJECT S/X
--   (script 12) = escalation is confirmed. Fix the statement:
--   batch below 5,000 locks, index the access path, shorten the
--   transaction.
-- * No events during blocking = look elsewhere: head blocker,
--   sleeping open transaction, deadlock (Episodes #4 and #6).
-- * Repeated events on the same table/statement = your repeat
--   offender list. Fix that job first, not the whole server.
