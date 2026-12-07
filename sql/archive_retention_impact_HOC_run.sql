/* =============================================================================
   ARCHIVE REQUIREMENTS - DATA BEYOND RETENTION PER UNIT4 TABLE (HoC)
   =============================================================================
   HOW TO RUN
     Server:   mdata837
     Database: Agresso_HoC
     Output:   no file needed - copy the result grids into Excel.

   WHAT IT ANSWERS
     If HAIS were cut back to the signed-off retention periods, how much
     data would go? High level: rows (and £ where it means something) per
     table, plus a by-financial-year profile. Not a line-by-line list.

   CUTOFF CONVENTION (change @ref_date below if needed)
     Measured from @ref_date = 1 July 2028 (go-live), which sits in
     FY2028/29. "N+1 years" keeps the current FY plus N prior FYs:
       6+1 years -> keep from 1 Apr 2022, anything earlier is beyond
       3+1 years -> keep from 1 Apr 2025
       20 years  -> keep from 1 Apr 2008
     Periods are YYYYPP, start-year convention (202201 = April 2022).

   CLIENTS
     CA and CM only. Fixed asset tables are CA only.

   RULES PER TABLE (from the archive requirements sheet)
     agltransact  Signed off as full history, so nothing goes. Shown as
                  "what 6+1 would remove", with the part on asset accounts
                  (1xx00 cost/valuation, 1xx15 accumulated depreciation,
                  70000 revaluation reserve) split out.
     asuheader    6+1 since last used, active kept: not active (status
                  <> 'N'), no open items, no history since the cutoff.
     asutrans     Kept (open items are migrated). Items older than 6+1 are
                  shown as a review list, not a deletion.
     asuhistr     20 years, by voucher_date.
     acuheader    3+1, same "last used" logic as suppliers.
     acutrans     As asutrans (review list).
     acuhistr     6+1, by voucher_date.
     apoheader    6+1 by order_date, closed POs only (F, C, T). Live POs
                  (O, N, A) are kept whatever their age.
     apodetail    6+1 by order_date, lines on closed POs only.
     algdelivery  6+1 by the first date column found. Not limited to
                  closed POs (no confirmed link to the PO tables).
     apltransact  6+1 by period.
     aagfunds     6+1 by the first date/period column found.
     aatasset     6+1 of closed assets: status 'C' and no asset
                  transaction since the cutoff.
     aattrans     6+1 by trans_date. Land & buildings and heritage assets
                  are kept in full, but they are NOT split out here, so
                  this overstates what would go.
     aatassetbook Rows for the aatasset deletion candidates above.
     attheader / attdetail / algtrans  6+1 by the first date column found.
     Reporting trees, the document archive and offline spreadsheets are
     not Unit4 transaction tables and are left out.

   HOW TO READ THE RESULTS
     Result 1 (summary): one row per table. rows_beyond = rows that would
       go under the rule. date_basis shows which column was used. Any
       missing table or column shows as a note, not a failure.
     Result 2 (profile): rows per table per financial year. status says
       whether that year is kept, beyond retention, or partly beyond (e.g.
       closed POs go but live POs from the same year are kept).
     Financial year comes from the date column in Result 1's date_basis:
       a date is shifted back 3 months (April-March year); a YYYYPP period
       is divided by 100. FY2025/26 = 1 Apr 2025 to 31 Mar 2026.

   Read-only. Uses NOLOCK. Each table is scanned once (agltransact may take
   a few minutes).
   ============================================================================= */

USE Agresso_HoC;

-- Drop leftovers from an earlier run in their own batch, so the script
-- isn't compiled against old temp table definitions.
IF OBJECT_ID('tempdb..#rules')         IS NOT NULL DROP TABLE #rules;
IF OBJECT_ID('tempdb..#counts')        IS NOT NULL DROP TABLE #counts;
IF OBJECT_ID('tempdb..#run')           IS NOT NULL DROP TABLE #run;
IF OBJECT_ID('tempdb..#supplier_keep') IS NOT NULL DROP TABLE #supplier_keep;
IF OBJECT_ID('tempdb..#customer_keep') IS NOT NULL DROP TABLE #customer_keep;
IF OBJECT_ID('tempdb..#asset_delete')  IS NOT NULL DROP TABLE #asset_delete;
IF OBJECT_ID('tempdb..#po_closed')     IS NOT NULL DROP TABLE #po_closed;
GO

