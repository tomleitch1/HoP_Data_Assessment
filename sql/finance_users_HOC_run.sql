USE Agresso_HoC;

-- ============================================================
-- FINANCE SYSTEM USERS (Seq 8) — aaguser
-- HOW TO RUN : SSMS, server mdata837, database Agresso_HoC
-- OUTPUT     : data/users/finance_users_HOC.csv
-- NOTE       : SELECT * until the column list has been reviewed
--              (see users_approvers_bank_profiling_HOC.sql).
--              Users are usually global, so no client filter.
-- ============================================================
SELECT *
FROM aaguser
ORDER BY user_id;
