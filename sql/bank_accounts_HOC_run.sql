USE Agresso_HoC;

-- ============================================================
-- PARLIAMENT BANK ACCOUNTS (Seq 6) — acrbankacc
-- HOW TO RUN : SSMS, server mdata837, database Agresso_HoC
-- OUTPUT     : data/banking/bank_accounts_HOC.csv
-- NOTE       : Import via Excel Data > From Text/CSV and set sort
--              code / account number columns to Text, or leading
--              zeros are lost.
-- ============================================================
SELECT *
FROM acrbankacc
WHERE client IN ('CA', 'CM')
ORDER BY client, 2;