SET NOCOUNT ON;

DECLARE @ref_date      date = '20280701';   -- go-live
DECLARE @fy_start_year int  = YEAR(@ref_date) - CASE WHEN MONTH(@ref_date) < 4 THEN 1 ELSE 0 END;
DECLARE @cut6          date = DATEFROMPARTS(@fy_start_year - 6, 4, 1);
DECLARE @cut3          date = DATEFROMPARTS(@fy_start_year - 3, 4, 1);

/* ---------------------------------------------------------------------------
   Helper lists for the rules that depend on other tables
   --------------------------------------------------------------------------- */

-- Suppliers to keep: open items, or history since the 6+1 cutoff
CREATE TABLE #supplier_keep (client varchar(25), apar_id varchar(50), PRIMARY KEY (client, apar_id));
BEGIN TRY
    INSERT #supplier_keep (client, apar_id)
    SELECT client, apar_id FROM asutrans WITH (NOLOCK) WHERE client IN ('CA','CM')
    UNION
    SELECT client, apar_id FROM asuhistr WITH (NOLOCK) WHERE client IN ('CA','CM') AND voucher_date >= @cut6;
END TRY
BEGIN CATCH PRINT 'supplier_keep: ' + ERROR_MESSAGE(); END CATCH

-- Customers to keep: open items, or history since the 3+1 cutoff
CREATE TABLE #customer_keep (client varchar(25), apar_id varchar(50), PRIMARY KEY (client, apar_id));
BEGIN TRY
    INSERT #customer_keep (client, apar_id)
    SELECT client, apar_id FROM acutrans WITH (NOLOCK) WHERE client IN ('CA','CM')
    UNION
    SELECT client, apar_id FROM acuhistr WITH (NOLOCK) WHERE client IN ('CA','CM') AND voucher_date >= @cut3;
END TRY
BEGIN CATCH PRINT 'customer_keep: ' + ERROR_MESSAGE(); END CATCH

-- Assets that could go: closed, and no asset transaction since the 6+1 cutoff
CREATE TABLE #asset_delete (client varchar(25), asset_id varchar(50), PRIMARY KEY (client, asset_id));
BEGIN TRY
    INSERT #asset_delete (client, asset_id)
    SELECT DISTINCT a.client, a.asset_id
    FROM aatasset a WITH (NOLOCK)
    WHERE a.client = 'CA'
      AND a.status = 'C'
      AND NOT EXISTS (SELECT 1 FROM aattrans x WITH (NOLOCK)
                      WHERE x.client = a.client AND x.asset_id = a.asset_id
                        AND x.trans_date >= @cut6);
END TRY
BEGIN CATCH PRINT 'asset_delete: ' + ERROR_MESSAGE(); END CATCH

-- Closed POs (Finished, Closed, Terminated)
CREATE TABLE #po_closed (client varchar(25), order_id varchar(50), PRIMARY KEY (client, order_id));
BEGIN TRY
    INSERT #po_closed (client, order_id)
    SELECT DISTINCT client, CAST(order_id AS varchar(50))
    FROM apoheader WITH (NOLOCK)
    WHERE client IN ('CA','CM') AND status IN ('F','C','T');
END TRY
BEGIN CATCH PRINT 'po_closed: ' + ERROR_MESSAGE(); END CATCH

/* ---------------------------------------------------------------------------
   Rules, one row per table
     date_cols   : candidate columns in order of preference; the first one
                   that exists is used for the cutoff and the FY profile
     extra_cond  : added to the date test (AND)
     custom_cond : replaces the date test entirely (master records)
     join_sql    : join to a helper list above
     subset_*    : a part of the "beyond" rows reported separately
   --------------------------------------------------------------------------- */
