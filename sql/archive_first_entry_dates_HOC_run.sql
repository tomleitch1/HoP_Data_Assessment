/* =============================================================================
   ARCHIVE REQUIREMENTS - DATE OF FIRST DATA ENTRY PER UNIT4 TABLE (HoC)
   =============================================================================
   HOW TO RUN
     Server:   mdata837
     Database: Agresso_HoC
     Output:   no file needed - copy Result 1 into the "HoC Unit4 (HAIS)
               Archive Requirements by Table" sheet.

   Rows match that sheet one for one, in the same order, so Result 1 can
   be pasted straight alongside it. Rows that aren't Unit4 tables (the
   Document Archive and the offline budget spreadsheets) are kept as
   placeholder rows so the order still lines up.

   Reporting Trees has no table name in the sheet. It is checked against
   aglrelvalue (attribute value relations, which hold the account
   hierarchies). Confirm that's the right table before relying on it.

   CLIENT FILTER
     Only HoC clients CA and CM are counted (CF and others are out of
     scope). Fixed asset tables (aat*) are CA only, since CM is out of
     scope for assets. Set per table in the clients column of #tables.
     A table with no client column is read unfiltered and says so in the
     note.

   WHAT IT DOES
     For every table it finds whichever of these columns exist and takes
     the earliest value of each:
       business : voucher_date, trans_date, order_date, deliv_date, date_from
       period   : period, period_from (YYYYPP / YYYYMM integers)
       audit    : last_update
     Missing tables or columns are skipped, not errors. Dates before 1950
     and periods outside 195000-209999 are counted as placeholders (e.g.
     1900-01-01 or 0) and left out of the "earliest" figures.

   HOW TO READ THE RESULTS
     Result 1 (summary), one row per table:
       earliest_transaction_date - best answer for transaction tables
       earliest_period_yyyypp    - fiscal period, start-year convention
                                   (e.g. 201301 = April 2013)
       earliest_last_update      - for master tables (asuheader, acuheader,
                                   aatasset...) this is the
                                   earliest SURVIVING edit timestamp, so the
                                   real first entry is earlier. Use the
                                   earliest transaction against them instead.
     Result 2 (detail): one row per table/column, with placeholder counts.

   Read-only. Uses NOLOCK so it doesn't block the live system. Every table
   is scanned once, so agltransact may take a few minutes.
   ============================================================================= */

USE Agresso_HoC;
SET NOCOUNT ON;

-- Drop leftovers from an earlier run in its own batch. Otherwise SQL Server
-- compiles the script against the old #tables and rejects the new columns.
IF OBJECT_ID('tempdb..#tables')  IS NOT NULL DROP TABLE #tables;
IF OBJECT_ID('tempdb..#cols')    IS NOT NULL DROP TABLE #cols;
IF OBJECT_ID('tempdb..#results') IS NOT NULL DROP TABLE #results;
GO

SET NOCOUNT ON;
DECLARE @date_floor datetime = '19500101';

-- One row per row of the archive requirements sheet, same order.
-- table_name NULL = not a Unit4 table (placeholder so the paste lines up).
CREATE TABLE #tables (seq int IDENTITY(1,1) PRIMARY KEY, area varchar(50), sheet_name varchar(100),
                      table_name sysname NULL, clients varchar(100) NOT NULL DEFAULT 'CA,CM');
