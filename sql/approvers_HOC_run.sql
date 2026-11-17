USE Agresso_HoC;

-- ============================================================
-- FINANCE APPROVERS (Seq 9) — HAISCODEAPPR flexi-field group
-- HOW TO RUN : SSMS, server mdata837, database Agresso_HoC
-- OUTPUTS    : data/users/approver_flexi_header_HOC.csv  (query 1)
--              data/users/approver_flexi_detail_HOC.csv  (query 2)
--              data/users/approvers_HOC.csv              (query 3)
-- NOTE       : Queries 1-2 are the group DEFINITION. Query 3 is the
--              approver values; confirm the table name with Section 5
--              of users_approvers_bank_profiling_HOC.sql first (it is
--              normally afx + group name). Replace flexi_id below if
--              profiling shows a different group-name column.
-- ============================================================

-- 1. Group header
SELECT *
FROM aagflexiheader
WHERE CAST(flexi_id AS varchar(50)) = 'HAISCODEAPPR';

-- 2. Group fields
SELECT *
FROM aagflexidetail
WHERE CAST(flexi_id AS varchar(50)) = 'HAISCODEAPPR';

-- 3. Approver values (table name to confirm)
SELECT *
FROM afxhaiscodeappr
WHERE client IN ('CA', 'CM');
