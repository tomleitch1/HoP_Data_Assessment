USE Agresso_HoC;

-- ============================================================
-- USERS / ROLES / APPROVERS / PARLIAMENT BANK ACCOUNTS — EXPLORATORY
-- Database : Agresso_HoC (server mdata837)
-- Scope    : HoC only. Seq 6 (Bank Accounts), Seq 8 (Finance
--            System Users), Seq 9 (Finance Approvers).
-- Tables named by Parliament:
--   aaguser        - Users
--   aagaccess      - User links to roles
--   acrbankacc     - Bank account information
--   aagflexiheader - Header table for flexi-field group definition
--   aagflexidetail - Details for flexi-field group definition
--   HAISCODEAPPR   - Flexi-field group holding approvers
--
-- HOW TO USE
--   Run each section on its own (highlight + F5) and note the
--   results before running the extracts (*_HOC_run.sql). The
--   column lists in sections 2 tell us what to keep; the extracts
--   use SELECT * until we've seen them.
--
-- SECTIONS
--   1. Do the tables exist, and how many rows?
--   2. Column schemas
--   3. Client codes per table
--   4. Sample rows
--   5. HAISCODEAPPR: find where the approver VALUES are stored
--   6. Users: status / date validity profile
--   7. Roles: which roles are most common
-- ============================================================


-- ============================================================
-- SECTION 1 — Table existence and row counts
-- ============================================================
SELECT t.name AS table_name, SUM(p.rows) AS row_count
FROM sys.tables t
JOIN sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1)
WHERE t.name IN ('aaguser', 'aagaccess', 'aaguserdetail', 'acrbankacc',
                 'aagflexiheader', 'aagflexidetail')
   OR t.name LIKE '%haiscodeappr%'
GROUP BY t.name
ORDER BY t.name;


-- ============================================================
-- SECTION 2 — Column schemas (one result set for all tables)
-- ============================================================
SELECT TABLE_NAME, ORDINAL_POSITION, COLUMN_NAME, DATA_TYPE, CHARACTER_MAXIMUM_LENGTH
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_NAME IN ('aaguser', 'aagaccess', 'aaguserdetail', 'acrbankacc',
                     'aagflexiheader', 'aagflexidetail')
   OR TABLE_NAME LIKE '%haiscodeappr%'
ORDER BY TABLE_NAME, ORDINAL_POSITION;


-- ============================================================
-- SECTION 3 — Client codes per table
-- Run only the lines for tables that Section 2 shows have a
-- `client` column. Users are often global (no client column).
-- ============================================================
SELECT 'aagaccess'      AS tbl, client, COUNT(*) AS n FROM aagaccess      GROUP BY client;
SELECT 'acrbankacc'     AS tbl, client, COUNT(*) AS n FROM acrbankacc     GROUP BY client;
SELECT 'aagflexiheader' AS tbl, client, COUNT(*) AS n FROM aagflexiheader GROUP BY client;
SELECT 'aagflexidetail' AS tbl, client, COUNT(*) AS n FROM aagflexidetail GROUP BY client;


-- ============================================================
-- SECTION 4 — Sample rows
-- ============================================================
SELECT TOP 50 * FROM aaguser;
SELECT TOP 50 * FROM aagaccess;
SELECT TOP 50 * FROM acrbankacc;
SELECT TOP 50 * FROM aagflexiheader;
SELECT TOP 50 * FROM aagflexidetail;


-- ============================================================
-- SECTION 5 — HAISCODEAPPR flexi-field group
-- aagflexiheader / aagflexidetail hold the DEFINITION of the
-- group (which fields it has). The approver values themselves
-- are normally stored in a separate table named after the group,
-- usually afx + group name (e.g. afxhaiscodeappr).
-- ============================================================

-- 5a. The group definition (find the column that holds the group
--     name in Section 2 if the WHERE below errors, e.g. flexi_id,
--     flexi_group, table_name)
SELECT * FROM aagflexiheader WHERE CAST(flexi_id AS varchar(50)) LIKE '%HAISCODEAPPR%';
SELECT * FROM aagflexidetail WHERE CAST(flexi_id AS varchar(50)) LIKE '%HAISCODEAPPR%';

-- 5b. Find the values table (any table whose name contains the group)
SELECT name FROM sys.tables
WHERE name LIKE '%haiscodeappr%' OR name LIKE 'afx%'
ORDER BY name;

-- 5c. Once 5b gives the table name, sample it, e.g.
-- SELECT TOP 50 * FROM afxhaiscodeappr;
-- SELECT COUNT(*) FROM afxhaiscodeappr;


-- ============================================================
-- SECTION 6 — Users: status and validity dates
-- Adjust column names to match Section 2 (common ones: status,
-- date_from, date_to, last_update).
-- ============================================================
SELECT status, COUNT(*) AS users FROM aaguser GROUP BY status;

SELECT
    SUM(CASE WHEN date_to IS NULL OR date_to >= GETDATE() THEN 1 ELSE 0 END) AS valid_today,
    SUM(CASE WHEN date_to <  GETDATE() THEN 1 ELSE 0 END)                    AS expired,
    MIN(last_update) AS oldest_update,
    MAX(last_update) AS newest_update
FROM aaguser;


-- ============================================================
-- SECTION 7 — Roles: most common, and users per role
-- ============================================================
SELECT role_id, COUNT(DISTINCT user_id) AS users
FROM aagaccess
GROUP BY role_id
ORDER BY users DESC;