INSERT INTO #tables (area, sheet_name, table_name) VALUES
    ('General Ledger',          'agltransact',                            'agltransact'),
    ('General Ledger',          'Reporting Trees',                        'aglrelvalue'),
    ('Suppliers (AP)',          'asuheader',                              'asuheader'),
    ('Suppliers (AP)',          'asutrans',                               'asutrans'),
    ('Suppliers (AP)',          'asuhistr',                               'asuhistr'),
    ('Customers (AR)',          'acuheader',                              'acuheader'),
    ('Customers (AR)',          'acutrans',                               'acutrans'),
    ('Customers (AR)',          'acuhistr',                               'acuhistr'),
    ('Purchasing and invoices', 'N/A Document Archive',                   NULL),
    ('Purchasing',              'apoheader',                              'apoheader'),
    ('Purchasing',              'apodetail',                              'apodetail'),
    ('Purchasing',              'algdelivery',                            'algdelivery'),
    ('Budgets',                 'apltransact',                            'apltransact'),
    ('Budgets',                 'aagfunds',                               'aagfunds'),
    ('Budgets',                 'Budget analysis spreadsheets (offline)', NULL),
    ('Fixed Assets',            'aatasset',                               'aatasset'),
    ('Fixed Assets',            'aattrans',                               'aattrans'),
    ('Fixed Assets',            'aatassetbook',                           'aatassetbook'),
    ('Expenses',                'attheader',                              'attheader'),
    ('Expenses',                'attdetail',                              'attdetail'),
    ('Stock',                   'algtrans',                               'algtrans');

-- Fixed assets are CA only (CM is out of scope for assets).
UPDATE #tables SET clients = 'CA' WHERE area = 'Fixed Assets';
UPDATE #tables SET clients = '-'  WHERE table_name IS NULL;

CREATE TABLE #cols (column_name sysname PRIMARY KEY, kind varchar(10));
INSERT INTO #cols (column_name, kind) VALUES
    ('voucher_date', 'business'),
    ('trans_date',   'business'),
    ('order_date',   'business'),
    ('deliv_date',   'business'),
    ('date_from',    'business'),
    ('period',       'period'),
    ('period_from',  'period'),
    ('last_update',  'audit');

CREATE TABLE #results (
    table_name       sysname,
    column_name      sysname       NULL,
    kind             varchar(10)   NULL,
    data_type        sysname       NULL,
    total_rows       bigint        NULL,
    rows_with_value  bigint        NULL,
    rows_placeholder bigint        NULL,
    earliest_date    datetime      NULL,
    earliest_period  bigint        NULL,
    note             varchar(400)  NULL
);

DECLARE @table sysname, @schema sysname, @clients varchar(100), @values nvarchar(max),
        @sql nvarchar(max), @where nvarchar(400), @filter_note varchar(100);

DECLARE tbl CURSOR LOCAL FAST_FORWARD FOR
    SELECT t.table_name, s.TABLE_SCHEMA, t.clients
    FROM #tables t
    LEFT JOIN INFORMATION_SCHEMA.TABLES s ON s.TABLE_NAME = t.table_name
    WHERE t.table_name IS NOT NULL
    ORDER BY t.seq;

OPEN tbl;
FETCH NEXT FROM tbl INTO @table, @schema, @clients;

