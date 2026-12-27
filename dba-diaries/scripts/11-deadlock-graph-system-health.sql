/*
    DBA Diaries #6 - 11-deadlock-graph-system-health.sql
    SQL Server: deadlock graphs already captured by system_health.

    Diagnostic only. Reads the system_health Extended Events ring buffer.
    Permission needed: VIEW SERVER STATE.

    Scope: SQL Server and Azure SQL Managed Instance.
    Azure SQL Database is different - it uses the
    database_xml_deadlock_report event with database-scoped DMVs.
    Do not mix the two.

    Limitation: the ring buffer is small and rolls over.
    Old deadlocks disappear. For long-term capture, create a dedicated
    Extended Events session writing to a file target.
*/

WITH RingBuffer AS
(
    SELECT CAST(t.target_data AS XML) AS target_xml
    FROM sys.dm_xe_sessions AS s
    JOIN sys.dm_xe_session_targets AS t
        ON t.event_session_address = s.address
    WHERE s.name = N'system_health'
      AND t.target_name = N'ring_buffer'
)
SELECT
    n.value('(@timestamp)[1]', 'datetime2') AS event_time_utc,
    n.value('(data[@name="xml_report"]/value/deadlock/victim-list/victimProcess/@id)[1]',
            'nvarchar(128)')                AS victim_process_id,
    n.query('(data[@name="xml_report"]/value/deadlock)[1]')
                                            AS deadlock_graph
FROM RingBuffer
CROSS APPLY target_xml.nodes(
    '/RingBufferTarget/event[@name="xml_deadlock_report"]'
) AS q(n)
ORDER BY event_time_utc DESC;

-- How to read the deadlock graph:
-- * victim-list   : which process SQL Server chose as victim (error 1205).
-- * process-list  : each session, its query, isolation level,
--                   lock mode it holds and lock mode it is waiting for.
-- * resource-list : the objects / keys / pages in the cycle,
--                   who owns them and who is waiting for them.
--
-- Evidence first: read the graph before changing code or indexes.
-- The graph tells you the access order that created the cycle.
