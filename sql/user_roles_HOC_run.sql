USE Agresso_HoC;

-- ============================================================
-- USER ↔ ROLE LINKS (Seq 8/9) — aagaccess
-- HOW TO RUN : SSMS, server mdata837, database Agresso_HoC
-- OUTPUT     : data/users/user_roles_HOC.csv
-- NOTE       : If profiling shows a `client` column, uncomment the
--              filter to keep CA and CM only.
--              Parliament: many users only hold HR roles (absence /
--              payroll viewing) and likely won't need migrating.
-- ============================================================
SELECT *
FROM aagaccess
-- WHERE client IN ('CA', 'CM')
ORDER BY user_id, role_id;