CREATE TABLE #rules (
    seq          int IDENTITY(1,1) PRIMARY KEY,
    area         varchar(40),
    table_name   sysname,
    retention    varchar(80),
    category     varchar(80),
    keep_years   int,
    date_cols    varchar(200),
    value_expr   nvarchar(400) NULL,
    value_label  varchar(60)   NULL,
    extra_cond   nvarchar(1000) NULL,
    custom_cond  nvarchar(1000) NULL,
    join_sql     nvarchar(1000) NULL,
    subset_cond  nvarchar(1000) NULL,
    subset_label varchar(100)  NULL,
    clients      varchar(50)   NOT NULL DEFAULT 'CA,CM',
    show_profile bit           NOT NULL DEFAULT 1,
    rule_desc    varchar(300)  NULL
);

INSERT #rules (area, table_name, retention, category, keep_years, date_cols, value_expr, value_label,
               extra_cond, custom_cond, join_sql, subset_cond, subset_label, clients, show_profile, rule_desc)
VALUES
('General Ledger', 'agltransact', 'Full history (signed off)', 'Kept - shows what 6+1 would remove', 6,
 'period', N'CASE WHEN t.amount > 0 THEN t.amount ELSE 0 END', 'Debits (£)',
 NULL, NULL, NULL,
 N'LEN(t.account) = 5 AND (t.account LIKE ''1%00'' OR t.account LIKE ''1%15'' OR t.account = ''70000'')',
 'Of which on asset accounts (1xx00, 1xx15, 70000)', 'CA,CM', 1,
 'period before cutoff'),

('Suppliers (AP)', 'asuheader', '6+1 years since last used; active kept', 'Older data not retained', 6,
 'last_update', NULL, NULL,
 NULL, N't.status <> ''N'' AND k.apar_id IS NULL',
 N'LEFT JOIN #supplier_keep k ON k.client = t.client AND k.apar_id = t.apar_id',
 NULL, NULL, 'CA,CM', 0,
 'not active, no open items, no history since cutoff'),

('Suppliers (AP)', 'asutrans', 'Indefinite (open items migrated)', 'Review - old open items, not deleted', 6,
 'voucher_date,trans_date', N'ABS(t.rest_amount)', 'Outstanding (£, gross)',
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'open item dated before 6+1 cutoff'),

('Suppliers (AP)', 'asuhistr', '20 years', 'Older data not retained', 20,
 'voucher_date,trans_date', N'ABS(t.amount)', 'Gross amount (£)',
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'voucher date before cutoff'),

('Customers (AR)', 'acuheader', '3+1 years', 'Older data not retained', 3,
 'last_update', NULL, NULL,
 NULL, N't.status <> ''N'' AND k.apar_id IS NULL',
 N'LEFT JOIN #customer_keep k ON k.client = t.client AND k.apar_id = t.apar_id',
 NULL, NULL, 'CA,CM', 0,
 'not active, no open items, no history since cutoff'),

('Customers (AR)', 'acutrans', '6+1 years (open items migrated)', 'Review - old open items, not deleted', 6,
 'voucher_date,trans_date', N'ABS(t.rest_amount)', 'Outstanding (£, gross)',
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'open item dated before 6+1 cutoff'),

('Customers (AR)', 'acuhistr', '6+1 years', 'Older data not retained', 6,
 'voucher_date,trans_date', N'ABS(t.amount)', 'Gross amount (£)',
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'voucher date before cutoff'),

('Purchasing', 'apoheader', '6+1 years (indefinite for live POs)', 'Older data not retained', 6,
 'order_date,voucher_date', NULL, NULL,
 N't.status IN (''F'',''C'',''T'')', NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'closed PO (F/C/T) ordered before cutoff'),

('Purchasing', 'apodetail', '6+1 years (indefinite for live POs)', 'Older data not retained', 6,
 'order_date,deliv_date', N't.amount', 'Line value (£)',
 N'p.order_id IS NOT NULL', NULL,
 N'LEFT JOIN #po_closed p ON p.client = t.client AND p.order_id = CAST(t.order_id AS varchar(50))',
 NULL, NULL, 'CA,CM', 1,
 'line on a closed PO, ordered before cutoff'),

('Purchasing', 'algdelivery', '6+1 years (indefinite for live POs)', 'Older data not retained', 6,
 'deliv_date,trans_date,voucher_date,order_date,period,last_update', NULL, NULL,
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'dated before cutoff (live POs not excluded)'),

('Budgets', 'apltransact', '6+1 years', 'Older data not retained', 6,
 'period', NULL, NULL,
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'period before cutoff'),