WHILE @@FETCH_STATUS = 0
BEGIN
    IF @schema IS NULL
        INSERT #results (table_name, note) VALUES (@table, 'Table not found in this database');
    ELSE
    BEGIN
        -- One VALUES row per candidate column that exists: (name, kind, type, date value, period value)
        SET @values = NULL;
        SELECT @values = COALESCE(@values + N',', N'')
             + N'(''' + c.COLUMN_NAME + N''', '''
             + CASE WHEN k.kind = 'period' AND c.DATA_TYPE IN ('date','datetime','datetime2','smalldatetime')
                    THEN 'business' ELSE k.kind END
             + N''', ''' + c.DATA_TYPE + N''', '
             + CASE WHEN c.DATA_TYPE IN ('date','datetime','datetime2','smalldatetime')
                    THEN N'TRY_CAST(t.' + QUOTENAME(c.COLUMN_NAME) + N' AS datetime), CAST(NULL AS bigint)'
                    ELSE N'CAST(NULL AS datetime), TRY_CAST(t.' + QUOTENAME(c.COLUMN_NAME) + N' AS bigint)'
               END
             + N')'
        FROM INFORMATION_SCHEMA.COLUMNS c
        JOIN #cols k ON k.column_name = c.COLUMN_NAME
        WHERE c.TABLE_SCHEMA = @schema
          AND c.TABLE_NAME   = @table
          AND c.DATA_TYPE IN ('date','datetime','datetime2','smalldatetime',
                              'int','bigint','smallint','numeric','decimal');

        -- Client filter: only if the table has a client column
        IF EXISTS (SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
                   WHERE TABLE_SCHEMA = @schema AND TABLE_NAME = @table AND COLUMN_NAME = 'client')
        BEGIN
            SET @where = N' WHERE t.client IN (''' + REPLACE(@clients, ',', ''',''') + N''')';
            SET @filter_note = NULL;
        END
        ELSE
        BEGIN
            SET @where = N'';
            SET @filter_note = 'No client column - not filtered by client';
        END

        IF @values IS NULL
            INSERT #results (table_name, note) VALUES (@table, 'No date/period/last_update column found');
        ELSE
        BEGIN
            SET @sql = N'
SELECT @tbl, v.col, v.kind, v.dtype,
       COUNT(*),
       SUM(CASE WHEN v.d IS NOT NULL OR v.p IS NOT NULL THEN 1 ELSE 0 END),
       SUM(CASE WHEN v.d < @floor OR v.p < 195000 OR v.p >= 210000 THEN 1 ELSE 0 END),
       MIN(CASE WHEN v.d >= @floor THEN v.d END),
       MIN(CASE WHEN v.p >= 195000 AND v.p < 210000 THEN v.p END),
       @note
FROM ' + QUOTENAME(@schema) + N'.' + QUOTENAME(@table) + N' t WITH (NOLOCK)
CROSS APPLY (VALUES ' + @values + N') v(col, kind, dtype, d, p)' + @where + N'
GROUP BY v.col, v.kind, v.dtype;';

            BEGIN TRY
                INSERT #results (table_name, column_name, kind, data_type, total_rows,
                                 rows_with_value, rows_placeholder, earliest_date,
                                 earliest_period, note)
                EXEC sp_executesql @sql, N'@tbl sysname, @floor datetime, @note varchar(400)',
                                   @tbl = @table, @floor = @date_floor, @note = @filter_note;
                IF @@ROWCOUNT = 0
                    INSERT #results (table_name, total_rows, note)
                    VALUES (@table, 0, 'No rows for clients ' + @clients);
            END TRY
            BEGIN CATCH
                INSERT #results (table_name, note) VALUES (@table, 'Error: ' + LEFT(ERROR_MESSAGE(), 380));
            END CATCH
        END
    END

    FETCH NEXT FROM tbl INTO @table, @schema, @clients;
END

CLOSE tbl;
DEALLOCATE tbl;

-- Result 1: summary, one row per table (paste into the ARDP sheet)
SELECT  t.area,
        t.sheet_name,
        t.table_name                                                              AS unit4_table,
        t.clients                                                                 AS client_filter,
        MAX(r.total_rows)                                                         AS total_rows,
        CAST(MIN(CASE WHEN r.kind = 'business' THEN r.earliest_date END) AS date) AS earliest_transaction_date,
        MIN(CASE WHEN r.kind = 'period' THEN r.earliest_period END)               AS earliest_period_yyyypp,
        CAST(MIN(CASE WHEN r.kind = 'audit' THEN r.earliest_date END) AS date)    AS earliest_last_update,
        CASE WHEN t.table_name IS NULL THEN 'Not a Unit4 table'
             ELSE MAX(r.note) END                                                 AS note
FROM #tables t
LEFT JOIN #results r ON r.table_name = t.table_name
GROUP BY t.seq, t.area, t.sheet_name, t.table_name, t.clients
ORDER BY t.seq;

-- Result 2: detail, one row per table/column
SELECT  r.table_name, r.column_name, r.kind, r.data_type,
        r.total_rows, r.rows_with_value, r.rows_placeholder,
        CAST(r.earliest_date AS date) AS earliest_date,
        r.earliest_period,
        r.note
FROM #results r
JOIN #tables t ON t.table_name = r.table_name
ORDER BY t.seq, r.kind, r.column_name;
