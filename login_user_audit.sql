/* =============================================================================
   SQL Server Login & User Sync + Permissions Audit
   Covers:
     - SQL logins (type S)
     - Windows users / groups (types U, G)
     - Contained DB users   (authentication_type = 2)
     - Azure AD users       (types E, X)
     - Orphaned users, SID mismatches, disabled logins
     - DB role membership, server role membership, explicit permissions
     - Logins that have no user in any DB (reverse check)
   ============================================================================= */

SET NOCOUNT ON;

IF OBJECT_ID('tempdb..#UserSync')        IS NOT NULL DROP TABLE #UserSync;
IF OBJECT_ID('tempdb..#DbRoles')         IS NOT NULL DROP TABLE #DbRoles;
IF OBJECT_ID('tempdb..#DbPerms')         IS NOT NULL DROP TABLE #DbPerms;
IF OBJECT_ID('tempdb..#SrvRoles')        IS NOT NULL DROP TABLE #SrvRoles;
IF OBJECT_ID('tempdb..#LoginsNoUser')    IS NOT NULL DROP TABLE #LoginsNoUser;

CREATE TABLE #UserSync (
    DatabaseName    SYSNAME,
    DatabaseUser    SYSNAME,
    UserType        VARCHAR(60),
    AuthType        VARCHAR(30),
    LoginName       SYSNAME NULL,
    LoginDisabled   BIT      NULL,
    DefaultSchema   SYSNAME  NULL,
    Status          VARCHAR(60),
    Severity        TINYINT,           -- 1=Critical, 2=Warning, 9=OK
    FixCommand      NVARCHAR(MAX)
);

CREATE TABLE #DbRoles  (DatabaseName SYSNAME, PrincipalName SYSNAME, RoleName SYSNAME);
CREATE TABLE #DbPerms  (DatabaseName SYSNAME, PrincipalName SYSNAME,
                        PermissionState VARCHAR(20), PermissionName VARCHAR(128),
                        ObjectName NVARCHAR(512));

DECLARE @dbName SYSNAME, @sql NVARCHAR(MAX);

DECLARE db_cur CURSOR LOCAL FAST_FORWARD FOR
SELECT name
FROM   sys.databases
WHERE  state_desc      = 'ONLINE'
  AND  HAS_DBACCESS(name) = 1
  AND  is_read_only    = 0
  AND  database_id     > 4;          -- skip master/model/msdb/tempdb

OPEN db_cur;
FETCH NEXT FROM db_cur INTO @dbName;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'
USE ' + QUOTENAME(@dbName) + N';

INSERT INTO #UserSync
SELECT
    DB_NAME(),
    dp.name,
    dp.type_desc,
    dp.authentication_type_desc,
    sp.name,
    sp.is_disabled,
    dp.default_schema_name,
    CASE
        WHEN dp.authentication_type = 2          THEN ''CONTAINED USER (no login needed)''
        WHEN dp.type IN (''E'',''X'')            THEN ''AZURE AD - check externally''
        WHEN sp.sid IS NULL                      THEN ''ORPHANED - LOGIN MISSING''
        WHEN dp.sid <> sp.sid                    THEN ''SID MISMATCH''
        WHEN sp.is_disabled = 1                  THEN ''LOGIN DISABLED''
        ELSE ''OK''
    END,
    CASE
        WHEN dp.authentication_type = 2          THEN 9
        WHEN dp.type IN (''E'',''X'')            THEN 9
        WHEN sp.sid IS NULL                      THEN 1
        WHEN dp.sid <> sp.sid                    THEN 1
        WHEN sp.is_disabled = 1                  THEN 2
        ELSE 9
    END,
    CASE
        /* Orphaned SQL user: try re-map first, or recreate with original SID */
        WHEN sp.sid IS NULL AND dp.type = ''S'' THEN
            ''-- If login of same name exists: ALTER USER '' + QUOTENAME(dp.name) +
            '' WITH LOGIN = '' + QUOTENAME(dp.name) + ''; '' + CHAR(13) +
            ''-- Otherwise recreate: CREATE LOGIN '' + QUOTENAME(dp.name) +
            '' WITH PASSWORD = N''''<set>'''', SID = '' +
            CONVERT(VARCHAR(100), dp.sid, 1) +
            '', CHECK_POLICY = ON;''
        /* Orphaned Windows user/group: must create the login first */
        WHEN sp.sid IS NULL AND dp.type IN (''U'',''G'') THEN
            ''CREATE LOGIN '' + QUOTENAME(dp.name) + '' FROM WINDOWS;'' + CHAR(13) +
            ''ALTER USER ''  + QUOTENAME(dp.name) +
            '' WITH LOGIN = '' + QUOTENAME(dp.name) + '';''
        /* SID mismatch: real fix, not a comment */
        WHEN dp.sid <> sp.sid THEN
            ''ALTER USER '' + QUOTENAME(dp.name) +
            '' WITH LOGIN = '' + QUOTENAME(sp.name) + '';''
        WHEN sp.is_disabled = 1 THEN
            ''-- Login disabled: ALTER LOGIN '' + QUOTENAME(sp.name) + '' ENABLE;''
        ELSE NULL
    END