('Budgets', 'aagfunds', '6+1 years', 'Older data not retained', 6,
 'period,trans_date,voucher_date,date_from,last_update', NULL, NULL,
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'dated before cutoff'),

('Fixed Assets', 'aatasset', '6+1 years of closed assets', 'Older data not retained', 6,
 'cap_date_from,date_from,last_update', NULL, NULL,
 NULL, N'd.asset_id IS NOT NULL',
 N'LEFT JOIN #asset_delete d ON d.client = t.client AND d.asset_id = t.asset_id',
 NULL, NULL, 'CA', 0,
 'closed, no asset transaction since cutoff'),

('Fixed Assets', 'aattrans', '6+1 years (full history for L&B and heritage)', 'Older data not retained (overstated - L&B/heritage not split out)', 6,
 'trans_date,period', N'CASE WHEN t.amount > 0 THEN t.amount ELSE 0 END', 'Debits (£)',
 NULL, NULL, NULL, NULL, NULL, 'CA', 1,
 'transaction dated before cutoff'),

('Fixed Assets', 'aatassetbook', '6+1 years (full history for L&B and heritage)', 'Older data not retained', 6,
 'last_update', NULL, NULL,
 NULL, N'd.asset_id IS NOT NULL',
 N'LEFT JOIN #asset_delete d ON d.client = t.client AND d.asset_id = t.asset_id',
 NULL, NULL, 'CA', 0,
 'book rows for closed assets that would go'),

('Expenses', 'attheader', '6+1 years', 'Older data not retained', 6,
 'voucher_date,trans_date,date_from,period,last_update', NULL, NULL,
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'dated before cutoff'),

('Expenses', 'attdetail', '6+1 years', 'Older data not retained', 6,
 'voucher_date,trans_date,date_from,period,last_update', NULL, NULL,
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'dated before cutoff'),

('Stock', 'algtrans', '6+1 years', 'Older data not retained', 6,
 'trans_date,voucher_date,period,last_update', NULL, NULL,
 NULL, NULL, NULL, NULL, NULL, 'CA,CM', 1,
 'dated before cutoff');

CREATE TABLE #run (
    seq           int PRIMARY KEY,
    date_col      sysname      NULL,
    cutoff_date   date         NULL,
    cutoff_period int          NULL,
    note          varchar(400) NULL
);

CREATE TABLE #counts (
    seq    int,
    fy     int NULL,
    beyond bit,
    sub    bit,
    row_count    bigint,
    amount_value decimal(38,2) NULL
);

/* ---------------------------------------------------------------------------
   One scan per table
   --------------------------------------------------------------------------- */
DECLARE @seq int, @table sysname, @schema sysname, @keep int, @date_cols varchar(200),
        @value nvarchar(400), @extra nvarchar(1000), @custom nvarchar(1000), @join nvarchar(1000),
        @subset nvarchar(1000), @clients varchar(50),
        @date_col sysname, @dtype sysname, @is_date bit,
        @cutoff_date date, @cutoff_period int,
        @fy_expr nvarchar(1000), @cond nvarchar(2000), @where nvarchar(400), @sql nvarchar(max),
        @note varchar(400);

DECLARE r CURSOR LOCAL FAST_FORWARD FOR
    SELECT ru.seq, ru.table_name, s.TABLE_SCHEMA, ru.keep_years, ru.date_cols, ru.value_expr,
           ru.extra_cond, ru.custom_cond, ru.join_sql, ru.subset_cond, ru.clients
    FROM #rules ru
    LEFT JOIN INFORMATION_SCHEMA.TABLES s ON s.TABLE_NAME = ru.table_name
    ORDER BY ru.seq;