FROM   sys.database_principals dp
LEFT JOIN master.sys.server_principals sp ON dp.sid = sp.sid
WHERE  dp.type IN (''S'',''U'',''G'',''E'',''X'')
  AND  dp.principal_id > 4
  AND  dp.is_fixed_role = 0
  AND  dp.name NOT IN (''dbo'',''guest'',''INFORMATION_SCHEMA'',''sys'',''public'');

INSERT INTO #DbRoles
SELECT DB_NAME(), m.name, r.name
FROM   sys.database_role_members rm
JOIN   sys.database_principals r ON rm.role_principal_id   = r.principal_id
JOIN   sys.database_principals m ON rm.member_principal_id = m.principal_id
WHERE  m.type IN (''S'',''U'',''G'',''E'',''X'');

INSERT INTO #DbPerms
SELECT DB_NAME(), dp.name, perm.state_desc, perm.permission_name,
       CASE perm.class
            WHEN 0 THEN ''DATABASE''
            WHEN 1 THEN COALESCE(OBJECT_SCHEMA_NAME(perm.major_id) + ''.'' +
                                 OBJECT_NAME(perm.major_id),''<obj?>'')
            WHEN 3 THEN ''SCHEMA::'' + SCHEMA_NAME(perm.major_id)
            ELSE        ''CLASS '' + CAST(perm.class AS VARCHAR(10))
       END
FROM   sys.database_permissions perm
JOIN   sys.database_principals dp ON perm.grantee_principal_id = dp.principal_id
WHERE  dp.type IN (''S'',''U'',''G'',''E'',''X'');
';

    BEGIN TRY
        EXEC sp_executesql @sql;
    END TRY
    BEGIN CATCH
        INSERT INTO #UserSync (DatabaseName, DatabaseUser, UserType, Status, Severity)
        VALUES (@dbName, N'(error)', 'N/A',
                'COULD NOT INSPECT: ' + ERROR_MESSAGE(), 2);
    END CATCH;

    FETCH NEXT FROM db_cur INTO @dbName;
END;
CLOSE db_cur; DEALLOCATE db_cur;

/* Server-level role membership */
SELECT  sp.name      AS LoginName,
        sp.type_desc AS LoginType,
        sp.is_disabled,
        r.name       AS ServerRole
INTO    #SrvRoles
FROM    sys.server_role_members rm
JOIN    sys.server_principals  r  ON rm.role_principal_id   = r.principal_id
JOIN    sys.server_principals  sp ON rm.member_principal_id = sp.principal_id
WHERE   sp.type IN ('S','U','G');

/* Reverse check: logins that exist but have no user in any audited DB */
SELECT  sp.name AS LoginName, sp.type_desc, sp.is_disabled, sp.create_date
INTO    #LoginsNoUser
FROM    sys.server_principals sp
WHERE   sp.type IN ('S','U','G')
  AND   sp.name NOT LIKE '##%'
  AND   sp.name NOT LIKE 'NT SERVICE\%'
  AND   sp.name NOT LIKE 'NT AUTHORITY\%'
  AND   sp.principal_id > 1
  AND   NOT EXISTS (SELECT 1 FROM #UserSync u WHERE u.LoginName = sp.name);

/* ======================= OUTPUT ======================= */
SELECT '1. User <-> Login Sync'         AS Report, * FROM #UserSync
ORDER BY Severity, DatabaseName, DatabaseUser;

SELECT '2. DB Role Membership'          AS Report, * FROM #DbRoles
ORDER BY DatabaseName, PrincipalName, RoleName;

SELECT '3. Server Role Membership'      AS Report, * FROM #SrvRoles
ORDER BY LoginName, ServerRole;

SELECT '4. Explicit DB Permissions'     AS Report, * FROM #DbPerms
ORDER BY DatabaseName, PrincipalName, PermissionName;

SELECT '5. Logins With No DB User'      AS Report, * FROM #LoginsNoUser
ORDER BY LoginName;