OPEN r;
FETCH NEXT FROM r INTO @seq, @table, @schema, @keep, @date_cols, @value, @extra, @custom, @join, @subset, @clients;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @cutoff_date   = DATEFROMPARTS(@fy_start_year - @keep, 4, 1);
    SET @cutoff_period = (@fy_start_year - @keep) * 100;
    SET @date_col = NULL; SET @dtype = NULL; SET @note = NULL;

    IF @schema IS NULL
        SET @note = 'Table not found in this database';
    ELSE
    BEGIN
        -- First candidate date/period column that exists
        SELECT TOP 1 @date_col = c.COLUMN_NAME, @dtype = c.DATA_TYPE
        FROM INFORMATION_SCHEMA.COLUMNS c
        WHERE c.TABLE_SCHEMA = @schema AND c.TABLE_NAME = @table
          AND CHARINDEX(',' + c.COLUMN_NAME + ',', ',' + @date_cols + ',') > 0
          AND c.DATA_TYPE IN ('date','datetime','datetime2','smalldatetime',
                              'int','bigint','smallint','numeric','decimal')
        ORDER BY CHARINDEX(',' + c.COLUMN_NAME + ',', ',' + @date_cols + ',');

        SET @is_date = CASE WHEN @dtype IN ('date','datetime','datetime2','smalldatetime') THEN 1 ELSE 0 END;

        IF @date_col IS NULL AND @custom IS NULL
            SET @note = 'No usable date column (looked for: ' + @date_cols + ')';
        ELSE
        BEGIN
            SET @fy_expr = CASE
                WHEN @date_col IS NULL THEN N'CAST(NULL AS int)'
                WHEN @is_date = 1 THEN
                    N'CASE WHEN t.' + QUOTENAME(@date_col) + N' >= ''19500101'' THEN YEAR(DATEADD(MONTH, -3, t.' + QUOTENAME(@date_col) + N')) END'
                ELSE
                    N'CASE WHEN t.' + QUOTENAME(@date_col) + N' >= 195000 AND t.' + QUOTENAME(@date_col) + N' < 210000 THEN CAST(CAST(t.' + QUOTENAME(@date_col) + N' AS bigint) / 100 AS int) END'
                END;

            IF @custom IS NOT NULL
                SET @cond = @custom;
            ELSE
                SET @cond = CASE WHEN @is_date = 1
                                 THEN N't.' + QUOTENAME(@date_col) + N' >= ''19500101'' AND t.' + QUOTENAME(@date_col) + N' < @cutoff_date'
                                 ELSE N't.' + QUOTENAME(@date_col) + N' >= 195000 AND t.' + QUOTENAME(@date_col) + N' < @cutoff_period'
                            END
                          + ISNULL(N' AND (' + @extra + N')', N'');

            IF EXISTS (SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
                       WHERE TABLE_SCHEMA = @schema AND TABLE_NAME = @table AND COLUMN_NAME = 'client')
                SET @where = N' WHERE t.client IN (''' + REPLACE(@clients, ',', ''',''') + N''')';
            ELSE
            BEGIN
                SET @where = N'';
                SET @note = 'No client column - not filtered by client';
            END

            SET @sql = N'
SELECT @seq, x.fy, x.beyond, x.sub, COUNT_BIG(*), SUM(x.val)
FROM ' + QUOTENAME(@schema) + N'.' + QUOTENAME(@table) + N' t WITH (NOLOCK)
' + ISNULL(@join, N'') + N'
CROSS APPLY (SELECT ' + @fy_expr + N' AS fy,
                    CAST(CASE WHEN ' + @cond + N' THEN 1 ELSE 0 END AS bit) AS beyond,
                    CAST(CASE WHEN ' + ISNULL(@subset, N'1 = 0') + N' THEN 1 ELSE 0 END AS bit) AS sub,
                    CAST(' + ISNULL(@value, N'NULL') + N' AS decimal(28,2)) AS val) x' + @where + N'
GROUP BY x.fy, x.beyond, x.sub;';

            BEGIN TRY
                INSERT #counts (seq, fy, beyond, sub, row_count, amount_value)
                EXEC sp_executesql @sql, N'@seq int, @cutoff_date date, @cutoff_period int',
                                   @seq = @seq, @cutoff_date = @cutoff_date, @cutoff_period = @cutoff_period;
                IF @@ROWCOUNT = 0
                    SET @note = ISNULL(@note + '; ', '') + 'No rows for clients ' + @clients;
            END TRY
            BEGIN CATCH
                SET @note = 'Error: ' + LEFT(ERROR_MESSAGE(), 380);
            END CATCH
        END
    END

    INSERT #run (seq, date_col, cutoff_date, cutoff_period, note)
    VALUES (@seq, @date_col, @cutoff_date, @cutoff_period, @note);

    FETCH NEXT FROM r INTO @seq, @table, @schema, @keep, @date_cols, @value, @extra, @custom, @join, @subset, @clients;
END

CLOSE r;
DEALLOCATE r;

/* ---------------------------------------------------------------------------
   Result 1: summary, one row per table
   --------------------------------------------------------------------------- */
SELECT  ru.area,
        ru.table_name,
        ru.retention,
        ru.category,
        ru.rule_desc,
        CASE WHEN ru.custom_cond IS NOT NULL THEN 'rule (see rule_desc)'
             ELSE ISNULL(rn.date_col, '-') END                                   AS date_basis,
        CONVERT(varchar(11), rn.cutoff_date, 106)                                 AS keep_from,
        ru.clients,
        SUM(c.row_count)                                                               AS total_rows,
        SUM(CASE WHEN c.beyond = 1 THEN c.row_count ELSE 0 END)                        AS rows_beyond,
        CAST(100.0 * SUM(CASE WHEN c.beyond = 1 THEN c.row_count ELSE 0 END)
             / NULLIF(SUM(c.row_count), 0) AS decimal(5,1))                            AS pct_beyond,
        ru.value_label,
        SUM(c.amount_value)                                                              AS value_total,
        SUM(CASE WHEN c.beyond = 1 THEN c.amount_value END)                              AS value_beyond,
        ru.subset_label,
        SUM(CASE WHEN c.beyond = 1 AND c.sub = 1 THEN c.row_count END)                 AS subset_rows_beyond,
        SUM(CASE WHEN c.beyond = 1 AND c.sub = 1 THEN c.amount_value END)                AS subset_value_beyond,
        CASE WHEN ru.show_profile = 1 THEN MIN(c.fy) END                          AS earliest_fy_start_year,
        CASE WHEN ru.show_profile = 1
             THEN SUM(CASE WHEN c.fy IS NULL THEN c.row_count ELSE 0 END) END          AS rows_without_valid_date,
        rn.note
FROM #rules ru
JOIN #run rn ON rn.seq = ru.seq
LEFT JOIN #counts c ON c.seq = ru.seq
GROUP BY ru.seq, ru.area, ru.table_name, ru.retention, ru.category, ru.rule_desc, ru.custom_cond,
         rn.date_col, rn.cutoff_date, ru.clients, ru.value_label, ru.subset_label, ru.show_profile, rn.note
ORDER BY ru.seq;

/* ---------------------------------------------------------------------------
   Result 2: profile by financial year (transaction tables)
   --------------------------------------------------------------------------- */
SELECT  ru.area,
        ru.table_name,
        ru.retention,
        CASE WHEN c.fy IS NULL THEN 'No valid date'
             ELSE 'FY' + CAST(c.fy AS varchar(4)) + '/' + RIGHT(CAST(c.fy + 1 AS varchar(4)), 2) END AS financial_year,
        CASE WHEN SUM(CASE WHEN c.beyond = 1 THEN c.row_count ELSE 0 END) = 0 THEN 'Kept'
             WHEN SUM(CASE WHEN c.beyond = 0 THEN c.row_count ELSE 0 END) = 0 THEN 'Beyond retention'
             ELSE 'Part beyond retention' END                          AS status,
        SUM(c.row_count)                                               AS row_count,
        SUM(CASE WHEN c.beyond = 0 THEN c.row_count ELSE 0 END)        AS rows_kept,
        SUM(CASE WHEN c.beyond = 1 THEN c.row_count ELSE 0 END)        AS rows_beyond,
        ru.value_label,
        SUM(c.amount_value)                                            AS amount_value,
        SUM(CASE WHEN c.beyond = 1 THEN c.amount_value END)            AS value_beyond,
        SUM(CASE WHEN c.beyond = 1 AND c.sub = 1 THEN c.row_count END) AS subset_rows_beyond
FROM #rules ru
JOIN #counts c ON c.seq = ru.seq
WHERE ru.show_profile = 1
GROUP BY ru.seq, ru.area, ru.table_name, ru.retention, c.fy, ru.value_label
ORDER BY ru.seq, CASE WHEN c.fy IS NULL THEN 0 ELSE 1 END, c.fy;
