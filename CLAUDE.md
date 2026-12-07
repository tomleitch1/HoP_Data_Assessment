# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

---

## Project Overview

**Parliament Finance Systems Programme – Unit4 Data Quality Assessment Dashboard**

A Dash/Plotly web application that executes data quality (DQ) checks against financial data extracted from Parliament's legacy system (Unit4 predecessor), covering six domains: General Ledger, Suppliers/AP, Customers/AR, Fixed Assets, Budgets, and Atamis. Data arrives as CSV exports from two parliamentary houses (HoC and HoL) and is assessed against ~80+ rules across completeness, validity, referential integrity, and consistency dimensions.

---

## Two-Laptop Workflow

**This project runs across two machines — all code changes must be made here and pushed, then pulled on the Parliament laptop.**

| Machine | Role | Claude Code | Real data |
|---|---|---|---|
| Development laptop (this one) | Code changes, dummy data, git push | Yes | No |
| Parliament laptop (`leitchtb`) | Runs against live data, git pull only | No | Yes |

### Standard workflow
1. Make and test code changes here (against dummy data in `data/`)
2. `git push` from this machine
3. On Parliament laptop: `git pull` then `python run_dashboard.py`

### Parliament laptop setup (already done)
- Server: `mdata837`, databases: `Agresso_HoC` and `agresso_HoL`
- Git installed, repo cloned to `C:\Users\leitchtb\HoP_Data_Assessment`
- Dependencies installed: `pip install dash plotly pandas numpy faker python-dotenv dash-iconify openpyxl`
- Real CSVs live in `data/` on the Parliament laptop — **never commit the `data/` folder**
- App confirmed working with real supplier data as of May 2026

### Getting the real data CSVs
Run the SQL files in `sql/` against each database in SSMS (server `mdata837`). Each file has a `HOW TO RUN` header with the exact database and output filename. Copy-paste results via Excel to avoid SSMS encoding issues. Place files in the correct subfolder under `data/` (see Data Folder Structure below).

---

## Running the App

```bash
python run_dashboard.py              # all tabs
python run_dashboard.py suppliers    # suppliers + AP only
python run_dashboard.py gl           # GL only
python run_dashboard.py customers    # customers + AR only
python run_dashboard.py assets       # assets only
python run_dashboard.py projects     # projects only
```

App starts at `http://127.0.0.1:8050`. No build step. Place CSV extracts in `data/` before launching.

**Per-tab mode** — passing a tab name loads only that domain's CSV files and runs only its DQ checks. Use this on the Parliament laptop to reduce startup time when working on one domain. `ap` and `ar` are accepted as aliases for `suppliers` and `customers`. Implemented via `DASHBOARD_TAB` env var read by `app.py`; `load_data(tab=)` and `run_dq_analysis(frames, tab=)` in `data_engine.py` both accept the filter.

There are no automated tests. The scripts in `scripts/` generate dummy data for development on this machine:
```bash
python scripts/generate_ap_dummy_data.py   # Supplier / AP data (HOC + HOL split files)
python scripts/generate_dummy_data.py      # Customer / AR data
python scripts/generate_asset_data.py      # Asset data (also runs generate_asset_nbv_dummy_data.py for HoC NBV)
python scripts/generate_gl_dummy_data.py   # GL data
```

### Tracker Generator

Generates an Excel tracker for a specific tab and house, listing only checks with at least one failing record:
```bash
python scripts/generate_tracker.py suppliers HOC
python scripts/generate_tracker.py suppliers HOL
python scripts/generate_tracker.py gl HOC
python scripts/generate_tracker.py assets HOL
```
Output saved to `trackers/<tab>_tracker_<HOUSE>.xlsx`. Columns: Test Reference, Description, Dimension, Severity, Failing Records, Total Assessed, Error Rate, RAG, Comments, Source System Cleansing Complete. Run on Parliament laptop against real data for a meaningful tracker.

**Atamis is the one exception — one combined export, not split by house (`scripts/generate_atamis_export.py`, added August 2026, per direct request):**
```bash
python scripts/generate_atamis_export.py
```
Every other domain's tracker/evidence tooling (`generate_tracker.py`, `generate_full_export.py`) runs once per house and produces separate files. Atamis's dashboard tab already treats `Unknown` as a distinct, non-house bucket rather than a third house (see the Atamis Domain section below), and the user asked the export to mirror that directly: **one** tracker and **one** evidence file per check, covering HOC, HOL, and Unknown together, with a `House` column making clear which bucket each row belongs to — rather than three separate reports. Output goes to its own `trackers/atamis/` folder (`trackers/atamis/atamis_tracker.xlsx`, `trackers/atamis/evidence/<Dimension>_<CHECK_ID>.xlsx`), not split by house in the filename like every other domain's exports.

Implementation: `make_tracker()` filters `dq_results` to Atamis's four scope IDs and `failing > 0` across every house at once (no per-house filter), sorted HOC → HOL → Unknown. `export_evidence()` groups by `check_id` (not `(check_id, house)`), calling `get_failing_records(check_id, house, frames, for_export=True)` once per house that check has any failing records under and concatenating the results into one sheet — each early-return block's own column shape (`ATAMIS_CONTRACTS.*`, `UNIT4_COMMITMENTS.*`, etc.) is preserved as-is via `pd.concat(..., sort=False)`, with a single clean `House` column always inserted at the front regardless of whether that check's own evidence columns already happened to include a lowercase `house` (some early-return blocks do, most don't — relying on that inconsistently would have been fragile, so it's always dropped and reinserted explicitly). Verified against dummy data: `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS`'s combined evidence file showed 33 HOC + 8 HOL + 7 Unknown = 48 rows, matching the tracker's own combined failing count for that check exactly.

`trackers/` is gitignored (added alongside `data/`) — generated output, never committed, and may contain real Parliament data once run on that laptop.

---

## Architecture

Four strictly separated layers, all initialized once at startup in `app.py`:

```
SQL extracts → data/ CSVs → data_engine.load_data() → frames dict
                                  ↓
                          run_dq_analysis(frames) → dq_results DataFrame
                          build_aging_analysis(frames) → aging_results dict
                                  ↓
                          Dash tab renderers (tabs/*.py)
```

**Config (`dashboard/core/config.py`)** — The single source of truth for schema mapping, status codes, thresholds, and scope registration. When live Unit4 data arrives with different column names or status codes, only this file changes. Key objects:
- `Scope(IntEnum)`: All 11 data scope IDs
- `COLUMN_MAP`: Maps semantic names (e.g. `'name'`) to actual CSV column headers
- `SupplierConfig`, `CustomerConfig`, `GLConfig`: Threshold constants (active statuses, stale days, etc.)
- `SCOPE_CONFIG`: Registers each domain tab with its scope IDs, tables, and aging config
- `RAG_THRESHOLDS`: Per-severity dict of `(green_threshold, amber_threshold)` error-rate % cutoffs:
  ```python
  RAG_THRESHOLDS = {
      'Critical': (1,  5),
      'High':     (3,  10),
      'Medium':   (5,  15),
      'Low':      (10, 25),
  }
  ```
  RAG is computed in `data_engine.py` as: Green if `error_rate <= green_t`, Amber if `<= amber_t`, else Red.

**Rules (`dashboard/core/rules/*.py`)** — Declarative DQ checks as 12-element tuples returned by `get_*_checks()` functions. The lambda at position 11 receives a DataFrame (or `df, frames` for join checks) and returns a boolean mask of **failing** records. Do not put data loading or aggregation logic here.

Tuple format:
```python
('CHECK_ID', Scope.SUPPLIERS, 'Object Name', 'Dimension', 'Severity',
 'Human-readable description', 'Business intent', 'Remediation action',
 'source_table', 'joined_table_or_None',
 'SQL equivalent (documentation only)',
 lambda df: df['column'].isna())
```

**Engine (`dashboard/data_engine.py`)** — Loads CSVs, executes every rule lambda, computes pass rates and RAG status, and produces a flat `dq_results` DataFrame with columns: `check_id, scope_id, object, house, dimension, severity, description, intent, total, failing, passing, error_rate, pass_rate, rag, remediation, table, joined_table`. Also exposes `get_failing_records(check_id, house, frames)` for the modal drill-down.

**UI (`dashboard/tabs/*.py` + `dashboard/app.py`)** — Tab renderers consume `dq_results` filtered to their scope IDs and `frames` for volumetrics. Each tab follows the same pattern: dimension scorecard → dimension grid (charts) → dimensions table → optional aging analysis. `app.py` holds all Dash callbacks.

---

## Data Folder Structure

The `data/` folder is in `.gitignore` — it is **never committed**. Each machine maintains its own copy (dummy data here, real data on Parliament laptop).

```
data/
├── suppliers/   supplier_master_HOC.csv, supplier_master_HOL.csv
│                supplier_open_trans_HOC/HOL.csv
│                supplier_history_HOC/HOL.csv
├── customers/   customer_master_HOC/HOL.csv
│                customer_open_trans_HOC/HOL.csv
│                customer_history_HOC/HOL.csv
├── gl/          gl_chart_of_accounts_HOC/HOL.csv        ← LOADED (11 GL_ACC_* checks)
│                gl_opening_balances_HOC/HOL.csv         ← LOADED (3 GL_BAL_* checks)
│                gl_dimension_config_HOC/HOL.csv         ← LOADED (2 GL_DIM_ATTR_* checks, treemap)
│                gl_dimension_values_HOC/HOL.csv         ← LOADED (5 GL_DIM_* checks)
│                gl_transact_dimensions_HOC/HOL.csv      ← not yet loaded
│                gl_journals_HOC/HOL.csv                 ← not yet extracted (50k rows)
├── assets/      asset_master_HOC/HOL.csv, asset_depreciation_HOC/HOL.csv
│                asset_balances_HOC/HOL.csv, asset_trans_flags_HOC/HOL.csv
│                asset_groups_HOC/HOL.csv
├── po/          po_header_HOC.csv, po_detail_HOC.csv                    ← HoC only, no HOL data
├── atamis/      contracts_report.csv, supplier_data_report.csv          ← Atamis — NOT split HOC/HOL
│                contract_total_commitments.csv, contracts_spend_details.csv  ← Unit4 views, NOT split HOC/HOL
├── budgets/     budgets_HOC.csv                                          ← HOC only; raw aaghocbud extract, current FY
└── projects/    project_list.csv, project_financials.csv                 ← Finance reports, NOT split HOC/HOL (Recharge = house)
```

`data_engine.py` uses a `SUBDIR` map and `_data_path()` helper to resolve paths — adding a new file means registering it in `SUBDIR` and `split_files` in `load_data()`. There is no longer a `file_map` for single combined files — all tables use split files.

---

## HOC/HOL Data Split

All tables in every domain use **per-house split files** (`*_HOC.csv` + `*_HOL.csv`). The engine concatenates them and assigns `house` from the filename suffix — **not** from the `client` column. The `client` column contains internal Unit4 fund codes and must not be used for house filtering anywhere.

**Confirmed Unit4 client codes:**
- HoC (`Agresso_HoC`): `CA`, `CM` — these are the only two in scope. `CF` exists in the database but is not extracted.
- HoL (`agresso_HoL`): `LA`
- **Exception — fixed assets are `CA` only for HoC** (confirmed September 2026; CM is out of scope for assets). See "Client scope" in the Fixed Assets section.

All DQ analysis runs per-house. `dq_results` always has a `house` column. Charts typically show HOC and HOL side by side.

---

## Key Workflows

### Updating for Live Data (Column Names / Status Codes)
Edit only `dashboard/core/config.py`:
- Column name change → update `COLUMN_MAP` right-hand side
- Status code change → update the relevant `*Config` class constant

### Adding a DQ Rule to an Existing Domain
Add a tuple to the list in the relevant `dashboard/core/rules/*_rules.py`. Use existing tuples in the same file as templates. The engine picks it up automatically via `get_dq_checks()`.

**Intent text style (position 6 in the tuple — "Why this matters"):**
- Lead with the specific condition that must be true: "Every active supplier must have X populated."
- Follow with the consequence if it is not: "Without it, Y will fail / Z cannot be processed."
- Use short declarative sentences. No em dashes. No "Finds/Flags/Identifies" opener.
- Example: *"Payment terms must be assigned to every active supplier. The system uses this field to calculate invoice due dates automatically. A supplier without terms will cause payment runs to fail or require manual intervention on every invoice."*

### Adding a Completely New Dataset and Tab
1. Drop CSVs in `data/`, register in `load_data()` (`file_map` or `split_files`)
2. Add `Scope` enum value and `SCOPE_CONFIG` entry in `config.py`
3. Create `dashboard/core/rules/new_rules.py`, define `get_new_checks()`, import and extend in `data_engine.get_dq_checks()`
4. Create `dashboard/tabs/new_tab.py` (use `customers.py` as template), wire into `app.py` routing

### Adding Critical Field Highlights for a New Rule
Update `get_check_columns()` in `data_engine.py` — maps `check_id` → list of column names to highlight in the modal inspector (source columns appear red, join target columns blue, bridge columns gray).

### Adding a Cross-House Uniqueness Check
Cross-house checks detect when the same identifier (VAT number, bank account, etc.) exists in both HOC and HOL supplier/customer records. Key design constraints:

1. **Lambda signature must be `lambda df, frames:`** — `run_dq_analysis` passes one house at a time as `df`, but the lambda needs the full both-house data from `frames['asuheader']` to compute the cross-house set.
2. **Pattern**: find identifier values appearing in both houses using `frames['asuheader']`, then mask the per-house `df`.
3. **Population filter**: use `status != 'C'` (not-closed), not `status == 'N'` (active only).
4. **`run_dq_analysis` filter**: add the new check IDs to the `elif check_id in [...]` block in the asuheader population filter section so they use `status != 'C'` rather than `status == 'N'`.
5. **`get_check_columns()`**: add the matching identifier column(s) for modal highlighting.
6. **`get_failing_records()`**: the `_XHOUSE_ID_COLS` dict at the top of the cross-house early-return block controls which columns are returned. Add the new check ID there.
7. **Modal rendering**: cross-house checks are identified by `_XHOUSE_CHECKS` set in `app.py`'s `handle_modal_logic`. They skip the single-house filter and render a side-by-side HOC/HOL two-table layout automatically.

---

## Migration Scope

**Target go-live: 1 July 2028 (Period 4, FY 2028/29).** Unit4 remains system of record for FY 2027/28 close (Periods 13–15). The new ERP takes opening balances from the Period 3 close (30 June 2028) and requires Periods 1–3 current-year journals to support Budget vs Actual from Day 1.

The DQ assessment covers the data objects below. Sequence numbers are used throughout the codebase as scope identifiers.

| Seq | Category | Data Object | Key Migration Scope |
|-----|----------|-------------|-------------------|
| 1 | Foundation | Chart of Accounts | Full CoA — all active segments from both houses |
| 2 | Foundation | Exchange Rates | Current FY daily rates + historical covering open balances period |
| 3 | Foundation | Tax Configuration Rules | All active tax codes (VAT 20%, 5%, 0%, COS s41) |
| 4 | Foundation | Fiscal Calendars & Periods | Current FY (2028/29) + next FY (2029/30) period structures |
| 5 | Banking | Banks & Bank Branches | Derived from supplier master (asuheader) — no central bank table in Unit4 |
| 6 | Banking | Bank Accounts (Parliament) | All live Parliament bank accounts (HoC & HoL) |
| 7 | Banking | Outstanding/Unreconciled Bank Items | Uncleared cheques and deposits at 30 June 2028 |
| 8 | Master Data | Finance System Users | Active finance users only — iTrent remains HR system of record |
| 9 | Master Data | Finance Approvers | Active approvers; inactive if approved transactions in current FY |
| 10 | Master Data | Suppliers (Headers & Sites) | Active suppliers with activity in last 18 months or open transactions |
| 11 | Master Data | AR Customers (Headers & Sites) | Active customers transacted in last 18 months or with open transactions |
| 12 | Master Data | Fixed Asset Registry | All active assets — capitalised, non-capitalised, and leased (IFRS16) |
| 13 | Master Data | Asset Depreciation Rules | Active methods, useful lives, residual values by category |
| 14 | Balances | GL Balances | Opening balances at 30 June 2028 — must net to zero across all entities |
| 15 | Open Items | Open Purchase Orders | Approved and open POs with uninvoiced/outstanding balance only |
| 16 | Open Items | Unpaid/Open AP Invoices | All unpaid/partially paid invoices and credit notes at cutover |
| 17 | Open Items | Members' Finance Allowances & Expenses | Unpaid allowance claims and expenses at cutover |
| 18 | Open Items | Open AR Transactions | All open AR invoices and credit/debit memos at cutover |
| 19 | Open Items | Unapplied Cash/Receipts | All open unapplied or on-account receipts at cutover |
| 20 | Balances | Asset Balances | NBV, accumulated depreciation, original cost at 30 June 2028 |
| 21 | Current Year | Current Year Journals | Periods 1–3 (Apr–Jun 2028) journals — required for Budget vs Actual from Day 1 |
| 22 | Current Year | Active Project Transaction History | Full history for projects active at cutover |
| 23 | Budgets | GL Budgets & Forecasts | Current FY (2028/29) budgets and forecasts by period |

**Key dependencies:** CoA (1) → GL Balances (14) → sub-ledgers (16, 18). Banks (5) → Suppliers (10). Asset Rules (13) → Asset Balances (20). GL Balances must reconcile to AP (16), AR (18), and Asset (20) sub-ledger totals before go-live.

**What this dashboard assesses:** Sequences 10 (Suppliers), 11 (Customers), 16 (AP Invoices), 18 (AR Invoices), 20 (Asset Balances), the GL foundation objects (1, 14), and Seq 23 (GL Budgets & Forecasts — data analysis in progress, tab not yet built). PBF and Members' expenses are not yet in scope.

---

## Suppliers Tab — Design Details

The suppliers tab has a distinctive layout that other tabs will eventually follow:

**Intro section** (`dashboard/tabs/suppliers.py` — `_render_intro`)
Three scope cards aligned to the migration programme:
- **Seq 10 full-width card** — supplier master breakdown with HOC/HOL columns each showing: migration scope headline number, scope progress bar, Active/Inactive+recent composition tiles, N/P/T status bars with proportional fill, archive candidates. Scoping extract (asuhistr) summary shown as a compact right-aligned note in the dark card header.
- **Seq 16 card** — open AP invoices with per-house status bars (N/R/I/P) and outstanding balance broken down by status with proportional bars.
- **Total Migration banner** — white card with house-coloured pills, Seq 10 + Seq 16 record counts per house with totals.

**Section header** — "Data Quality Checks" with thin top border separates the intro from the DQ analysis below. The old volumetrics cards (duplicates of the scope section) have been removed.

**Volumetrics quirks from real Agresso data:**
- `rest_amount` is already signed (positive = invoice owed, negative = credit note) — sum directly, no dc_flag multiplication
- **asuheader unique key**: `(client, apar_id)` — one row per supplier per client code. HOC has multiple client codes (CA, CF, CM, etc.) so the same supplier apar_id appears multiple times in asuheader with different client values.
- **asutrans unique key**: `(client, apar_id, voucher_no, sequence_no)` — one row per transaction dimension allocation. Each row is a real distinct transaction record.
- `asutrans` structure: the SQL extract already filters `status != 'C'`. Each row is a real transaction record. The same invoice can have multiple rows with different status values (N/P/R/I) representing payment lifecycle stages. **For balance calculations**: sum `rest_amount` directly across all rows.
- **Root cause of phantom row duplication (now fixed)**: `get_failing_records` joins `asutrans` failing rows to `asuheader` to enrich with supplier name. Since asuheader has N rows per `apar_id` (one per client code), joining on `(house, apar_id)` without deduplicating first multiplied every failing row by N. Fix: `drop_duplicates(subset=['client','apar_id'])` before the merge, then join on `(client, apar_id)` — the actual unique key.
- **AP aging analysis** (`build_aging_analysis`) filters to `status.isin(['N','R','I'])` and works correctly. DQ checks use `status != 'C'`. Both `run_dq_analysis` and `get_failing_records` must use the same filter — a mismatch causes the summary count and the modal table to show different numbers.
- `rest_amount` values from SSMS via Excel may arrive as comma-formatted strings (`1,234.56`) — `data_engine.py` strips commas in the numeric column pre-processing step
- Date columns from SSMS arrive as Excel serial numbers (e.g. `45626`) — `_parse_dates()` in `data_engine.py` handles ISO, dd/mm/yyyy, and Excel serial formats. The valid serial range is `20000` (~1954) to Excel's maximum `2958465` (31/12/9999). Pre-2000 dates (e.g. 1993 invoices) exist in the real data — the floor was deliberately set to 20000 to capture them, and it keeps placeholders like `1` blank. The ceiling was `55000` (~2050) until October 2026, which silently blanked far-future serial dates (e.g. 2099) even though the same date in ISO format parsed; suspected cause of `DQ-AD-K01` showing 0 on real data despite 6 visible cases. Serials are converted with numpy day arithmetic (`_excel_serial_to_dates`) since a nanosecond timedelta overflows past 2262. Frame pickles are versioned by `_PARSE_VERSION` in their filename — bump it whenever load-time parsing changes, or cached frames keep the old parse.
- **Payment method codes in real Agresso data**: AS, AU, BB, BO, CA, CH, DD, EF, EU, FC, FP, IB, II, IN, IP, LE, RF, TF, UE, VD, VI. Confirmed codes used in DQ rules:
  - **Domestic electronic** (require sort code + bank account — `SUP_BACS_NO_BANK`): `IP` (BACS), `CP` (CHAPS), `BB` (direct RBS payment)
  - **International** (require IBAN — `SUP_INT_NO_IBAN`): `IN`, `EU`, `TF`, `RT` (Request for Transfer)
- **HOC `apar_gr_id` supplier group codes** (HoC only — these are the group classifications on `asuheader`):

  | Code | Description | VAT reg required? |
  |------|-------------|-------------------|
  | CA | Catering Suppliers | Yes |
  | EM | Employees | No — individuals |
  | IR | PAYE and NI Creditors | No — HMRC tax payments |
  | ME | Members (MPs/Lords) | No — individuals |
  | PY | Payroll Third Parties | No — payroll context |
  | SA | Specialist Advisor | Yes |
  | SC | Schools | No — VAT-exempt educational bodies |
  | SM | SME's | Yes |
  | SS | Security Suppliers | Yes |
  | TC | Trade Suppliers (CIS) | Yes |
  | TI | IR35 Suppliers | No — individual contractors |
  | TN | Trade Suppliers (Non CIS) | Yes |
  | TO | Off Payroll Suppliers (IR35) | No — individual contractors |
  | WI | Witness Expenses | No — individuals |

  Groups exempt from VAT reg checks (`SUP_VAT_MISSING`, `SUP_VAT_FORMAT`) for HOC: `EM`, `IR`, `ME`, `PY`, `SC`, `TI`, `TO`, `WI`. Also exempt: apar_id prefixes `71` and `74`.
- **`voucher_type` codes in asutrans / asuhistr** — full reference:

  | Code | Description | Category |
  |------|-------------|----------|
  | AB | Absence, transfer to payroll | Payroll |
  | AC | Accrual journals | Journal |
  | BA | Batch Input adj for CRS BQT debts | Batch |
  | BF | Bank Funding | Banking |
  | BI | Batch Input | Batch |
  | BU | Budget Transactions | Budget |
  | BV | Budget Virements | Budget |
  | **CN** | **Purchase Credit Notes** | **Credit note** |
  | CP | Contract Invoice Posting | Invoice |
  | DB | Debtors - Banking | Debtors |
  | DJ | Drawn Down | Journal |
  | DM | Debtors - Manual matching | Debtors |
  | DP | Debtors - Post payments against invoices | Debtors |
  | DR | Debtors Refreshment Department | Debtors |
  | EI | EPOS Interface Journals | Journal |
  | FZ | Fixed Assets | Assets |
  | **IC** | **Incoming Invoices Registration Credit Notes** | **Credit note** |
  | ID | Incoming Invoices Purchase CRS | Invoice |
  | IF | Incoming Invoices Bank Funding | Invoice |
  | **II** | **Incoming Invoices Registration** | **Invoice** |
  | **IN** | **Incoming Invoices Posting Credit Notes** | **Credit note** |
  | **IR** | **Incoming Invoices Payment Reversal** | **Reversal** |
  | **IU** | **Incoming Invoices Purchase Invoices** | **Invoice** |
  | JL | Adjustment journals | Journal |
  | JO | Opening Balances | Journal |
  | MI | Micros Interface Journals | Journal |
  | MM | Manual Matching | Matching |
  | **OP** | **Purchase Order Based Invoice Posting** | **Invoice** |
  | PA | Absence Entry | Payroll |
  | PC | Payroll Manual Cheque | Payroll |
  | PE | Posting Expenses | Expenses |
  | **PI** | **Purchase Invoices** | **Invoice** |
  | PJ | Prepayment journals | Journal |
  | PP | Posting payroll transactions | Payroll |
  | **PR** | **Payment Reversal** | **Reversal** |
  | PV | Variable payroll transactions | Payroll |
  | PY | Payments | Payment |
  | **RC** | **Registration Credit Notes** | **Credit note** |
  | RD | Purchasing Refreshment Department | Invoice |
  | RE | Registering Expenses | Expenses |
  | **RI** | **Registered Invoices** | **Invoice** |
  | RJ | Recurring journals | Journal |
  | RP | Reshared Staff posting adj for inv | Adjustment |
  | RS | Registering Staff Expenses | Expenses |
  | **RV** | **Reversals** | **Reversal** |
  | SI | Stock Purchasing CRS | Invoice |
  | SR | Speedy Registration of Supplier Invoices | Invoice |
  | TC | Members Travel card | Expenses |
  | TD | Expenses Templates | Expenses |
  | WO | Debtors Write-Off | Debtors |
  | YE | Year end transfer | Journal |

  Also seen in supplier transactions but not in the reference list above (confirmed by the user, November 2026): `MM` Manual matching (closing out transactions), `GI` Journal, `IB` Invoices, `BH` Catering invoices. The Migration Scope counts `IB` and `BH` as activity alongside the invoice and credit note types; `MM` and `GI` don't count.

  **Credit / reversal types** (negative `amount` and `rest_amount` are expected and normal):
  - **Credit notes**: `CN`, `IC`, `IN`, `RC`
  - **Reversals**: `IR`, `PR`, `RV`

  **Standard invoice types** (positive `amount` expected — a negative value here indicates wrong voucher type):
  `CP`, `ID`, `IF`, `II`, `IU`, `OP`, `PI`, `RC`*\*, `RD`, `RI`, `SI`, `SR`, `IB`, `BH`

  DQ rules that test credit note types (`AP_CN_NO_REF`, `AP_ORPHANED_CREDITS`, `HIS_CN_NO_REF`, `AP_NEG_INV`) must use the full credit note set `['CN', 'IC', 'IN', 'RC']`, not just `'CN'`. Reversal types `['IR', 'PR', 'RV']` should also be excluded from `AP_NEG_INV` as negative amounts are expected there too.

---

## Modal Drill-Down Inspector

Triggered by clicking any bar in a dimension chart or any row in a DQ results table. Renders via `handle_modal_logic` callback in `app.py`.

**Layout:**
- Single dark header bar (`#1e1528`) — one dark element, everything else white
- **Left sidebar (380px):** Three stacked elements, all `gap: 12px`:
  1. Dimension label row — `lucide:layers` icon + dimension name (uppercase, `#a090c0`, no pill/badge) + gradient divider + "severity" label + severity pill (RAG-coloured)
  2. Records assessed card (`#faf9fd` background, `1px solid #ede9f8` border, `12px` radius) — header row with assessed count + RAG pill, then a filled progress bar (RAG colour, `overflow: hidden`), then below the bar: "X flagged" left-aligned in RAG colour and "X%" right-aligned in muted grey
  3. RAG thresholds card (same style) — three rows (Green / Amber / Red) each with a coloured pill badge and threshold text reading e.g. "< 1% flagged", "1–5% flagged", "> 5% flagged". Thresholds pulled from `RAG_THRESHOLDS` for the check's severity.
- **Right panel:** `paddingTop: 56px` so "Why this matters" aligns horizontally with the Records assessed card. Three cards, all `#faf9fd` / `1px solid #ede9f8` / `12px` radius / `gap: 12px`:
  1. Why this matters — `lucide:alert-circle` header, intent text in `#4a3d6b` weight 400
  2. Rule definition — `lucide:code` header, code block in `#ede8f5` / `#d8d0ee` border (deeper shade nested inside outer card)
  3. Critical fields — `lucide:tag` header, tag chips in `#ede8f5` container. Both rule definition and critical fields cards use `width: fit-content` and `alignItems: stretch` so inner boxes match height.
- Failing records table below — no table strip banner
- Failing count uses `row['failing']` from `dq_results` (same source as charts) — NOT `len(df)` which can be inflated

**`status` column**: always shown in the evidence table. For the generic fallback path (most checks), `status` is included via `key_fields` in `app.py`. For specific early-return checks (`AP_ORPHANED_TRANS`, `HIS_ORPHANED`, etc.) it must be included explicitly in the `cols` list in `get_failing_records()`.

**PO Line standard fields**: every `apodetail`-table check always shows `amount`, `vow_amount`, `vow_val`, `arr_amount`, `arr_val`, `invoiced`, and `unit_price` in the evidence table, regardless of which field actually triggered the check — the reviewer needs the full amount/receipt/match/invoice picture to assess what's going on, not just the one flagged field. Implemented the same dual-location way as the `status` column: `handle_modal_logic` in `app.py` extends `key_fields` with `_PO_LINE_STANDARD_FIELDS`-equivalent names when `table_name == 'apodetail'` (scoped to that table only — other domains' modals are unaffected since the field names simply won't exist in their dataframes); the three remaining `apodetail` early-return blocks in `get_failing_records()` (`PO_LINE_ORPHAN_ACCOUNT`, `PO_LINE_CLOSED_ACCOUNT`, `PO_HDR_LINE_CONTRACT_MISMATCH` — `PO_HDR_LINE_STATUS_MISMATCH` and `PO_HDR_LINE_DATE_MISMATCH` were removed, see below) add the same fields to their `cols` narrowing lists via the shared `_PO_LINE_STANDARD_FIELDS` constant at the top of `data_engine.py`. Checks without an early return already return the full `apodetail` row via the generic fallback, so no change was needed there.

**Column display logic** (`app.py` — `handle_modal_logic`):
- Checks whose columns are prefixed with a known table name (e.g. `AP_INVOICES.`, `ASSET_MASTER.`) → `is_prefixed = True` → all returned columns shown
- All other checks → `is_prefixed = False` → column filter runs, keeping only columns whose bare name is in `key_fields` (identifiers + `status`) or in `base_cols` (the check's highlighted fields from `get_check_columns()`)
- **Cross-house checks** (`_XHOUSE_CHECKS` set): bypass the single-house filter and the column filter entirely; render as two separate DataTables side by side (HOC green header / HOL red header), deduplicated by matching identifier so rows align for visual comparison.

Uses `dash-iconify` for Lucide icons (`lucide:alert-circle`, `lucide:code`, `lucide:tag`, `lucide:layers`, `lucide:bar-chart-2`, `lucide:sliders`, `lucide:check-circle-2`, `lucide:database`, `lucide:table-2`, `lucide:download`, `lucide:x`, `lucide:arrow-right`).

**The Export button is fixed modal chrome, not per-content — `modal-export-context` (a `dcc.Store`) tracks what to export (fixed August 2026).** `modal-overlay`'s header (with its `btn-export-modal` button) is defined once in the global layout and reused by every modal-populating callback — the DQ drill-down (`handle_modal_logic`), the Atamis Organisation Field Reliability cell click (`handle_atamis_org_reliability_click`), and the PO tab's "View all suppliers & contracts" button (`handle_po_leakage_view_all`). `export_modal_to_csv` originally derived what to export purely from DQ-modal state (`dim-widget-chart` clickData / `dim-results-table` active_cell) — so clicking Export while viewing an Organisation Field Reliability or PO leakage modal silently did nothing, since neither of those triggers populates that state. Found directly by the user testing the Organisation Field Reliability export. Fixed by adding `modal-export-context` (`dcc.Store`) to the layout: every modal-populating callback (including `close_modal`, which clears it) now also writes `{'type': 'dq'|'atamis_org_rel'|'po_leakage', ...identifying fields}`, and `export_modal_to_csv` reads that Store via `State` and branches on `type` instead of re-deriving context from click state. Verified via three raw `_dash-update-component` round trips (open each of the three modal kinds, capture the returned `modal-export-context.data`, replay it as the export click's `State`) — each produced real CSV content, including a regression check that the original DQ-modal export path still works unchanged.

---

## Dimension Scorecard KPIs

`render_dimension_scorecard()` in `dashboard/shared/dimensions.py` renders the KPI strip at the top of each domain tab. It splits `dq_results` by house and shows **two side-by-side groups** (HOC green header / HOL red header), each with:

| Card | Definition |
|------|------------|
| **Overall DQ Score** | % of scored checks (severity ≠ Info) with Green RAG for that house |
| **Total Checks** | Count of all scored checks for that house |
| **Checks With Failures** | Count of checks where `failing > 0` (at least one record fails — binary, not a threshold) |
| **Checks Passing** | Count of checks with Green RAG |

The overall score is **check-level** (% checks green), not record-weighted. This keeps it consistent with the three count cards alongside it and avoids the misleading inflation caused by large clean datasets dominating a record-weighted average.

Each dimension widget header also shows per-house score chips (`_house_score()` in `dimensions.py`). Each chip is a neutral grey badge (`#F1F5F9` background) with a house-coloured border and the error rate rendered in the RAG colour for that score. A gradient vertical divider separates each chip from the next. Only "avg error" label appears once between/after the chips.

**`render_dimension_widget()` is generic over however many house values are actually present** (August 2026 fix) — it was originally hardcoded to exactly `HOC`/`HOL`, which crashed (`ValueError: max() iterable argument is empty`) the first time it was called against a `dq_results` slice where neither literal string was present (Atamis's "Unresolved Records" section, house `'Unknown'` only — see Atamis Domain section below). Both `render_dimension_widget()`'s bar chart and its header score chips now iterate `houses = sorted(sub['house'].dropna().unique())` dynamically rather than a hardcoded `['HOC', 'HOL']`/`_house_score(hoc_error, 'HOC')` pair. Every other domain still only ever has HOC/HOL present, so this is a no-op behavioural change for them.

---

## Supplier Domain — Implementation Details

### SQL extract files (`sql/`)
All supplier extract files exist as HOC/HOL split run files. Use the `_HOC_run.sql` / `_HOL_run.sql` files when extracting on the Parliament laptop:

| File | Database | Client filter | Output filename |
|------|----------|---------------|-----------------|
| `supplier_master_HOC_run.sql` | `Agresso_HoC` | `CA`, `CM` | `supplier_master_HOC.csv` |
| `supplier_master_HOL_run.sql` | `agresso_HoL` | `LA` | `supplier_master_HOL.csv` |
| `supplier_trans_HOC_run.sql` | `Agresso_HoC` | `CA`, `CM` | `supplier_open_trans_HOC.csv` |
| `supplier_trans_HOL_run.sql` | `agresso_HoL` | `LA` | `supplier_open_trans_HOL.csv` |
| `supplier_hist_HOC_run.sql` | `Agresso_HoC` | `CA`, `CM` | `supplier_history_HOC.csv` |
| `supplier_hist_HOL_run.sql` | `agresso_HoL` | `LA` | `supplier_history_HOL.csv` |

### Supplier address (`agladdress`)
Supplier addresses are not stored on `asuheader` — they live in the shared `agladdress` table. The join to get the primary address:

```sql
LEFT JOIN (
    SELECT client, dim_value, address, place, zip_code, province,
           ROW_NUMBER() OVER (PARTITION BY client, dim_value ORDER BY sequence_no) AS rn
    FROM agladdress
    WHERE attribute_id = 'A5'
      AND address_type = '1'
) a ON  a.client    = h.client
    AND a.dim_value = h.apar_id
    AND a.rn        = 1
```

Key facts:
- `agladdress` is shared across all entity types (suppliers, customers, cost centres) — `attribute_id` discriminates supplier records
- **HoC confirmed `attribute_id = 'A5'`** for suppliers — verify for HoL before relying on it (run: `SELECT DISTINCT attribute_id FROM agladdress WHERE client = 'LA' AND address_type = '1'`)
- `address_type = '1'` is the primary address — other types exist (delivery, remittance, etc.)
- 183 HoC suppliers have multiple rows at `address_type = '1'` — `ROW_NUMBER() ORDER BY sequence_no` picks the primary one
- Columns extracted: `address` (street), `place` (town/city), `zip_code` (postcode), `province` (county)
- `00000000` bank account values are Unit4 placeholders (not valid bank accounts) — the `SUP_BACS_NO_BANK` check should eventually be updated to treat these as missing

### Address DQ checks added
Five checks on `asuheader` (all Low/Medium severity, active suppliers only):
- `SUP_ADDR_MISSING` — `address` blank/null (Completeness, Low)
- `SUP_PLACE_MISSING` — `place` blank/null (Completeness, Low)
- `SUP_ZIP_MISSING` — `zip_code` blank/null (Completeness, Low)
- `SUP_PROVINCE_MISSING` — `province` blank/null (Completeness, Low)
- `SUP_ZIP_FORMAT` — zip populated + known country + format wrong (Validity, Medium). Validates GB postcodes, US zips, most EU 4-5 digit formats, NL, IE Eircodes. Unknown country codes are not flagged.

**HOC address exemptions**: `apar_id` values starting with `1000` (iTrent employees — address not held in Unit4) or `74` are excluded from all four address completeness checks. HOL is unaffected.

### Supplier Uniqueness checks (full set)
Within-house checks on `asuheader` (Uniqueness dimension):
- `SUP_NAME_DUP` — duplicate name + address + zip_code within same house (Medium). Same name at different address/postcode is not flagged.
- `SUP_NAME_DUP_ANY` — duplicate name within same house regardless of address (Low). Flags any same-name record for review.
- `SUP_VAT_DUP` — duplicate VAT registration number within same house (High).
- `SUP_BANK_SORT_DUP` — duplicate bank account + sort code combination within same house (High).
- `SUP_BANK_DUP` — duplicate bank account + sort code + VAT registration (all three) within same house (High).
- `SUP_CLIENT_APAR_DUP` — duplicate `(client, apar_id)` primary key (Critical).

Cross-house checks (lambda signature `df, frames`) — see Adding a Cross-House Uniqueness Check above:
- `SUP_XHOUSE_VAT_DUP`, `SUP_XHOUSE_COMP_REG_DUP`, `SUP_XHOUSE_IBAN_DUP`, `SUP_XHOUSE_BANK_DUP`, `SUP_XHOUSE_NAME_DUP`

### Company registration number format (shared, November 2026)
`SUP_COMP_REG_FORMAT` and `CUS_COMP_REG_FORMAT` both use `company_no_valid()` in `dashboard/core/rules/formats.py` (also used by the Migration Scope, which runs the supplier rules unchanged). Valid: 8 digits (`01234567`), a Companies House 2-letter prefix + 6 digits (`SC123456`, `OC301234`, `NI012345`, `LP…`, `FC…`, `RC…`, full list in `COMPANY_NO_PREFIXES`), a registered society number (`RS12345C`), or old NI `R0000123`. Case and spaces are ignored. Previously digits only, so valid Scottish/LLP/NI numbers were flagged (found by the user on real data). Each test keeps its own extras: suppliers keep the HoC 71/74/89 exemption; customers skip blank and `0`. **Nothing pads company numbers** (confirmed by the user, November 2026: the extract holds leading zeros correctly). The supplier test used to accept 7 digits as "leading zero lost in Excel" and the Migration Scope used to zero-pad to 8 for matching; both removed, so a 7-digit number is now flagged. `formats.py` is hashed into `_engine_sig()`.

### HoC employees (apar_id starting `1000`) not assessed for VAT or company number (November 2026)
`SUP_VAT_MISSING`, `SUP_VAT_FORMAT`, `SUP_COMP_REG_MISSING` and `SUP_COMP_REG_FORMAT` exempt HoC `apar_id` starting `1000` (iTrent employees), per the user: they are individuals, not businesses. Same prefix the address checks already exempt.

### SUP_DORMANT exemption
`apar_id` values starting with `1000` are exempt from the dormant check for **both houses**.

### AP_ORPHANED_TRANS modal evidence
The `get_failing_records` early-return for `AP_ORPHANED_TRANS` returns a summary grouped by `apar_id` with a transaction count — one row per orphaned supplier ID rather than one row per transaction. Columns returned: `AP_INVOICES.apar_id`, `AP_INVOICES.transaction_count`.

---

## Customer / AR Domain — Implementation Details

### `voucher_type` codes in acutrans / acuhistr

HOC and HOL use entirely different picklists for AR voucher types. The same code can mean different things in each house.

**HOC AR voucher types — standard invoice/sales types (positive amount expected):**

| Code | Description | Category |
|------|-------------|----------|
| `SI` | Sales Invoices | Invoice |
| `SC` | Catering and Retail | Invoice |
| `BA` | BizTalk Events Perfect Invoices | Invoice |
| `BC` | BizTalk Micros Sales | Invoice |
| `BD` | BizTalk Micros On Account Sales | Invoice |
| `BG` | BizTalk TSO Invoice | Invoice |
| `BH` | BizTalk IndiCater Invoices | Invoice |
| `BP` | BizTalk RMS On Account Sales | Invoice |
| `BS` | BizTalk Tours Ticketing | Invoice |

**HOC AR voucher types — negative amount expected (receipts, matching, reversals, adjustments):**

| Code | Description |
|------|-------------|
| `RV` | Reversing entries |
| `ZX` | Invoice Adjustments |
| `SR` | Cash Receipts |
| `SM` | Matched Receipts |
| `SN` | Manual Matching Customer Transactions |
| `ZR` | Central Allocated Receipts |
| `MM` | Manual Matching |
| `SZ` | AR O/S Invoices from 5.4 (migration) |
| `PM` | O/S AR Transactions from 5.4 (migration) |
| `ZZ` | Transactions post Periodical Triggers |

**HOL AR voucher types — standard invoice/sales types (positive amount expected):**

| Code | Description | Category |
|------|-------------|----------|
| `DR` | Debtors Refreshment Department | Invoice |
| `RI` | Registered Invoices | Invoice |
| `EI` | EPOS Interface Journals | Invoice |
| `MI` | Micros Interface Journals | Invoice |

**HOL AR voucher types — negative amount expected (credit notes, reversals, receipts, write-offs):**

| Code | Description |
|------|-------------|
| `CN` | Purchase Credit Notes |
| `IC` | Incoming Invoices Registration Credit Notes |
| `IN` | Incoming Invoices Posting Credit Notes |
| `RC` | Registration Credit Notes |
| `IR` | Incoming Invoices Payment Reversal |
| `PR` | Payment Reversal |
| `RV` | Reversals |
| `DB` | Debtors - Banking |
| `DP` | Debtors - Post payments against invoices |
| `WO` | Debtors Write-Off |

**`AR_NEG_INV` check logic:** flags negative `amount` only on the house-specific invoice whitelist above. HOC and HOL whitelists are applied per row using the `house` column. Any code not in the whitelist is left unchecked (most AR types can legitimately carry either sign).

---

## SSMS Extraction Quirks

Known issues when extracting data on the Parliament laptop and saving via Excel:

**SSMS save location** — SSMS runs under the `adminleitchtb` admin profile. Files saved via "Save Results As" go to `C:\Users\adminleitchtb\Documents\`, not the regular user's Documents. Navigate manually to `C:\Users\leitchtb\HoP_Data_Assessment\data\<subfolder>\` in the Save As dialog and SSMS remembers it next time.

**Headers missing in CSV** — Enable via Tools → Options → Query Results → SQL Server → Results to Grid → tick "Include column headers when copying or saving results". Must close and reopen the query tab for the setting to take effect.

**Leading zeros stripped (sort codes, bank accounts)** — Do not open CSVs by double-clicking in Explorer. Import via Excel: Data → Get Data → From Text/CSV → set affected columns to Text type in Power Query before loading. This preserves leading zeros.

**Large numbers converted to scientific notation / dates** — Click "Don't Convert" when Excel prompts during CSV open. The dashboard handles all type parsing in `data_engine.py`.

**Comma-formatted numbers** — `rest_amount` and similar numeric fields may arrive from SSMS as `1,234.56` — `data_engine.py` strips commas in pre-processing.

---

## GL Domain — Implementation Details

### Iterative build approach

**The GL tab is built one dataset at a time.** A new dataset and its checks are only added when:
1. The SQL extract has been run against real Parliament data and the output has been reviewed
2. The column names, data types, and value formats are confirmed (not assumed from dummy data or spec)
3. The dummy data generator has been updated to match the real format

Do not add checks speculatively against a schema that has not been seen in real data. The cost of a wrong assumption is a check that always shows 0% or 100% and has to be reworked later.

**When adding a new GL dataset, the steps are:**
1. Run the SQL on the Parliament laptop, inspect the first ~20 rows in Excel — note column names, value formats, nulls, and any surprises
2. Update the dummy data generator (`scripts/generate_gl_dummy_data.py`) to match the real format exactly
3. Register the file in `SUBDIR['gl']`, `split_files`, and `house_from_filename` in `data_engine.py`
4. Add the checks to `gl_rules.py` as tuples, import via `get_gl_checks()`
5. Add the population filter branch for the new table to `run_dq_analysis()` and `get_failing_records()`
6. Add `get_check_columns()` entries for each new check

### Currently loaded datasets (active)

| Frame key | Files | Source table | Checks live |
|-----------|-------|--------------|-------------|
| `aglaccounts` | `gl_chart_of_accounts_HOC/HOL.csv` | `aglaccounts` | Yes — 11 GL_ACC_* checks |
| `aglyearend` | `gl_opening_balances_HOC/HOL.csv` | `aglperiodic` | Yes — 3 GL_BAL_* checks |
| `gl_dimconfig` | `gl_dimension_config_HOC/HOL.csv` | `agldimension` ⋈ `agldimvalue` (counts) | Yes — 2 GL_DIM_ATTR_* checks + treemap |
| `agldimvalue` | `gl_dimension_values_HOC/HOL.csv` | `agldimvalue` ⋈ `agldimension` | Yes — 5 GL_DIM_* checks |

### Planned datasets (not yet loaded)

| Frame key | Files | Source table | Status |
|-----------|-------|--------------|--------|
| `agltransact` | `gl_transact_dimensions_HOC/HOL.csv` | `agltransact` | SQL ready, schema not confirmed |
| `gl_journals` | `gl_journals_HOC/HOL.csv` | `agltransact` | SQL ready, 50k rows, schema not confirmed |

To add one of these: review real data first, then follow the iterative build steps above.

### Chart of Accounts (`aglaccounts`) — confirmed schema

Columns extracted: `client, account, description, account_grp, account_type, status, res_bal, bflag, account_rule, period_from, period_to, last_update, head_account`

**Confirmed from real Parliament data:**
- `client`: HOC = `CA` or `CM` (same account codes appear for both); HOL = `LA`
- `account`: HOC = numeric string (e.g. `1000`); HOL = letter-prefix + number (e.g. `A1000`)
- `account_grp`: HOC = numeric `1`–`9`; HOL = single letter `A`–`F` (6 groups — exact meaning TBD)
- `account_type`: `GL`, `AP`, or `AR`
- `status`: `N` (active) or `C` (closed)
- `res_bal`: `R` (P&L) or `B` (Balance Sheet)
- `bflag`: bitmask integer — `0` or powers of 2 (`8`, `16`, `32`, `64`, `128`). Specific bit meanings not yet confirmed. **Do not use `bflag == 7` from old spec** — that was a placeholder.
- `account_rule`: integer; HOC up to 39, HOL up to 89
- `period_from`, `period_to`, `last_update`: **Excel serial date integers** (e.g. `45698`) — parsed to datetime by `_parse_dates()`. Engine parse range is 20000–55000 (~1954–2050); use dates within this range in dummy data.
- `head_account`: blank for both houses

**Population filter in `run_dq_analysis`:** active accounts (`status == 'N'`) for all checks except `GL_ACC_DUP_CODE` which uses full population.

**Deferred check:** `GL_ACC_BFLAG_CON` (reconciliation account not flagged as AP/AR type) is not yet implemented — the specific `bflag` bit that means "reconciliation" has not been confirmed from real data. Implement once Parliament confirms the bitmask definition.

### Opening Balances (`aglyearend` / `aglperiodic`) — confirmed schema

Columns extracted: `client, account, period, dim_1, dim_2, dim_3, dim_4, dim_5, dim_6, dim_7, amount, cur_amount, currency, dc_flag, voucher_type, voucher_no, trans_date, tax_code, apar_id, apar_type, status, description`

**Confirmed from real Parliament data (May 2026):**
- Row count: ~3,000 HOC, ~1,600 HOL — very manageable
- `period`: 6-digit YYYYPP integer (e.g. `202601` = FY2025/26 period 1)
- `amount`: **signed** — positive = debit, negative = credit. `dc_flag` is always `0` and is not used for sign.
- `currency`: always `GBP`. `cur_amount` is always blank — `GL_BAL_FX_MISSING` is not applicable.
- `dim_1`: populated with dimension codes. `dim_2` through `dim_7`: always blank.
- `trans_date`: stored as integer `1` in SSMS/Excel (system placeholder, not a real date). Parsed to NaT by the engine. Do not write checks on `trans_date`.
- `status`: mostly blank; a small number of rows have D, N, T, X — meaning unknown, no checks written.
- `apar_id`: always blank — sub-ledger reconciliation checks not possible from this extract.
- `voucher_type`: standard Agresso picklist (BU/BV excluded in SQL extract).

**Population filter in `run_dq_analysis`:** all rows for the house — no status filter (falls through to `else` branch).

**Implemented checks (3):**
- `GL_BAL_AMT_MISSING` — `amount IS NULL` (Completeness, High)
- `GL_BAL_ORPHAN_ACC` — account not in `aglaccounts` for same house (Consistency, High) — joined check
- `GL_BAL_PL_NONZERO` — P&L account (res_bal=R) has non-zero net across all periods (Validity, Medium) — joined check. Will fire legitimately if year-end close journals (periods 13–15) are still pending.

**Skipped checks:**
- `GL_BAL_FX_MISSING` — not applicable, currency always GBP
- `GL_BAL_TOTAL_NET` — aggregate check (SUM across all rows), does not fit the row-level DQ model

### SQL extracts (`sql/`)
All GL extract files exist in two forms:
- `gl_*_run.sql` — **original full spec** with documentation, assumptions, and DQ test descriptions
- `gl_*_HOC_run.sql` / `gl_*_HOL_run.sql` — **clean run-ready versions** for pasting directly into SSMS, filtered to confirmed client codes

Use the `_HOC_run.sql` / `_HOL_run.sql` files when extracting on the Parliament laptop.

### Dimension Configuration (`gl_dimconfig`) — confirmed schema

Summary/reference frame — one row per `(client, attribute_id)`. Not a DQ check frame in the traditional sense; used for the GL tab treemap visualisation and two attribute-level DQ checks.

Columns: `client, attribute_id, description, dim_position, total_values, active, closed`

**`dim_position` key:**
- `1`–`7` → maps to `dim_1` through `dim_7` on GL journal lines — in scope for GL migration
- Letters (`A`, `B`, ...) → header-level or cross-module dimensions — review for relevance
- `X` → not mapped to any GL transaction line — out of scope for GL migration

**Real Parliament data scale (June 2026):** HOC has ~50 GL-mapped attributes (dim_position 0–7) and ~700 total (mostly X). CA and CM share the same attribute definitions; both clients appear per attribute, so CA+CM counts must be **summed** before display (done in `_build_treemap()` in `gl.py`).

**Population filter:** all rows for the house (SQL already filters `agldimension` to `status = 'N'`).

**Implemented checks (2):**
- `GL_DIM_ATTR_GL_EMPTY` — GL-mapped attribute (position 0–7) with zero active values (Completeness, High). Population scoped to GL-mapped rows only so error rate is not diluted by the 650+ X-position attributes.
- `GL_DIM_ATTR_DESC_MISSING` — any attribute with blank description (Completeness, Low). Full population.

**GL tab treemap (`dashboard/tabs/gl.py`):**
- `_build_treemap(df_config, house)` renders a `px.treemap` per house. HOC aggregates CA+CM counts. GL attributes (position 0–7) are individual leaves sized by `active` values. X-position and letter-coded attributes are collapsed into "Out of Scope" blocks, normalised to ~22% of total width (`_OOS_FRACTION = 0.22`) so HOC and HOL are visually comparable. Colour = `closed_pct` (green→amber→red at 0–35–80%).
- House labels ("HoC" / "HoL") live in Dash html elements above the chart — not in the plotly title — so the path bar (breadcrumb when drilling in) cannot overlap them.
- Modebar enabled with reset/home button; irrelevant chart-type buttons removed.

### Dimension Values (`agldimvalue`) — confirmed schema

Columns extracted: `client, attribute_id, dim_position, dim_description, dim_value, description, status, period_from, period_to, rel_value, last_update, wf_state`

**Confirmed from real Parliament data (June 2026):**
- Extract scoped to GL-mapped positions only (`dim_position IN ('0','1','2','3','4','5','6','7')`) and active values (`status = 'N'`). Row counts: ~95k HOC, ~38k HOL. This is the real volume — Parliament has a large number of active dimension values across 50+ GL attributes.
- `dim_position`: string (`'1'`–`'7'`); same key as gl_dimconfig
- `dim_description`: the attribute type label from `agldimension` (e.g. `'Cost Centre'`)
- `dim_value`: string code, may have leading zeros (e.g. `0101`) — preserved correctly via Excel import
- `description`: human-readable label for the individual value
- `status`: always `'N'` in the extract (SQL filters active only)
- `period_from` / `period_to`: **YYYYMM integers** (e.g. `201202` = 2012 period 2, `209912` = 2099 period 12 open-ended sentinel). **NOT Excel serial dates.** Engine converts these to numeric with `pd.to_numeric()` — they are explicitly excluded from `_parse_dates()` for `agldimvalue`.
- `last_update`: **Excel serial integer** (e.g. `46090`) — parsed normally by `_parse_dates()`.
- `rel_value`: parent `dim_value` code within the same `(attribute_id, client)` for hierarchy; blank for root nodes. Can be letters, numbers, or alphanumeric (e.g. `RD`, `1101`).
- `wf_state`: **not used** in Parliament's Agresso — always blank. Do not write `GL_DIM_WF_STUCK` checks.

**Population filter in `run_dq_analysis` and `get_failing_records`:** all rows for the house (SQL already active-only; engine adds explicit `agldimvalue` branch for consistency).

**Period handling in `data_engine.py`:** the post-processing loop has a table-specific branch for `agldimvalue` that converts `period_from` and `period_to` to numeric with `pd.to_numeric()` and excludes them from the `_parse_dates()` call. `last_update` is still date-parsed normally.

**Implemented checks (5):**
- `GL_DIM_DESC_MISSING` — active value with blank description (Completeness, Medium)
- `GL_DIM_PERIOD_MISSING` — active value with no `period_from` (Completeness, Low)
- `GL_DIM_PERIOD_INV` — `period_from > period_to` as YYYYMM integers (Validity, Medium)
- `GL_DIM_ORPHAN_REL` — `rel_value` populated but does not exist as an active `dim_value` in the same `(attribute_id, client)` (Consistency, High). Vectorised via composite key string: `attribute_id + '||' + client + '||' + rel_value`. This catches both missing parents and closed parents (since only active values are in the extract).
- `GL_DIM_DUP` — duplicate `(client, attribute_id, dim_value)` (Uniqueness, High)

### GL opening balances (`aglperiodic` — not `aglyearend`) — not yet loaded
`aglyearend` is **not used** in Parliament's Agresso installation — it contains only legacy pre-2008 data. The correct table is `aglperiodic`.

Key facts about `aglperiodic`:
- `period` is a **6-digit YYYYPP integer** (e.g. `202610` = FY2025/26 period 10). There is no separate `fiscal_year` column.
- The table is **transactional** (one row per posting), not a cumulative balance snapshot.
- Budget and virement entries (`voucher_type IN ('BU', 'BV')`) can appear with future-dated periods (e.g. 203407) — excluded in the SQL extract.
- `BA` (Batch Input adj) is a real financial posting and is **not** excluded.
- **Both HOC and HOL use start-year fiscal year convention** — confirmed from agltransact data (June 2026):
  - **HOC** (`Agresso_HoC`): `fiscal_year = 2025` and `period BETWEEN 202501 AND 202515` is FY2025/26
  - **HOL** (`agresso_HoL`): `fiscal_year = 2025` and `period BETWEEN 202501 AND 202512` is FY2025/26
  - HOL historically never uses period 13 or 14 — period 12 is always the final period
  - HOC typically posts year-end journals in period 13; occasionally period 14
  - Previous documentation stated HOL used end-year convention — **this was wrong**. Confirmed by inspecting period 202601 in the HOL agltransact extract: trans_dates were predominantly April 2026, proving fiscal_year=2026 = FY2026/27 for HOL.
- SQL run files corrected: HOL opening balances now uses `period BETWEEN 202501 AND 202512`; HOL journals uses `fiscal_year = 2025`. Update at cutover to FY2028/29 (both houses: fiscal_year=2028).
- Frame key in the engine is `aglyearend` (for backwards compatibility) — CSV filename unchanged.

### GL Journals / Current Year Transactions (`agltransact`) — confirmed schema and loaded

Columns extracted: `client, voucher_no, sequence_no, account, fiscal_year, period, trans_date, voucher_date, voucher_type, amount, cur_amount, currency, dc_flag, update_flag, status, apar_id, apar_type, tax_code, tax_system, description, ext_inv_ref, dim_1..dim_7, last_update, user_id`

**Confirmed from real Parliament data (June 2026):**
- Both HOC and HOL use **start-year** convention: `fiscal_year = 2025` covers FY2025/26 for both houses
- HOC extract: ~650k rows, periods 202500–202513 (period 00 = opening b/f, 01–13 = full year + year-end)
- HOL extract: ~18k rows, periods 202501–202512 (HOL never uses period 13; HOL must be re-run with `fiscal_year = 2025` after the end-year convention correction)
- `amount` is **signed** — positive = debit, negative = credit. `dc_flag` mirrors the sign (+1 or -1). Both agree.
- `period` is a YYYYPP integer — parsed as numeric in the engine (same as agldimvalue, not parsed as a date)
- `fiscal_year` is a plain integer — parsed as numeric in the engine

**Period 00 (e.g. 202500):** opening brought-forward entries — one-sided by design. The counterpart lived in the prior year close. Do not include period 00 in any balance or net calculations.

**Voucher balance integrity:** `agltransact` with the status filter does NOT contain all sides of every journal. Sub-ledger credits (AP control, payroll creditor) may be in separate tables (asutrans, acutrans) or have a different status code excluded by the filter. Single-line vouchers (e.g. a PE expense posting) are completely normal. Do NOT write a cross-voucher balance check on this extract — it will produce thousands of false positives.

**Frame key:** `gl_journals` — loaded from `gl_journals_HOC.csv` + `gl_journals_HOL.csv`

**Fiscal year convention correction (June 2026):** HOL SQL was originally written assuming end-year convention (`fiscal_year = 2026` for FY2025/26). Confirmed wrong by inspecting period 202601 — trans_dates were predominantly April 2026, proving `fiscal_year = 2026` = FY2026/27. Both SQL run files now use `fiscal_year = 2025`.

**Volumetrics card (GL tab intro):** shows per-house transaction lines, unique vouchers, accounts used, posting users, period range, and proportional voucher type bars. Replaces the old Opening Balances card. The `aglyearend` frame is still loaded for its 3 DQ checks but has no dedicated intro card.

---

## Fixed Assets Domain — Implementation Details

### Iterative approach

**The same principle applies as for the GL tab**: do not finalise DQ checks or balance calculations against assumptions that have not been verified against real Parliament data. The asset extracts are loaded and checks are live, but several critical assumptions about `aattrans` content remain unconfirmed. See QUESTIONS_FOR_PARLIAMENT.md Q3.

### SQL extract files (`sql/`)

| File | Database | Output |
|------|----------|--------|
| `asset_master_HOC_run.sql` | `Agresso_HoC` | `asset_master_HOC.csv` |
| `asset_master_HOL_run.sql` | `agresso_HoL` | `asset_master_HOL.csv` |
| `asset_depreciation_HOC_run.sql` | `Agresso_HoC` | `asset_depreciation_HOC.csv` |
| `asset_depreciation_HOL_run.sql` | `agresso_HoL` | `asset_depreciation_HOL.csv` |
| `asset_balances_HOC_run.sql` | `Agresso_HoC` | `asset_balances_HOC.csv` — joins `aatasset` to exclude closed assets (`status != 'C'`); grouped by `account` since September 2026 |
| `asset_balances_HOL_run.sql` | `agresso_HoL` | `asset_balances_HOL.csv` — same join and `account` grouping, but blocked by permissions on `aatasset` in HOL db (database refresh June 2026 reset permissions — needs re-granting before this can be run) |
| `asset_groups_HOC_run.sql` | `Agresso_HoC` | `asset_groups_HOC.csv` |
| `asset_groups_HOL_run.sql` | `agresso_HoL` | `asset_groups_HOL.csv` |
| `asset_trans_flags_HOC_run.sql` | `Agresso_HoC` | `asset_trans_flags_HOC.csv` |
| `asset_trans_flags_HOL_run.sql` | `agresso_HoL` | `asset_trans_flags_HOL.csv` |

### Client scope — HoC assets are CA only (September 2026)

CM is out of scope for fixed assets, so HoC assets are client `CA` only (HoL stays `LA`). Applied in two places:
- **SQL:** all five `asset_*_HOC_run.sql` files now filter `client = 'CA'` (previously `IN ('CA', 'CM')`).
- **Engine:** `_apply_asset_client_scope()` in `data_engine.py` drops out-of-scope clients from every asset table (`AssetConfig.TABLES`) on every load, after the pickle cache and before the NBV frames are built — so extracts taken before the SQL change are filtered too, with no re-extract needed. Client lists live in `AssetConfig` in `config.py` (separate from `SupplierConfig`, which keeps CA + CM for suppliers). The function and the `AssetConfig` lists are hashed into `_engine_sig()`, since the frame pickles don't change when the scope does.

### `aatassetgrbook` — depreciation book IDs confirmed from real data (June 2026)

Parliament uses exactly **two depreciation book IDs** across both houses:
- `CURR` — current / active depreciation book (financial reporting)
- `HIST` — historical depreciation book

Multi-book assets therefore have one CURR row and one HIST row in `asset_depreciation`. The `depr_book_id` column in `asset_groups` and `asset_depreciation` will always be one of these two values. Do not expect other book names.

### `aattrans` — dc_flag: include BOTH values (corrected September 2026)

**`dc_flag = -1` rows are real postings and must be included.** In June 2026 they were read as year-end reset reversals of the `dc_flag = 1` rows, because `SUM(amount)` per trans_type came to zero once both were included, and every run file filtered to `dc_flag = 1`. That reading was wrong. Each posting has both sides in `aattrans`, on different accounts (cost `1xx00` against control `1xx05`, depreciation `1xx15` against the P&L charge `57000`, revaluation against reserve `70000`). Two sides of the same entry always sum to zero, which explains the June result without any reversals.

Proven on `LB22JOHN` (September 2026): summing all `dc_flag` values reproduces Parliament's CURR NBV £352,000.00, HIST NBV £43,760.32 and reserve −£308,239.69 exactly. `dc_flag = 1` alone does not. `LB1PARLI` matched under the old filter only because its postings are all OS, and OS has no `dc_flag = -1` rows. The filter has been removed from `asset_balances_HOC_run.sql` / `asset_balances_HOL_run.sql`, so the HoC extract must be re-run. Under the old filter, NBV was understated for any asset with activity since 2013, `DQ-NBV-K03` (postings net to zero) failed by millions, and `DQ-NBV-K02`'s reserve was wrong.

The row counts and amounts in the trans_type table below are `dc_flag = 1` only, so they describe one side of each posting.

### `aattrans` — trans_type codes confirmed from real data (June 2026)

The following were verified by running `SELECT trans_type, dc_flag, COUNT(*), SUM(amount) FROM aattrans GROUP BY trans_type, dc_flag` on the real Parliament databases:

**Confirmed and understood:**

| Code | Meaning | HOC rows (dc=1) | HOL rows (dc=1) |
|------|---------|----------------|----------------|
| CA | Capitalisation (original cost) | 62,737 | 10,131 |
| PC | Post-capitalisation addition / betterment | 263 | 1,340 |
| ND | Normal (periodic) depreciation | 2,594,255 | 382,061 |
| ED | Unconfirmed — Parliament's own reference table lists it as "??" (September 2026). Previously assumed "Extraordinary depreciation". | 366 | 34 |
| FD | **Manual depreciation** — per Parliament's reference table (September 2026). Previously documented as "Final depreciation at disposal", which was wrong. Checks grouping FD with ND/ED as generic depreciation (`DQ-AB-K03`, `DQ-AF-X02`) are unaffected, but nothing should treat FD as disposal-related. | 12 | 2,354 |
| SA | Disposal | 98,109 | 25,829 |
| VN | Revaluation movement | 487 | 327 |
| CI | Calculatory Interest — **excluded from extract** (internal mgmt charge, does not affect NBV or GL) | 6 | 36 |

**Confirmed absent from real data (were in spec as assumed):**
- `ZU` (grant credit) — does not appear in either house. Grant-funded assets may be handled differently or not used.
- `RV` (reversal) — does not appear. Reversals may be handled via negative amounts on the original type.

**Unknown trans_types found in real data — awaiting Parliament confirmation (see QUESTIONS_FOR_PARLIAMENT.md Q3):**

| Code | HOC rows (dc=1) | HOC total amount | HOL rows (dc=1) | HOL total amount | Pattern |
|------|----------------|-----------------|----------------|-----------------|---------|
| NF | 3,874 | £13.0m | 9,857 | £1.97m | Paired with NT (identical counts + amounts) |
| NT | 3,874 | £13.0m | 9,857 | £1.97m | Paired with NF |
| RF | 68 | £0 | 31 | £15.3m | Paired with RT — zero at HOC |
| RT | 68 | £0 | 31 | £15.3m | Paired with RF |
| TF | 51 | £15.0m | 50 | £178.9m | Paired with TT — largest unknown |
| TT | 51 | £10.9m | 50 | £44.6m | Paired with TF |
| OS | 51,297 | £0 | 21,799 | £0 | **No dc_flag=-1 counterpart at all** — anomalous. Zero amounts. |
| WU | — | — | 179 | £12.7m | HOL only |
| TC | 8 | £31k | 10 | £0 | Small/zero |

**Descriptions from Parliament's own reference table (September 2026)** — still listed by them as "unconfirmed", but they give meanings:

| Code | Parliament's description |
|------|--------------------------|
| NF | Change category From (HAIS code) |
| NT | Change category To (HAIS code) |
| OS | Historical assets — capitalisation imported from the predecessor system at migration (31 Mar 2013) |
| RF | Regroup From (asset group) |
| RT | Regroup To (asset group) |
| TC | Transfer to, capitalisation transaction |
| TF | Transfer from |
| TT | Transfer to |

This confirms the NF/NT, RF/RT, TF/TT pairs are internal reclassification/transfer movements. Parliament queried why TF/TT counts don't match each other the way NF/NT and RF/RT do — still open. **None of this blocks the NBV formula any more** — see "NBV calculation — confirmed rule" below: NBV is account-based, so every trans_type is included automatically by the account it posts to, and there's no need to classify each type as add/subtract.

**OS is not zero-value.** The "all zero amount" figures in the table above came from our own extract summing every GL account for a trans_type together. OS postings hit a cost account and its contra/control account (and a depreciation account and its P&L contra), which are designed to net to zero. Split by `account`, OS rows carry the asset's full opening position at migration. Confirmed on asset `LB1PARLI` (1 Parliament Street): OS rows in accounts `14000` + `14015` = £14,817,600 (CURR) and £7,561,260 (HIST), exactly Parliament's own NBV at 31 Mar 2013.

**VN count anomaly (HOC):** `dc_flag=1` has 487 VN rows but `dc_flag=-1` has only 477. Originally read as 10 revaluations "without a year-end reset mirror"; given the corrected `dc_flag` reading above, it more likely means 10 revaluations whose two sides are split differently. Not investigated.

### Amount sign convention — SUPERSEDED (September 2026)

This analysis was done on `dc_flag = 1` rows only, aggregated by trans_type, and is no longer relevant. NBV now sums signed account-level amounts across both `dc_flag` values, so no sign is applied by trans_type. Kept for history only.

Checked directly against real `asset_balances_HOC/HOL.csv` (the aggregated per-`(client, asset_id, depr_book_id, trans_type)` extract): the vast majority of `total_amount` values are positive across all trans_types, confirming **amounts are stored as absolute positive magnitudes, not pre-signed values**. Whenever an NBV formula is built, it should apply signs by trans_type category (positive for CA/PC/VN, negative for ND/ED/FD/SA) rather than trusting a sign already present in the source data — no double-negation risk.

Only 105 negative `total_amount` instances exist in the extract, almost all on `ND`, and almost all small (~-0.02, consistent with rounding/correcting entries rather than a systemic convention). This is the opposite of what a signed-storage convention would produce (which would show negative values on the *majority* of `ND` rows, since depreciation is the routine transaction, not the exception) — so these are isolated anomalies, not evidence against the positive-magnitude conclusion.

**One anomaly worth investigating directly:** a single asset shows `CA = -1,167` and `ND = -1,167` — an identical-magnitude negative pair, not rounding noise. Likely a capitalisation posted and later reversed, with a matching depreciation reversal. Not yet traced to a specific `asset_id` — worth pulling that asset's full transaction history to confirm before treating it as understood.

### Balance formula status — NOT IMPLEMENTED (corrected September 2026)

**No NBV calculation exists anywhere in the codebase.** This section previously stated a formula was live in `assets.py` / `get_asset_volumetrics` — that was wrong. Checked directly: `assets.py`'s "Balances" card sums transaction **counts** by type (`conf_by_type`), not amounts, and has no `ZU` reference or amount-subtraction logic anywhere. `get_asset_volumetrics` (in `dashboard/core/volumetrics.py`) computes asset register counts (active/inactive/grant/stale/WIP) — it has nothing to do with NBV either, despite the name similarity. The only other "NBV" references in the codebase are two DQ check stubs (`DQ-AB-K04`, `DQ-AB-K05` — see below, both always return `False`) and a cosmetic label on an unrelated join-path diagram in `app.py`. **No test, check, tracker, or export has ever calculated or reported an NBV figure to Parliament.**

The trans_type-based formula previously planned here (`NBV = (CA + PC + VN + ZU) − (ND + ED + FD + SA)`) is **superseded** — see below. It was never implemented, and it would have needed every unknown trans_type classified first.

### NBV calculation — confirmed rule (September 2026, HOC only)

NBV is derived **by GL account, not by trans_type**. Rule given directly by Parliament's asset team:

```
NBV (per asset, per depr_book) = SUM(amount) across ALL trans_types
                                 WHERE account starts with '1'
                                 AND account ends in '00' (cost/valuation) or '15' (accumulated depreciation)
```

Every other account is excluded — e.g. for `LB1PARLI`: `14005` (Freehold buildings control, contra to `14000`), `57000` (Depreciation – Tangible FA, P&L contra to `14015`), `70000` (Fixed asset revaluation reserve). Across all five accounts an asset's postings net to zero; only the `…00`/`…15` accounts form NBV.

**`aattrans` has a native `account` column** — confirmed by querying `LB1PARLI` directly. `asset_balances_HOC_run.sql` / `asset_balances_HOL_run.sql` now include `account` in the `SELECT` and `GROUP BY`, so `asset_balances` is one row per `(client, asset_id, depr_book_id, trans_type, account)`. `data_engine.py` needed no change — `account` is already in the global `string_cols` list.

**Validation on real HOC data:**
- `LB22JOHN`: with **all `dc_flag` values** included, CURR NBV £352,000.00 and HIST NBV £43,760.32 match Parliament exactly (`dc_flag = 1` alone does not; see the dc_flag section above).
- `LB1PARLI`: OS rows alone reproduce Parliament's NBV at the 31 Mar 2013 migration date to the penny (CURR £14,817,600, HIST £7,561,260). OS has no `dc_flag = -1` rows, so this asset couldn't have exposed the `dc_flag` filter problem. Summing all trans_types on the same accounts gives the current NBV (~£53m) — the movement since 2013 is revaluation, since land and buildings are **revalued, not depreciated**. So NBV must always include every trans_type, not just OS.
- `LB22JOHN` (22 John Islip): the revaluation reserve reconciles. Parliament's convention: **RR = Current value − Historical value** = £352,000.00 − £43,760.32 = £308,240, which is the total posted to account `70000`. `70000` holds it as a ledger credit (−£308,239.69), so the dashboard shows the reserve as `−SUM(70000)` (positive) and compares it to CURR − HIST. The per-period movements reconcile too (e.g. period 201200: 70000 −275,534.88 = HIST 140,465.12 − CURR 416,000), but our extract has no period column, so only the lifetime total is checked.
- Coverage: 593 HOC assets have no account matching the pattern. All 593 have **zero** `aattrans` history (564 active + 29 not active), so none is a counter-example to the rule — they're the same no-history population `DQ-AB-X03` targets.
- `bflag`/`res_bal`/`account_type` on `aglaccounts` do not cleanly separate NBV accounts from contra accounts. Don't look for a field-based rule — the account-number rule is the confirmed one.

`asset_balances_HOC.csv` has been re-extracted with the `account` column on the Parliament laptop (September 2026). **It must be re-extracted again** without the `dc_flag = 1` filter (see the dc_flag section above).

**Built (September 2026)** — see "NBV section of the Assets tab" below.

**Still to do:**
- Run on the Parliament laptop against real data — everything below was built and verified on dummy data only.
- **HOL is unconfirmed.** HOL accounts use a letter-prefix format (e.g. `A1000`), so the "starts with 1" rule can't transfer as-is. Get HOL's equivalent from Parliament before applying NBV to HOL. HOL's `asset_balances` re-extract is also still blocked by the `aatasset` permission issue.
- A land/buildings asset should show `depr_method = 'NOD'` in `asset_depreciation` — worth confirming on `LB1PARLI`, since it would let revalued assets be identified directly.

### NBV section of the Assets tab (HoC only, September 2026)

**Calculation — `dashboard/core/asset_nbv.py`.** `build_asset_nbv(frames)` is called at the end of `load_data()` (like `unit4_contract_refs`, rebuilt every load, never pickled) and adds two frames, HoC only:
- `asset_nbv_books` — one row per `(client, asset_id, depr_book_id)`: `cost` (1xx00 accounts), `depreciation` (1xx15), `nbv` = cost + depreciation, `reserve` (70000), `other`, `net_all_accounts`, trans types present, plus the book's `depr_method`.
- `asset_nbv` — one row per asset, CURR and HIST side by side (`curr_nbv`, `hist_nbv`, `curr_cost`, …), `reval_reserve` (−SUM(70000), positive), `reval_expected` (CURR − HIST), `reval_variance`, `origin` (`Capitalised in Unit4` / `Migrated (OS)` / `Migrated + Unit4 additions`), `nbv_band`, and master fields (description, group, status). This is the table the DQ checks and the tab use.
Neither frame is added if `asset_balances` has no `account` column (an extract from before September 2026); the tab then shows a "re-run the extract" message. Tolerance for "zero" and reconciliation is £1 (`TOLERANCE`). `build_asset_nbv` and `nbv_population` are hashed into `_engine_sig()`; `run_dq_analysis` tracks `asset_balances`/`asset_master`/`asset_depreciation` as the per-check cache sources for `asset_nbv` checks.

**Tab — `dashboard/tabs/assets_nbv.py`**, rendered by `assets.py` between the intro cards and the general DQ section. All figures are active assets (status `N`) with at least one NBV account:
- Rule banner and KPI strip (CURR NBV, HIST NBV, revaluation reserve vs CURR − HIST, assets valued, nil NBV)
- Assets by NBV band (clickable) and origin tiles (legacy OS vs Unit4-capitalised, clickable)
- **Removed October 2026, per direct request:** the negative NBV KPI card, the NBV by asset group chart, the top 15 assets table and the asset inspector (dropdown + account × trans_type pivot, with its two callbacks in `app.py`). The Balance History card was also removed from the Assets tab's volumetrics intro. Negative NBV is still covered by `DQ-NBV-V01`.
- NBV data quality scorecard + grid (`render_dimension_grid(..., key_prefix='nbv-')`). The general asset DQ section below excludes `DQ-NBV-*` so they aren't shown twice.

Band chart bars (`{'type': 'nbv-chart', ...}`) and origin tiles (`{'type': 'nbv-origin-btn', ...}`) open the shared modal via `handle_asset_nbv_click` in `app.py` (export context type `asset_nbv`, handled in `export_modal_to_csv`); `close_modal` also resets `nbv-chart` clickData so the same bar can be clicked again. Verified with raw `_dash-update-component` round trips for every callback.

**DQ checks — `DQ-NBV-*` in `asset_rules.py`, table `asset_nbv`, scope 19.** Populations live in `nbv_population()` (shared by `run_dq_analysis` and `get_failing_records`), not in the lambdas. Drill-down evidence always shows the same NBV columns (`NBV_EVIDENCE_COLS`, prefixed `ASSET_NBV.`), with CURR and HIST cost, accumulated depreciation and NBV side by side.

**Column names — `COLUMN_LABELS` in `asset_nbv.py`** is the one source of display names for the tab tables, check drill-downs, "Critical fields" chips and all NBV exports. Terminology, agreed with the user: the `1xx00` account is **"cost / valuation"** in the CURR book (revalued land and buildings carry a current valuation there, not what was paid) and plain **"cost"** in the HIST book (never revalued); the `1xx15` account is **"accumulated depreciation"** in both. Revaluation is not depreciation: it moves the `1xx00` account against the `70000` reserve, and buildings are depreciated as well as revalued (only land isn't). `00` = cost and `15` = depreciation was inferred from `LB1PARLI`'s account names and then confirmed by the user against `aglaccounts` descriptions for every matching account. Labels use plain hyphens, not "−", so they survive opening the CSV exports in Excel.

| Check | Dimension / Severity | Population (all active) | Fails when |
|---|---|---|---|
| `DQ-NBV-C01` | Completeness / High | assets with postings | no 1xx00 or 1xx15 account at all |
| `DQ-NBV-V01` | Validity / High | with an NBV account | CURR or HIST NBV < −£1 |
| `DQ-NBV-K01` | Consistency / Medium | with an NBV account, CURR book, no real disposal | CURR NBV within £1 of zero — fully written down, still on the register |
| `DQ-NBV-K02` | Consistency / High | CURR and HIST books | reserve (−SUM(70000)) differs from CURR − HIST by > £1 |
| `DQ-NBV-K03` | Consistency / Medium | assets with postings | all accounts don't net to zero in a book. Failed by millions on real data under the old `dc_flag = 1` filter, which dropped one side of most postings; should mostly pass once the extract includes both values |
| `DQ-NBV-K04` | Consistency / Medium | with a real disposal | CURR NBV not cleared after disposal (may be a partial disposal) |

**NBV checks never vanish for HoC.** Elsewhere, `run_dq_analysis` drops any check whose population is empty (`total == 0`), so it disappears from the grid entirely. For `asset_nbv` checks with house `HOC` it keeps the row instead (0 assessed, 0 flagged, Green) — found when `DQ-NBV-K04` vanished from the Consistency widget on real data after the zero-SA fix emptied its population. Scoped to NBV/HoC only, since other checks (e.g. HOC-only or Atamis existence checks) rely on empty rows being dropped.

**"Real disposal" (`has_disposal`)** = an SA posting of at least £1 (either sign) to a `1xx00`/`1xx15` account. Real data has SA rows with a zero amount; the first version counted any SA row as a disposal, which put 100% of `DQ-NBV-K04`'s population in failure on real data (found by the user, September 2026). Zero-value SA rows are now ignored, so those assets fall into `DQ-NBV-K01`'s population instead.
| `DQ-NBV-K05` | Consistency / Low | CURR method LNA/LNB, cost > £1 | no accumulated depreciation |

These replace the old `DQ-AB-K04`/`DQ-AB-K05` stubs, which were removed.

**Dummy data — `scripts/generate_asset_nbv_dummy_data.py`**, run automatically at the end of `generate_asset_data.py`. Reshapes the HoC files only: books become CURR/HIST (every clean asset gets both), dummy method codes map to real ones (LNA/LNB/MAN, buildings NOD), each balance row becomes account-level postings with contra entries so accounts net to zero, ~40% of active buildings become legacy OS assets, CURR-only revaluations post to 70000, and one planted asset (`ANBV00xx`, `_edge_case` = check ID) per `DQ-NBV-*` check. Every planted case is caught; the other hits come from older `DQ-AB-*` planted edge cases (e.g. depreciation with no capitalisation, which genuinely gives a negative NBV). HoL dummy files are untouched.

### Depreciation method codes — confirmed June 2026

Parliament uses four depreciation method codes across both houses:

| Code | Meaning | Requires `lifetime` | Requires `depr_percent` | HOC | HOL |
|------|---------|--------------------|-----------------------|-----|-----|
| `LNA` | Net book value ÷ lifetime | Yes (`lifetime > 0`) | No | ✓ | ✓ |
| `LNB` | Capitalised amount × fixed percentage | No | Yes (`depr_percent > 0`) | ✓ | No |
| `MAN` | Manual (manually calculated) | Unknown | Unknown | ✓ | ✓ |
| `NOD` | Not depreciated | No | No | ✓ | ✓ |

**`LNB` is HOC-only** — any HOL record with `depr_method = 'LNB'` is invalid data.

**MAN (manual):** whether `lifetime` or `depr_percent` is required for MAN is not yet confirmed. No checks on MAN-specific field requirements have been written until this is clarified.

DQ checks updated to reflect confirmed codes (June 2026):
- `DQ-AD-V04` — tightened to flag `LNA` with `lifetime <= 0` only
- `DQ-AD-C05` — rewritten: flags `LNB` with `depr_percent <= 0`
- `DQ-AG-V05` — removed December 2026, per direct request (was: `LNA` with `lifetime <= 0` at group level)
- `DQ-AG-C03` — new: flags `LNB` with `depr_percent <= 0` at group level

Removed as no longer applicable: `DQ-AD-V01`, `DQ-AG-V01` (valid method list was wrong), `DQ-AD-C04` (duplicate of DQ-AD-V04), `DQ-AD-K03` (switch flag referenced BAL which does not exist).

### Checks requiring verification before results are reliable

| Check | Dependency |
|-------|-----------|
| `DQ-NBV-*` | Built on the confirmed NBV rule, verified on dummy data only. `DQ-NBV-K03` rests on one real example (`LB1PARLI`). The old `DQ-AB-K04`/`DQ-AB-K05` stubs were removed and replaced by these. |
| `DQ-AB-K01`, `DQ-AB-K02`, `DQ-AB-K03` | These three are genuinely implemented and live (trans_type presence/pairing logic, not NBV-dependent) — unaffected by the NBV gap |
| Any future check referencing `ZU` | ZU does not exist in real data |
| DQ-AD-C05, DQ-AG-C03, DQ-AD-V04 | Live but unvalidated — depreciation method meanings confirmed, but no real data run yet to verify results are sensible |
| DQ-MAN-* (any future MAN checks) | lifetime/depr_percent requirements for MAN not yet confirmed |

**Note:** `DQ-AB-V01` (unexpected trans_type) was removed. `DQ-AB-K02` and `DQ-AB-K03` now treat `OS` (historical capitalisation from prior system) as equivalent to `CA` — assets with only an `OS` capitalisation record are no longer flagged.

### Removed checks — October 2026 (per direct request, after the NBV and dc_flag work)

Removed from `asset_rules.py`, `data_engine.py` (column highlights, drill-down blocks, `_engine_sig`), `app.py` (join-path banner) and the dummy generator. Listed here so earlier tracker comments on them can be reconciled:

- **`DQ-OS-C01`, `DQ-OS-K01`, `DQ-OS-K02`** (and helpers `_os_capitalised_asset_ids`, `_os_assets_with_real_depreciation`). Built on "OS carries £0, so the original cost may never have been captured". Disproven: the £0 came from the old extract netting cost against its control account. Split by account, OS carries the asset's full 2013 opening position. The helpers also ignored the account rule. The NBV checks cover the real question.
- **`DQ-AB-X02`** "Balance for missing book" (balance row's `(asset_id, depr_book_id)` not in `asset_depreciation`). Removed per direct request after it flagged assets whose book visibly exists in the depreciation extract; the exact-match join on unstripped IDs was the likely cause, not investigated further.
- **`DQ-AB-X01`** "Orphaned balance" and **`DQ-AM-R01`** "Transaction with no matching master record" (identical logic: balance `asset_id` not in `asset_master`). Removed per direct request: they flagged assets that are definitely in master. The balances extract inner-joins `aatasset`, so a genuine orphan can't occur in HoC anyway. (`DQ-AM-R03` was already gone; its leftover join-path banner was removed too.)
- **`DQ-AF-X01`** "SA transaction on active asset". Counted any SA row in `asset_trans_flags`, including the zero-value SA rows found on real data, which aren't disposals. Overlaps `DQ-NBV-K04`, which uses the corrected disposal rule. **Restored mid-October 2026, per direct request, exactly as it was:** any SA row (including £0 rows) on an asset with master status `N`, one row per asset in the drill-down. HoC is CA only, because `_apply_asset_client_scope()` already filters `asset_trans_flags` and `asset_master`. The £0-SA fix was offered and declined, so the count stays comparable with earlier tracker comments. The dummy-data planted case is back in `generate_asset_data.py`.

### DQ-AB-V02 rebuilt — capitalisation never completed (October 2026)

Earlier tracker comment from Parliament on the old `V02` (58 HoC assets): capitalisation in Unit4 is three steps. Step 1 creates a blank asset record, step 2 adds the transaction details, step 3 posts the journal to the GL. These assets were abandoned after errors in step 2, so no journal was posted, the amounts are £0, and they **can be excluded from migration**.

The old row-level test (`trans_type = CA AND total_amount = 0`) counted each asset several times once the extract became account-level. Rebuilt with the same ID, one row per **non-closed** asset (`asset_master`, status `!= 'C'`, matching the balances extract and the original test; both houses; joined to `asset_balances`): an asset fails if it has CA rows and **every CA row is £0**, on every account and in both books. Other transaction types are ignored, as in the original. It's not "the CA total is zero", because a real capitalisation also nets to zero (cost against control).

**How it got here (real data, October 2026):** the first rebuild required CA to be the only transaction type and active status only, and found 32 of the original 58. Widening to "every row £0, any type" found 44: depreciation runs post £0 `ND` lines against these assets (e.g. `IS115086`), and some had other rows too. The user asked to match the original, so the rule now mirrors it: CA rows only, other types ignored, all non-closed statuses. The pop-up shows each asset's status, trans types and count of non-zero rows of other types, so anything unusual is visible.

**NBV exclusion is stricter than the flag:** an asset is only removed from NBV figures and `DQ-NBV-*` populations if it's flagged **and** has nothing on its cost or depreciation accounts in either book. A valued asset with a stray £0 CA line (e.g. a legacy OS asset) is flagged by V02 but stays in NBV. Known edge: an asset capitalised and then fully reversed on the same accounts also aggregates to all £0 and would be flagged; it has no value either, but the explanation differs. Logic lives in `not_capitalised_asset_ids()` in `core/asset_nbv.py`, hashed into `_engine_sig()`. Drill-down and export show asset, description, group, status, capitalisation date, the master's original amount, books, and the count of £0 CA rows.

These assets are flagged `not_capitalised` in `asset_nbv` and excluded from every NBV figure and every `DQ-NBV-*` population (`active()` in `asset_nbv.py`), so they're reported once, here, rather than also showing up as "zero NBV" or "no NBV account". The NBV headline card shows how many were excluded. Assets abandoned at **step 1** have no `aattrans` rows at all, and are caught separately by `DQ-AB-X03`.

### DQ-AB-X05 — active asset with a depreciation book but no postings (October 2026)

Added per direct request, to identify the gap between `DQ-AB-X03` (active asset, no postings in `asset_balances`) and `DQ-AD-X02` (active asset, no row in `asset_depreciation`). On real HoC data X03 was 22 higher than X02. Assets missing both appear in both counts and cancel out, so `X03 − X02 = (book but no postings) − (postings but no book)`. The difference is a net figure, not the size of either group. X05 lists the first group directly: `asset_master` status `N`, `asset_id` in `asset_depreciation`, not in `asset_balances`. It matches on `asset_id` across both houses, the same as X02 and X03, so the three reconcile exactly. `X03 − X02 = X05 − (postings but no book)` was verified on dummy data for both houses. The ID `DQ-AB-X04` was skipped because an old, removed check used it (`sql/asset_balances.sql`, plus a stale banner in `app.py`). The drill-down is one row per asset, showing its depreciation books and methods. It sits before the `for_export` shortcut, so exports match the modal.

### HoC asset team review register (December 2026)

The HoC asset team reviewed every failing CA asset and recorded an outcome per asset + test; Tom added a `TL Action` column (Clear / Remain / Exclude). The register is `data/assets/asset_rules_HoC.csv` (or `.xlsx`; newer wins). It's gitignored, so the live copy is dropped into `data/assets/` on the Parliament laptop. Logic lives in `dashboard/core/asset_review.py` (hashed into `_engine_sig()`; the register's content is also folded into each asset check's cache signature, so editing it reruns them). HoC only. Test IDs are normalised (`DQ-Af_X01` → `DQ-AF-X01`), and the ID column is matched whether a drill-down calls it `asset_id` or `Asset`.

**Only applied to a versioned run** (`python run_dashboard.py assets v2`). The plain run is the "before" baseline with no review applied, so before (v1 extract, no register) and after (v2 extract + register) can be compared side by side.

Decisions agreed with the user:
- **Exclude = the whole asset is out of scope.** One Exclude line drops the asset from every HoC asset table at load (`apply_asset_review`, after `_apply_asset_client_scope` and before `build_asset_nbv`), so it leaves every test and the NBV figures.
- **Remain = accepted, scored separately.** `dq_results` gains `accepted`, `open_failing` and `cleared_failing`. `failing` stays the total flagged, so the drill-down row count still matches. `error_rate`, `pass_rate`, `passing` and `rag` use the open failures only (`failing − accepted`).
- **Clear = nothing hidden.** If a cleared asset still fails, it stays open and is counted in `cleared_failing`, so the fix can be chased.
- Any other TL Action value (e.g. `?`) counts as not reviewed.
- Export: `python scripts/generate_full_export.py assets HOC v2`. A versioned run writes `_v2`-suffixed tracker and evidence files (so the before export is kept), and each evidence file's Check Info sheet shows Accepted / Open Failing / Cleared but Still Failing. `generate_tracker.py` has no version argument, so it never applies the register.
- A review only covers the test it was recorded against (match is asset ID + test ID). A failing asset reviewed under a different test stays open, but its drill-down outcome reads "Reviewed under another test: <test> (<action>)" with those tests' comments, instead of "Not reviewed".

Where it shows: a "HoC Asset Team Review" card on the Assets tab (excluded assets, accepted count, cleared-but-still-failing count); the modal sidebar ("X open of Y flagged" plus the accepted and cleared lines); `review_outcome` / `review_comment` / `reviewer` columns in drill-downs and exports (`get_failing_records` wraps `_get_failing_records`); and tracker/full-export columns when any review applies. Verified on dummy data with a planted register only; the real register's IDs don't match dummy assets.

**Asset check review (October 2026)** — still to decide, kept for now:
- `DQ-AB-K02` / `DQ-AB-K03` (disposal / depreciation without capitalisation): look for a `CA`/`OS` row, so assets that arrived by transfer, regroup or category change (`TF`/`TT`, `RF`/`RT`, `NF`/`NT`) will be flagged despite having a value. An NBV-based replacement would be "depreciation posted but nothing in the cost/valuation account".
- `DQ-AB-C01`–`C04`, `V03`, `X01`, `X02`, `DQ-AM-R01` count rows in `asset_balances`, which is now one row per account with both sides of each posting, so counts rise without any change in data quality.
- Every asset check's population is now `CA` only, so counts commented on before CM was removed won't reconcile.

---

## Purchase Orders (PO) Domain — Implementation Details

**HoC only** — `apoheadhistr` confirmed empty at Parliament, so there is no HOL PO data. Frames: `apoheader` (`SUBDIR['po']` → `po_header_HOC.csv`) and `apodetail` (`po_detail_HOC.csv`). 9 DQ checks are live in `dashboard/core/rules/po_rules.py` (`get_po_checks()`, scope 15), covering Completeness/Validity/Consistency/Uniqueness across both tables — see below. The tab (`dashboard/tabs/po.py`) follows the same pattern as every other domain: volumetrics/story sections first, then `render_dimension_scorecard()` + `render_dimension_grid()` (from `dashboard/shared/dimensions.py`) at the bottom, driving the same modal drill-down as Suppliers/GL/Assets. `render_tab(dq_results, frames)` — note the argument order matches `gl.py`/`suppliers.py`/`customers.py`, not the `(frames, dq_results)` order used earlier in the PO tab's own volumetrics-only phase. Cross-domain checks (PO → Suppliers via `apar_id`, PO → GL via `account`/dimension values) are not yet implemented — that's the next phase.

### `apoheader.status` — confirmed codes (July 2026)

| Code | Meaning |
|------|---------|
| `N` | Not ordered — PO raised and approved but the PO document has not yet been created. Document creation is automated; a PO changes from `N` to `O` at least every 15 minutes. A PO sitting at `N` for longer than that indicates a stuck automation job, not a normal state. |
| `O` | Ordered — PO is active. |
| `A` | Confirmed — the PO is confirmed. No further detail on where this sits relative to `O` in the workflow; rare (~0.5% of volume). |
| `F` | Finished — automatically set by the system when the PO has been used completely (fully receipted/invoiced). |
| `C` | Closed — manually closed by a user, usually while funds are still left on the PO (i.e. an intentional write-off of remaining commitment). |
| `T` | Terminated — manually set by a user, intended only for POs raised in error. Cannot be reopened afterwards. Not recommended for general use, so a non-trivial volume of `T` is itself a process signal. |

These are the only six confirmed values (no confirmed `P` status). `wf_state` is not extracted (see `PO.sql` — Parliament has not yet confirmed whether workflow is used on POs; run the `PO.sql` diagnostic query on the Parliament laptop against real data if this needs revisiting).

**Active vs historical grouping used in `po.py`:**
- Active/open commitment: `O`, `N`, `A`
- Historical/closed: `F`, `C`, `T`

**DQ checks implemented in `po_rules.py` (20 total):**

| Check ID | Table | Dimension | Severity | Population | Logic |
|---|---|---|---|---|---|
| `PO_DUP_HEADER` | apoheader | Uniqueness | High | all rows | duplicate `(client, order_id)` |
| `PO_NO_SUPPLIER` | apoheader | Completeness | High | status != T | `apar_id` blank |
| `PO_INVALID_ORDER_DATE` | apoheader | Validity | Medium | status != T | `order_date` null |
| `PO_FUTURE_ORDER_DATE` | apoheader | Validity | Medium | status != T | `order_date` in the future |
| `PO_BAD_EXCH_RATE` | apoheader | Validity | Low | status != T | `exch_rate` <= 0 |
| `PO_STUCK_NOT_ORDERED` | apoheader | Consistency | Medium | status == N | `order_date` > 1 day old |
| `PO_FINISHED_WITH_BALANCE` | apoheader (joins apodetail) | Consistency | Medium | status == F | >5% of ordered value unaccounted for by invoicing, using `GREATEST(arr_amount, invoiced)` per line — not `vow_amount` (receipt); see below for why |
| `PO_ORPHANED_SUPPLIER` | apoheader (joins asuheader) | Consistency | High | status != T | `apar_id` not found in the supplier master on `(client, apar_id)` |
| `PO_INACTIVE_SUPPLIER` | apoheader (joins asuheader) | Consistency | Medium | status in (O,N,A) | matched supplier's own `status = 'C'` |
| `PO_LINE_NEG_AMOUNT` | apodetail | Validity | Medium | status IN (O,N,A) | `amount` < 0 on an open PO line (no confirmed credit-note category for PO lines, unlike AP/AR) |
| `PO_ARR_EXCEEDS_AMOUNT` | apodetail | Validity | Medium | status in (O,N,A) | `invoiced` exceeds `amount` — `arr_amount` no longer checked, see below for why |
| `PO_LINE_NO_CATEGORY` | apodetail | Completeness | Low | all rows | `art_gr_id` blank |
| `PO_DUP_LINE` | apodetail | Uniqueness | High | all rows | duplicate `(client, order_id, line_no, sequence_no)` |
| `PO_HDR_LINE_CONTRACT_MISMATCH` | apodetail (joins apoheader) | Consistency | Low | all rows | line's own `contract_id` != its header's `contract_id`, including one side blank and the other populated |
| `PO_LINE_ORPHAN_ACCOUNT` | apodetail (joins aglaccounts) | Consistency | High | all rows | `account` not found in the chart of accounts (house-scoped, no client key — same convention as `GL_BAL_ORPHAN_ACC`) |
| `PO_LINE_CLOSED_ACCOUNT` | apodetail (joins aglaccounts) | Consistency | Medium | all rows | matched account's own `status != 'N'` |
| `PO_LINE_INVOICED_AHEAD_OF_RECEIPT` | apodetail | Consistency | Low | status IN (O,N,A) | `invoiced - vow_amount` > £100 — invoiced materially ahead of recorded receipt on an open PO; kept Low pending Parliament confirming expected sequencing |
| `PO_LINE_AMENDED_VALUE_MISMATCH` | apodetail | Validity | Low | amend_no > 0 | `amount` == `com_amount` — an amendment was recorded but the committed value never actually changed (a no-op amendment); see below for why this is the inverse of the first version tried |
| `PO_LINE_UNINVOICED_RECEIPT_OVER3M` | apodetail | Consistency | Medium | shared base pop. (see below) | days since `deliv_date` ≥ 90 |
| `PO_LINE_VOW_CALC_MISMATCH` | apodetail | Validity | Medium | status IN (O,N,A) | `vow_amount` ≠ `vow_val * unit_price` on an open PO line — raw data corruption in one of the three fields, not a process issue |

All join checks use named helper functions in `po_rules.py` rather than inline lambdas (`_po_finished_with_balance`, `_po_orphaned_supplier`, `_po_inactive_supplier`, `_po_line_orphan_account`, `_po_line_closed_account`, `_po_hdr_line_contract_mismatch`). `_po_finished_with_balance` mirrors the exact vectorized pandas logic already proven in `po.py`'s `_compute_metrics` (`finished_bal`). Population filtering is a per-check_id branch in both `run_dq_analysis()` and `get_failing_records()` in `data_engine.py` (same dual-location pattern as every other domain's per-check population overrides): for `apoheader`, default excludes `T` (raised in error), with `PO_DUP_HEADER` using the full population regardless of status, `PO_STUCK_NOT_ORDERED` scoped to `N` only, `PO_FINISHED_WITH_BALANCE` scoped to `F` only, and `PO_INACTIVE_SUPPLIER` scoped to `O`/`N`/`A` only; for `apodetail`, default is all rows, with several checks (see below) scoped to `O`/`N`/`A` only.

**`PO_TERMINATED_WITH_INVOICING` and `PO_LINE_NEVER_MATCHED` were removed (August 2026)** per direct request — both checks, their population-filter branches, `get_check_columns()` entries, and (for `PO_LINE_NEVER_MATCHED`) its named helper `_po_line_never_matched` were deleted from `po_rules.py`/`data_engine.py`. `PO_TERMINATED_WITH_INVOICING` had been rebuilt earlier this session after direct pushback (see git history for that reasoning if ever revisited) but is now removed entirely rather than kept.

**Five more checks removed and two re-scoped to open POs (August 2026), per direct request.** Removed entirely: `PO_LINE_MATCH_EXCEEDS_RECEIPT` (arr_val > vow_val), `PO_LINE_ARR_CALC_MISMATCH` (arr_amount ≠ arr_val × unit_price), `PO_HDR_LINE_DATE_MISMATCH` and `PO_HDR_LINE_STATUS_MISMATCH` (line-vs-header divergence checks, along with their named helpers `_po_hdr_line_date_mismatch`/`_po_line_status_mismatch` and their `get_failing_records()` early-return enrichment blocks), and `PO_LINE_NO_ACCOUNT` (blank account — `PO_LINE_ORPHAN_ACCOUNT` still separately catches accounts that don't resolve in the chart of accounts). Re-scoped from all rows to `status IN ('O','N','A')`: `PO_LINE_NEG_AMOUNT` and `PO_LINE_VOW_CALC_MISMATCH` — both now only apply to open PO lines, using the same population branch as `PO_LINE_INVOICED_AHEAD_OF_RECEIPT`/`PO_ARR_EXCEEDS_AMOUNT`. Brought the check total from 24 to 19.

**`PO_HDR_LINE_CONTRACT_MISMATCH` added (August 2026), a new line-vs-header divergence check on `contract_id`**, requested directly after the status/date equivalents above were removed — a different field, not a revival of the removed checks. Both `po_header_HOC_run.sql` and `po_detail_HOC_run.sql` extract `contract_id` independently, same relationship as the removed status/date checks. The helper `_po_hdr_line_contract_mismatch` normalises both sides to a stripped string (blank/NaN → `''`) before comparing, so blank-vs-blank correctly reads as agreement — only a genuine mismatch (one side blank while the other is populated, or two different populated values) flags, per the user's explicit spec. Shows 0% on dummy data — `generate_po_dummy_data.py` copies the header's `contract_id` onto every line exactly (`'contract_id': h['contract_id']`), so a real divergence never occurs in the generator. Confirmed as a generator gap, not a logic bug, via a forced synthetic case covering all four combinations (both blank, both same, both different, one blank one populated). Brings the check total from 19 to 20.

**Cross-domain join correctness (July 2026):** every cross-domain check has an explicit, named join in both the check lambda and `get_failing_records()`'s evidence enrichment — never the generic "referential integrity" auto-join in `get_failing_records()` (a hardcoded candidate-key mechanism built for GL/Assets that resolves PO's real `(client, order_id)` header/detail relationship to the wrong `(house, apar_id, voucher_no)` by coincidence, since `client`/`order_id` aren't in its candidate list). Supplier joins use `(client, apar_id)` — `asuheader`'s real unique key, since the same `apar_id` can appear under multiple HOC client codes. Account joins use `account` alone, house-scoped, no client key — matching `GL_BAL_ORPHAN_ACC`'s own existing convention (HOC account codes are shared across its client codes). The two orphan checks (`PO_ORPHANED_SUPPLIER`, `PO_LINE_ORPHAN_ACCOUNT`) need no enrichment beyond bypassing the generic join — showing the raw identifier that doesn't resolve is the evidence for an absence. The two "still references something, but it's inactive" checks (`PO_INACTIVE_SUPPLIER`, `PO_LINE_CLOSED_ACCOUNT`) explicitly merge in the matched supplier's/account's own status so the claim is directly checkable.

**Excel exports (`for_export=True`) now carry the same join evidence as the modal, for PO's 6 join checks only (August 2026).** Discovered while adding `po` support to `generate_full_export.py`: `get_failing_records()` has an early `if for_export: return failing` right after the population filter, before any of the join/enrichment logic runs — so every join check's Excel export previously showed the raw row from its own base table only, with zero evidence of the join that actually drove the flag (e.g. `PO_FINISHED_WITH_BALANCE`'s export was the full 45-column `apoheader` row with no `SUM(amount)`/`SUM(arr_amount)`/`SUM(invoiced)`/`uninvoiced_pct` at all). Fixed by adding a module-level `_PO_JOIN_EXPORT_CHECKS` set (`PO_FINISHED_WITH_BALANCE`, `PO_HDR_LINE_CONTRACT_MISMATCH`, `PO_LINE_CLOSED_ACCOUNT`, `PO_LINE_ORPHAN_ACCOUNT`, `PO_INACTIVE_SUPPLIER`, `PO_ORPHANED_SUPPLIER`) and changing the shortcut to `if for_export and check_id not in _PO_JOIN_EXPORT_CHECKS: return failing` — for exactly these 6 checks, `for_export=True` now falls through into the same explicit early-return block the modal already uses, producing identical columns (verified: `modal_df.equals(export_df)` is `True` for all 6, including a forced synthetic `contract_id` mismatch that confirmed `PO_HDR_LINE_CONTRACT_MISMATCH`'s export shows both `apodetail.contract_id` and `apoheader.contract_id` side by side). Deliberately scoped to these 6 PO checks only — the same narrow-export pattern exists in ~25 more early-return blocks across GL and Assets checks, left untouched since this session's focus was PO-only and some of those blocks narrow to as little as one column, which may be intentional design unrelated to this fix.

**Separately known limitation, not addressed here:** `generate_full_export.py`'s `load_data(tab='po')` call doesn't load `asuheader`/`aglaccounts`, so `PO_ORPHANED_SUPPLIER`, `PO_LINE_ORPHAN_ACCOUNT`, `PO_INACTIVE_SUPPLIER`, and `PO_LINE_CLOSED_ACCOUNT` will always show 0 failures when the script is run standalone, even though they show real failures in the full dashboard (`python run_dashboard.py`, no tab filter). Confirmed by clearing the check cache and re-running the script directly. The `for_export` fix above still applies whenever these checks do have failing rows (e.g. via the full dashboard's own export/print path) — this is a separate, pre-existing scoping limitation in the tab-filtered data load, not something introduced by or fixed as part of this change.

**Known dummy-data limitation (cross-domain checks):** `generate_po_dummy_data.py`, `generate_ap_dummy_data.py`, and `generate_gl_dummy_data.py` were built independently and use disjoint ID ranges — PO's dummy `apar_id` values (plain 4-digit numbers) never match Supplier's dummy `apar_id` values (`SUP00xx`-prefixed), and PO's dummy `account` values (3000s–4500s) mostly don't match the GL dummy chart of accounts sample. This makes `PO_ORPHANED_SUPPLIER` and `PO_LINE_ORPHAN_ACCOUNT` show artificially high failure rates (100% and ~89%) against dummy data — a generator-consistency gap, not a logic bug (verified by calling the check functions directly and cross-checking the raw ID overlap by hand). Real Parliament data pulls all three domains from the same live Agresso database, so this should not occur there. Not fixed in the generators — real-data validation matters more here than synchronising three independent dummy generators after the fact.

**Known dummy-data limitations (the July 2026 batch of checks):** several show 0% against dummy data purely because the generator never introduces the variance being checked for — verified as generator gaps, not logic bugs, by forcing synthetic mismatches and confirming each check fires correctly (see below). `PO_DUP_HEADER` (never generates a duplicate `order_id`), `PO_FUTURE_ORDER_DATE` (no future dates modeled), `PO_LINE_NO_CATEGORY` (`art_gr_id` is always assigned), `PO_ARR_EXCEEDS_AMOUNT` (invoiced/arr figures are always generated as a fraction of `amount`, never above it).

**Cache gotcha discovered while verifying these checks:** `run_dashboard.py` background processes from earlier in a session can survive a `TaskStop`/process-kill attempt (Werkzeug's debug reloader keeps a child process alive) and will silently re-run `load_data()` + `run_dq_analysis()` on any file save — including with stale/partial `frames` (e.g. a `tab='po'`-scoped load missing `asuheader`/`aglaccounts`) — and write the wrong result to the per-check disk cache in `data/.cache/checks/`. This produced a false "0 failures" for both new cross-domain orphan checks the first time they were tested. If a brand-new check ever shows a suspiciously clean result immediately on first run, check for lingering `python.exe` processes running `run_dashboard.py` (`wmic process where "name='python.exe'" get ProcessId,CommandLine`) before trusting the number — kill them and clear the affected `data/.cache/checks/*.pkl` files, then re-run.

**`PO_FINISHED_WITH_BALANCE`'s basis changed from `vow_amount` to `GREATEST(arr_amount, invoiced)` (revised July 2026).** The check originally compared `amount` against `vow_amount` (receipt), reasoning that Parliament's definition of F ("used up completely") is a receipt concept and that `arr_amount` alone lags receipt by design. Real PO line inspection then showed `arr_amount` and `invoiced` disagreeing about invoicing status in *both* directions on genuine records — one fully-invoiced line read `arr_amount=1740, invoiced=0`; one partially-invoiced line read `arr_amount=0, invoiced=75.3` (see `QUESTIONS_FOR_PARLIAMENT.md` #5). A concrete real example surfaced during review: a 2-line PO with `amount` totalling 217, `vow_amount` totalling 205 (94.5% received, so the receipt-based check flagged it), but `arr_amount=0` and `invoiced=217` on both lines — fully accounted for by the `invoiced` field alone. Since neither field can be trusted in isolation, the check now takes `GREATEST(arr_amount, invoiced)` per line before summing, so a genuinely invoiced line isn't missed just because one of the two fields happened to read zero. `dashboard/tabs/po.py`'s own `_compute_metrics` originally mirrored this logic (`finished_bal`) to drive a "Finished-with-balance" callout box on the How POs Get Resolved card, and the `invoicing_agreement`/`disagreement_pct` metrics drove a similar "Invoicing signal agreement" box on both the Live and Resolved cards — both boxes and their underlying metrics were removed from the tab (August 2026) per direct request; the `PO_FINISHED_WITH_BALANCE` DQ check itself is unaffected and still uses this `GREATEST()` logic.

**Known dummy-data limitation:** `scripts/generate_po_dummy_data.py` sets `invoiced = arr_amount` exactly (no divergence modeled), so `PO_FINISHED_WITH_BALANCE` shows 100% failing against dummy data — this is expected given the generator doesn't model the real arr_amount/invoiced ambiguity, not a bug in the check. The check only becomes meaningful once run against real Parliament data.

**Five more checks added (July 2026) from direct Excel exploration of real PO lines**, distinct from the "further checks" round above — this batch came from the user manually filtering the raw extract in Excel and finding a concrete example (a Finished line, delivered in 2015, fully received, `arr_amount`/`arr_val` = 0, `invoiced` = 32.48 against an amount of 37.5) that the existing header-level `PO_FINISHED_WITH_BALANCE` check could wash out inside its PO-level 5%-of-total aggregate if the rest of that PO reconciled normally. Two of the five (`PO_LINE_NEVER_MATCHED`, which isolated that exact shape at line level, and `PO_LINE_MATCH_EXCEEDS_RECEIPT`) were later removed per direct request (August 2026) — see the removal note above. `PO_LINE_MATCH_EXCEEDS_RECEIPT`'s underlying discrepancy is still worth noting even though the check itself is gone: the user's own example had `vow_val = 5` computed as `amount / unit_price` (37.5 / 7.5), which contradicts the SQL extract's comment describing `vow_val`/`arr_val` as "value in order currency" rather than quantity — logged as an open question for Parliament (`QUESTIONS_FOR_PARLIAMENT.md` #5).

**`PO_LINE_AMENDED_VALUE_MISMATCH` was rebuilt after its first version proved tautological.** The original idea, taken directly from the pasted test spec, was `amend_no > 0 AND amount <> com_amount` — reasoning that an amendment changing the committed value is itself worth surfacing. Verified against the 340 amended dummy lines before shipping it: **zero** had a gap of 0 (minimum divergence £4.07, since the generator — realistically — always changes the amount on an amendment), meaning this check would read ~100% failing on any real, working amendment process. It doesn't identify a defect; it just restates the population filter. Flipped to its logical inverse: `amend_no > 0 AND amount == com_amount` — an amendment was recorded but the committed value never actually moved, a genuine no-op anomaly. Shows 0% on dummy data (the generator never produces a no-op amendment) — confirmed as a generator gap, not a logic bug, via a forced synthetic case (`amount == com_amount` correctly flags True).

**`PO_LINE_STALE_UNRESOLVED` (30-day, single-tier) was replaced with a three-tier aging check, then consolidated back to one (August 2026).** First pass: the user judged the original 30-day check told too little of the story — a line 30 days past delivery can easily still be a normal in-flight receipt awaiting invoice, not a defect — so it was split into three age tiers (`_3TO6M`/`_6TO12M`/`_OVER12M`) over a shared "unmatched open receipt" base population (`status NOT IN ('F','C','T')`, `vow_amount > 0`, `GREATEST(arr_amount, invoiced) = 0` — not `invoiced` alone, per the same field-ambiguity reasoning as `PO_FINISHED_WITH_BALANCE`, see `QUESTIONS_FOR_PARLIAMENT.md` #5). Second pass, directly afterward: the user asked to collapse the three tiers back into a single check at a 3-month (90-day) threshold. The single check is `PO_LINE_UNINVOICED_RECEIPT_OVER3M` (Medium severity — a judgment call on my part since the tiers' own Low/Medium/High mapping no longer applies to one check; flagged for the user to override if they want a different severity). The shared population logic still lives in `_po_unmatched_receipt_population()` in `data_engine.py`; the age filter itself was simplified from a parametrized two-bound closure (`_po_unmatched_receipt_age_tier(min_days, max_days=None)`) down to a single-bound one (`_po_unmatched_receipt_over_days(min_days)`), since a factory built for three tiers was unneeded abstraction once there's only one. The `days_since_delivery` evidence column (computed in `get_failing_records()`, not an early return) is unchanged.

**The check is entirely absent from `dq_results` on dummy data** — the shared base population itself is empty (0 rows). Traced directly: of the 195 dummy lines that are genuinely received (`vow_amount > 0`) and still open, **all 195** already carry a non-zero `arr_amount`/`invoiced` (min £2.34) — `generate_po_dummy_data.py` sets `invoiced = arr_amount` exactly and never leaves both at zero once a line is received, the same known generator gap already documented for `PO_FINISHED_WITH_BALANCE`. Since `total == 0`, `run_dq_analysis` skips this check from `dq_results` entirely (same as any check with zero population) — it won't appear on the PO tab's scorecard/grid at all against dummy data, which is expected engine behaviour, not a bug. Verified the logic itself is correct via a forced synthetic case (rows aged 60/91/400 days correctly evaluated to not-flagged/flagged/flagged, and a blank `deliv_date` correctly excluded).

**A calculation-integrity check was added (August 2026), completing a test the user had asked for earlier that was missed the first time round.** `PO_LINE_VOW_CALC_MISMATCH` tests whether `vow_amount` equals `vow_val` times `unit_price` — a companion check, `PO_LINE_ARR_CALC_MISMATCH` (testing `arr_amount` vs `arr_val * unit_price`), was built alongside it but later removed per direct request (August 2026). A third variant (`invoiced <> value_1 * unit_price`) cannot be built at all, since `value_1` is not a column extracted in `po_detail_HOC_run.sql`. `PO_LINE_VOW_CALC_MISMATCH` (now scoped to open POs only, see above) shows heavy failing on dummy data — confirmed via a forced synthetic case that the logic itself is correct, and confirmed the cause is `generate_po_dummy_data.py` building `vow_val` from an exchange rate (`vow_amount * exch`), not from `vow_amount / unit_price` — a generator artifact, not a bug. This check is actually the most direct way to settle the open `vow_val`/`arr_val` quantity-vs-value question logged in `QUESTIONS_FOR_PARLIAMENT.md` #5: if `vow_amount = vow_val * unit_price` holds on real data, that confirms `vow_val` is a received quantity (consistent with the user's own real example, 5 × 7.5 = 37.5), not "value in order currency" as the SQL extract's column comment states.

Not yet implemented: cross-domain checks (PO → Suppliers via `apar_id`, PO → GL via `account`/dimension values) and a `T`-proportion process-adherence signal (that one doesn't fit the per-record DQ model and lives in the tab's own Resolved-book stats instead, not as a formal check).

### PO detail (`apodetail`) status
`apodetail.status` and `apodetail.rev_status` are extracted per line. `_compute_metrics` in `po.py` keeps the line-level status (renamed `line_status` during the header merge) alongside the header status rather than discarding it, and surfaces a line-count-by-status distribution plus a header/line mismatch rate in the "Header vs Line-Level Status" card. `rev_status` remains unpopulated in dummy data and unconfirmed on real data — not built on yet.

### PO Lifecycle narrative (`po.py`)
The tab tells a two-act story built on the confirmed status meanings, deliberately avoiding a literal flow/Sankey diagram — the data is a status **snapshot**, not a tracked per-PO transition log, so asserting a specific sequence (e.g. `N`→`A`→`O`) would overclaim precision the data can't support.
- **"Currently Live"** — `O` + `N` + `A` (the open book): active count/value/uninvoiced balance, oldest active PO, and a stuck-`N` count/age flag.
- **"How POs Get Resolved"** — `F` + `C` + `T` mix as a donut, plus three headline stats: released/unspent budget (sum of open commitment on `C`-status POs), clean-completion rate (`F` share of resolved POs), and error rate (`T` share of resolved POs).

### Contract Spend Coverage (volumetrics-only, added August 2026, per direct request)
A new card, "Untagged Spend for Contracted Suppliers" (`_render_contract_leakage()` in `dashboard/tabs/po.py`), placed after Supplier Concentration. Volumetrics only, no DQ scoring — confirmed directly with the user, since untagged spend for a contracted supplier is a judgement call (a supplier can legitimately have both contracted and ad-hoc spend), not a clear-cut pass/fail.

**The scenario it surfaces:** a supplier has some PO line spend tagged to an Atamis contract via `contract_id` (already reconciled elsewhere — see `ATAMIS_CONTRACT_REF_NOT_IN_PO`/`PO_HDR_LINE_CONTRACT_MISMATCH`), but *other* PO line spend for that same supplier with no `contract_id` at all. Since the supplier is known to have an active contract relationship, that untagged spend is worth a second look — it may well belong to the same contract and simply wasn't recorded against it.

**Assessed at PO line level** (`apodetail`'s own `contract_id`), confirmed directly with the user over the alternative of header-level assessment — this is deliberately the line's *own* field, not the header's: `_compute_metrics()`'s existing `dtl`/`hdr_slim` merge already produces both under different names post-merge (`contract_id_x` = line's own, `contract_id_y` = header's, since both tables carry a same-named column — confirmed by direct inspection before writing this, since a naive assumption here would have silently used the wrong one). Per-supplier (`apar_id`), each line's `amount` is bucketed into `tagged_spend` (line has a populated `contract_id_x`) or `untagged_spend` (blank) and summed; only suppliers with **both** `tagged_spend > 0` and `untagged_spend > 0` are shown — a supplier that's fully tagged or has no contract relationship at all isn't a signal here.

**Bug found on real data: Contract Award Value showed £0 for every row (fixed same day).** The user reported this immediately after testing against real Parliament data, despite the underlying contracts genuinely having an award value. Root cause: `contract_id` is not in the engine's global string-cleanup list (only `contract_ref`/`u4_contract_id` are — see `load_data()`'s `string_cols`), so `apodetail.contract_id` keeps any raw formatting (e.g. trailing whitespace) exactly as extracted, while `atamis_contracts.contract_ref` *is* cleaned. Joining an uncleaned `"C100 "` against a cleaned `"C100"` silently matches nothing, and `.sum()` over an all-NaN group returns `0`, not `NaN` — so a total join failure looked identical to "no award value recorded" rather than an obvious error. Fixed by stripping `contract_id` on both sides explicitly before the join (mirroring the exact normalisation `_atamis_contract_ref_not_in_po()` in `atamis_rules.py` already uses for the same PO↔Atamis join elsewhere). Verified via a forced synthetic case with a trailing space on the PO side only — Award Value now resolves correctly.

**Multi-contract suppliers — resolved by splitting into two frames (`contract_leakage_summary` / `contract_leakage_detail`), per direct request after the user asked how this should be presented.** The first version concatenated a supplier's contract refs into one string and summed their award values together — ambiguous and potentially misleading when a supplier has more than one, unrelated contract. Now:
- `contract_leakage_summary` — one row per supplier (tagged/untagged £, untagged %) — drives the card's headline stats and top-10 preview.
- `contract_leakage_detail` — **one row per (supplier, contract) pair** — each contract's own Award Value and tagged spend shown against *that* contract specifically, with the supplier's total untagged spend repeated on every one of their rows (clearly labelled as a supplier-level figure, not attributed to any single contract) — drives the modal.

**Modal added, replacing the top-25 cap (per direct request — "needs to be a modal which shows everything").** The card itself only ever previews the top 10 suppliers by untagged £; a "View all suppliers & contracts" button (`btn-po-leakage-view-all`) opens the same `modal-overlay`/`modal-title`/`modal-content` shell used by every other drill-down in the app, via `allow_duplicate=True` (`handle_po_leakage_view_all` in `app.py`, same pattern as `handle_atamis_org_reliability_click`). The modal shows the full `contract_leakage_detail` frame — every row, not truncated — in a `dash_table.DataTable` with native sort/filter/pagination, so "everything" is actually reachable rather than silently cut off. `app.py` recomputes `_po_compute_metrics(frames)` fresh on each click rather than threading the metrics dict through Dash state.

**Known dummy-data limitation:** `generate_po_dummy_data.py` and `generate_atamis_dummy_data.py` were built independently with disjoint `contract_id`/`contract_ref` pools (same root cause as the PO↔Atamis cross-domain ID mismatch already documented elsewhere) — so on dummy data every row's Contract Award Value still shows as £0/None, even after the whitespace fix, since the underlying values simply don't overlap between the two generators. The tagged/untagged split itself is computed correctly regardless (verified via forced synthetic cases with matching and non-matching contract refs). Real Parliament data pulls PO and Atamis from the same live systems, so this should not occur there — confirmed fixed once tested against real data.

**Tab-scoped mode caveat, consistent with PO's existing documented gap:** `python run_dashboard.py po` doesn't load `atamis_contracts`, so Contract Award Value will always show as unavailable when run standalone — the tagged/untagged £ split itself is unaffected since it only needs PO's own data. Not fixed, per the same reasoning as PO's other pre-existing cross-domain tab-scoped gaps (a minority concern, real dashboard mode is unaffected).

---

## Atamis / Unit4-via-Atamis Domain — Implementation Details

Atamis is Parliament's procurement/contracts system, extracted as four files (added August 2026), plus two further files added later the same month once the user supplied them. Two of the original four are Atamis's own data (contracts, suppliers); the other two are Unit4/Agresso views of the same contract spend, pulled in for reconciliation against the Atamis side and against each other.

| File on Parliament laptop | Source system | Frame key | Scope |
|---|---|---|---|
| `contracts_report.csv` | Atamis | `atamis_contracts` | 30 |
| `contract_total_commitments.csv` | Unit4 (Agresso view #1) | `unit4_commitments` | 31 |
| `contracts_spend_details.csv` | Unit4 (Agresso view #2) | `unit4_spend` | 32 |
| `supplier_data_report.csv` | Atamis | `atamis_suppliers` | 33 |
| `unit4_open_contracts.csv` | Unit4 (HAIS master of open contracts) | `unit4_open_contracts` | — reference table only, no scope/checks of its own |
| `hol_unit4_spend.csv` | Unit4 (HAIS, HOL only) | `hol_unit4_spend` | — reference table only, no scope/checks of its own |

All six live in `data/atamis/` on both laptops (in `SUBDIR['atamis']` in `data_engine.py`, keyed by their real filenames, not by table name). The last two are pure reference/lookup tables consumed by other checks' population logic — no DQ checks are defined directly on them (not requested), and they get no `house` column of their own from `_derive_atamis_houses()`.

### unit4_open_contracts.csv — restricting Commitments/Spend checks to currently-open contracts
This is a master list of currently open Unit4 contracts (from HAIS) — a rich file (contract manager, dates, current/award value, supplier, etc.) but critically **it has no separate status column**: a contract's own existence as a row in this file is what "open" means. A contract not in this file is closed/historical.

Per direct request, once this file became available, the Unit4 Commitments/Spend reconciliation checks were changed to stop treating a *closed* contract's records as a data quality issue — a closed contract naturally has no reason to still reconcile cleanly against Atamis, so flagging it was noise. `_ATAMIS_OPEN_ONLY_CHECKS` in `data_engine.py` lists the affected checks: every `UNIT4_COMMIT_*`/`UNIT4_SPEND_*` check, plus `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS` (the Atamis-side check asking the same "does this trace to a real Unit4 record" question in the other direction). `_atamis_filter_open_only(h_df, table, frames)` is applied as a post-filter after each check's normal population is computed — for `atamis_contracts` it filters on `contract_ref`, for every other table on `u4_contract_id` — against the set built by `_atamis_open_contract_refs(frames)`. **If `unit4_open_contracts.csv` isn't loaded at all, the filter no-ops** (returns the population unfiltered) rather than excluding everything — deliberately safe against the file being absent (e.g. older data, or a tab-scoped load that hasn't picked it up).

Both `_atamis_filter_open_only` and `_atamis_open_contract_refs` are hashed into `_engine_sig()` alongside `_derive_atamis_houses`/`_build_unit4_contract_refs` — same reasoning as before: they're called *from* `run_dq_analysis` but are separate function bodies, so an edit to just their logic wouldn't otherwise bust the per-check cache.

### hol_unit4_spend.csv — a materiality gate on HOL's GL Contract Number signal
HOL has no Commitments extract of its own (see `unit4_contract_refs` below) — its only prior signal was a bare Contract Number code from the GL dimension value list, with no financial data attached. `hol_unit4_spend.csv` (HOL's own contract-spend report, sent to Atamis from HAIS) is just two columns — `Contract Number` / `Amount`, renamed to `u4_contract_id` / `amount` for consistency with every other Unit4-side table — but it's HOL's only source of real financial activity against a contract reference.

Per direct request: a HOL GL Contract Number dimension code should only count as a genuine Unit4-side signal if there's actual recorded spend against it — a code with no spend (or that's simply absent from `hol_unit4_spend.csv` entirely) is presumed dormant/unused rather than a real link. This is enforced once, at the source: `_build_unit4_contract_refs()` in `data_engine.py` sums `hol_unit4_spend` by `u4_contract_id` and drops any HOL GL-dimension row whose total spend isn't `> 0`, **before** that row ever enters `unit4_contract_refs` — so every consumer of that shared frame (`UNIT4_COMMIT_NOT_IN_CONTRACTS`, `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS`, and the Organisation Field Reliability card, which reads the same frame) automatically inherits the gated signal without needing to duplicate the logic. If `hol_unit4_spend` isn't loaded at all, the gate is skipped entirely (every HOL GL reference counts, matching the pre-existing behaviour) rather than silently excluding everything.

Verified via a forced synthetic case: three HOL GL dimension codes (one with real spend, one entirely absent from the spend file, one present but with `Amount = 0`) — confirmed only the one with genuine positive spend survives into `unit4_contract_refs`. Also verified the open-only filter end-to-end through `run_dq_analysis`: a synthetic overspent-but-closed commitment correctly drops out of `UNIT4_COMMIT_OVERSPEND`'s population entirely (rather than being counted as a false failure), and an Atamis contract with no commitment match is only flagged by `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS` if it's itself open.

### Not split by house — the one exception to the HOC/HOL convention
Every other domain in this codebase is split into `*_HOC.csv` / `*_HOL.csv` extracts. These four are not — each is a single combined file spanning both houses, exactly as Parliament exports them. `data_engine.py` loads them via a separate `single_files` loop (not `split_files`), and house is **derived after loading** by `_derive_atamis_houses()`, not read from the filename or a `client` column:
- `atamis_contracts` carries its own `Organisation` field (`HOC`/`HOL`/`Joint`). `HOC`/`HOL` map directly. **Every other contract** (labelled `Joint`, blank, or any unexpected value) is **resolved further** (August 2026, per direct request) via the confirmed Contract Reference == Contract Id join, **not** a name match — a name-match version (matching the contract's `Supplier` field against `asuheader.apar_name`) was built first and explicitly rejected as not robust, since real supplier names commonly differ in formatting between Atamis and Unit4 (e.g. `"LTD"` vs `"LIMITED"`) and wouldn't reliably resolve. The confirmed approach instead: look up the contract's `Contract Reference` in `unit4_commitments.u4_contract_id` (computed first in `_derive_atamis_houses`, before `atamis_contracts`, since this depends on it) and adopt *that* commitment's already-resolved house. Reasoning, per the user directly: a commitment always pays one specific supplier, and that supplier belongs to exactly one house, so even though Atamis's own Organisation field says `Joint` (or is simply wrong/blank), the underlying spend has a real house once traced through to who's actually being paid. **This was originally scoped to `house == 'Joint'` only** — found directly by the user on real data (a contract with a confirmed-resolvable Commitments/Supplier chain was still showing `Unknown`) that a contract with a blank/invalid Organisation value skipped the lookup entirely, even though the identical resolution would have worked. Widened to `~house.isin(['HOC', 'HOL'])` — i.e. every contract not already cleanly resolved — so the same lookup now applies regardless of *why* the Organisation-based resolution didn't land cleanly. A contract is tagged `'Unknown'` only if no matching commitment record exists at all, or that commitment's own supplier doesn't resolve either — same meaning as every other unresolvable reference in this domain, not a gap to guess at. **Net effect: `'Joint'` never appears as a resolved `house` value** — every Atamis-DQ-scorecard house bucket is `HOC`, `HOL`, or `Unknown` only. The raw `Organisation` field itself is untouched by this and still drives the tab's own "Contracts by Organisation" chart (`dashboard/tabs/atamis.py` groups on the raw field, not the resolved `house`, precisely so that genuine three-way split isn't lost) — that's a deliberately separate concept from the resolved house used for DQ checks. Against dummy data, most unresolved contracts (8 of 11 `Joint` ones) have no matching commitment record at all and so resolve to `Unknown` — a dummy-data coverage gap (only ~35% of contracts get a commitment link regardless of house), not a logic bug; real-data behaviour depends on how many contracts have Unit4 commitment activity. `scripts/diagnose_atamis_house.py` prints the full resolution chain (organisation, matched commitment, that commitment's own supplier/house) for every contract still `Unknown`, to distinguish "no matching commitment at all" from "matched, but that commitment's own supplier doesn't resolve either" from a formatting mismatch.
- `atamis_suppliers`, `unit4_commitments`, and `unit4_spend` have no house field at all. House is derived by matching their supplier identifier against `asuheader.apar_id` (checking HOC first, then HOL): `Creditor Ref` for suppliers, `Supplier ID` for commitments. `unit4_spend` has no supplier identifier of its own, so it inherits its house transitively from its matched `unit4_commitments` row via `u4_contract_id`.
- A row whose identifier matches neither house is tagged `'Unknown'` — that mismatch is itself the condition several DQ checks test for (`ATAMIS_SUPPLIER_NOT_IN_UNIT4`, `UNIT4_COMMIT_SUPPLIER_ORPHAN`, `UNIT4_SPEND_CONTRACT_ORPHAN`), not a gap to paper over with a guessed default.
- House derivation always recomputes fresh on every `load_data()` call (not persisted through the per-table pickle cache), since it depends on `asuheader` and `unit4_commitments`, which may change independently of the Atamis files' own cache freshness. Cheap — a few thousand rows.
- **Blank-key merge in the Joint-resolution lookup itself (fixed, same session as the widening above).** The lookup in `_derive_atamis_houses()` merges unresolved contracts against `unit4_commitments` on `contract_ref`/`u4_contract_id` — same blank-matches-blank pandas merge hazard already found and fixed in `ATAMIS_CONTRACT_VALUE_MISMATCH` (see "Blank-key merges" below), here in the code that decides house itself rather than in one check's logic. Without the fix, a contract with a blank `contract_ref` could spuriously match a commitment that also has a blank/missing `u4_contract_id` and adopt *that* commitment's house, instead of correctly staying `Unknown` for lack of anything to look up. Fixed by baselining every unresolved row to `'Unknown'` first, then only attempting the lookup for rows with a non-blank `contract_ref`, against a `commit_house` table that itself excludes blank `u4_contract_id` rows. (An earlier draft of this fix simply excluded blank-ref rows from the lookup without the baseline step — that left them at whatever `house` already held, which is `'Joint'` for an Organisation of `'Joint'`, not `'Unknown'` — caught by a synthetic test before shipping.) Verified via synthetic cases: blank-ref + blank-commitment-id no longer spuriously resolves; a genuine contract_ref-to-commitment match still resolves correctly to that commitment's own house.

**Engine consequence:** `run_dq_analysis()`'s per-check house loop iterates `ATAMIS_HOUSES = ['HOC', 'HOL', 'Joint', 'Unknown']` instead of the standard `CLIENTS = ['HOC', 'HOL']`, but **only for tables in `ATAMIS_TABLES`** (`for house in (ATAMIS_HOUSES if table in ATAMIS_TABLES else CLIENTS)`). Every other domain's table never has `house == 'Joint'` or `'Unknown'`, so this extension is a no-op for them — total population is 0 for those two extra iterations, and the loop's own `if total == 0: continue` skips them with no cached file ever written for that combination.

**Existence-check population — a deliberate exception to per-house partitioning.** `ATAMIS_SUPPLIER_NOT_IN_UNIT4`, `UNIT4_COMMIT_SUPPLIER_ORPHAN`, and `UNIT4_SPEND_CONTRACT_ORPHAN` all test "this row's own derived house is `Unknown`". Naively partitioning by house would produce a trivial 0%-failing row under `HOC`/`HOL`/`Joint` (an unresolved row can never appear in a resolved house's population) alongside the one real 100%-failing row under `Unknown` — noisy and not a genuine rate. `_atamis_existence_population()` in `data_engine.py` fixes this: for these three check IDs, every house iteration *except* `'Unknown'` returns an empty population (skipped entirely), and the `'Unknown'` iteration's population is the **full non-blank identifier population** (not house-filtered), so the check's failing/total ratio is a real percentage of the whole population, reported as a single `dq_results` row tagged `house='Unknown'`. `ATAMIS_CONTRACT_REF_NOT_IN_PO` does not use this pattern — `HOC` and `Joint` are both genuine, meaningful populations for that check (PO is HoC-only, so `HOL` naturally yields zero and is skipped by the ordinary per-house filter).

**Table-wide population — introduced then reverted (August 2026).** House for `unit4_commitments`/`unit4_spend` is derived entirely from an unrelated field (Supplier ID — see "Not split by house" above), so a `'All'` pseudo-house and a separate "Table-Wide Checks" section were briefly added for 7 checks whose subject has nothing to do with house (date validity, duplicate Contract Id, the Commitments-vs-Spend reconciliation, etc.) — see git history (`_ATAMIS_TABLEWIDE_CHECKS`, `_atamis_tablewide_population()`) if this reasoning is ever revisited. Once the Joint-resolution fix above was widened to cover every unresolved contract (not just ones literally labelled `Joint`), essentially every real row resolves cleanly to `HOC` or `HOL`, so the separate section was no longer earning its complexity — removed per direct request, and all 7 checks now report through the normal per-house scorecard/grid like every other check in this domain. The one real fix that came out of the table-wide detour is kept: `UNIT4_COMMIT_NOT_IN_CONTRACTS` (and, by the same reasoning, `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS`) still excludes rows with a blank `u4_contract_id`/`contract_ref` from the population — a blank id has nothing to compare against and was being wrongly counted as an orphan rather than excluded as incomplete — now applied per-house via an ordinary `elif check_id in (...)` branch in `run_dq_analysis()`/`get_failing_records()` instead of the removed table-wide helper. `ATAMIS_HOUSES` is back to `['HOC', 'HOL', 'Joint', 'Unknown']` and `HOUSE_HEX['All']` was removed.

### Column renaming
The raw Atamis/Unit4 export headers (e.g. `"Contract Reference"`, `"Supplier ID"`, `"Amount (C)"`) are renamed to clean snake_case (`contract_ref`, `supplier_id`, `amount_c`) via the `_ATAMIS_RENAME` dict in `data_engine.py`, applied once at load time — unlike every other domain, whose CSVs already arrive with clean names baked in by their SQL extract's own column aliases. `Total Award Value` / `Current Value` arrive as `"GBP45,000.00"` and have their `GBP` prefix stripped before the standard comma-strip numeric conversion.

**`contracts_spend_details.csv`'s first row is a grand-total summary** (blank `Contract`, totals across every contract) — filtered out at load time in the `single_files` loop (`df[df['u4_contract_id'].notna() & ...]`), not treated as a real per-contract record.

### The join keys
- **`contracts_report.Contract Reference`** (Atamis, e.g. `FWK1128-MEPFS1037`) joins directly to **`po_detail_HOC.contract_id`** — confirmed by Parliament. HOL contracts have no PO to match against (PO is HoC-only), so `ATAMIS_CONTRACT_REF_NOT_IN_PO` is scoped to resolved `house == 'HOC'` only (`'Joint'` never appears as a resolved house — see "Not split by house" above).
- **`contracts_report.Contract Reference`** also joins directly to **`contract_total_commitments.Contract Id`** — confirmed directly by the user. (Earlier in this build these were assumed to be two unrelated identifier schemes, since the two sample values looked structurally different — `FWK1128-MEPFS1037` vs `ARC1002` — but they are in fact the same join key across both systems. `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS`, `UNIT4_COMMIT_NOT_IN_CONTRACTS`, and `ATAMIS_CONTRACT_VALUE_MISMATCH` implement this join both directions, plus a value-agreement check between Atamis's `Total Award Value` and the Commitments view's `Contract Award Amount`.)
- **`contract_total_commitments.Supplier ID`** (numeric, e.g. `8705187`) joins directly to **`asuheader.apar_id`** — this is how house is derived for commitments (and transitively for spend).
- **`supplier_data_report.Creditor Ref`** — **not** `Supplier: ID` (a Salesforce record identifier) — is the join key to `asuheader.apar_id`. Using `Supplier: ID` here would be wrong; this was flagged explicitly by the user and is the reason `ATAMIS_SUPPLIER_NO_CREDITOR_REF`/`ATAMIS_SUPPLIER_NOT_IN_UNIT4` key off `creditor_ref`, never `supplier_salesforce_id`.
- **HOL has no equivalent Commitments extract worth using** (confirmed by the user directly, August 2026) — `contract_total_commitments.csv` resolves almost exclusively to HOC in real data (see the earlier finding above: 4,143 of 4,148). HOL masters its contract reference completely differently: it lives in **`gl_dimension_values_HOL.csv`** (`agldimvalue`), specifically the row where **`dim_position == '5'`** and **`dim_description == 'Contract Number'`** — `dim_value` on that row *is* the contract reference, joining directly to `atamis_contracts.contract_ref` the same way `unit4_commitments.u4_contract_id` does for HOC. This applies to **both directions** of the Contract ↔ Commitment reconciliation (`ATAMIS_CONTRACT_NOT_IN_COMMITMENTS` and `UNIT4_COMMIT_NOT_IN_CONTRACTS`), via the shared `unit4_contract_refs` frame — see `_build_unit4_contract_refs()` in `data_engine.py` below.

### unit4_contract_refs — a shared frame for both directions of the Contract ↔ Commitment join
Two checks need "what Unit4-side contract references genuinely exist, across both houses' completely different sources" — `UNIT4_COMMIT_NOT_IN_CONTRACTS` (does this Unit4 reference trace to a real Atamis contract?) and `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS` (does this Atamis contract trace to a real Unit4 reference?). Rather than teaching every other Commitments check (`REMAINING_MISMATCH`, `DATE_INVALID`, `DUP_ID`, `OVERSPEND`, `SUPPLIER_ORPHAN`) about a second source it doesn't have data for, `_build_unit4_contract_refs(frames)` in `data_engine.py` builds one dedicated frame, `unit4_contract_refs`, that both checks share:
- A full copy of `unit4_commitments` (same columns — so `UNIT4_COMMIT_NOT_IN_CONTRACTS`'s existing lambda and modal enrichment work unchanged for HOC, with real `contract_title`/`supplier_name`/etc.), tagged `_source = 'unit4_commitments'`.
- Plus synthetic HOL rows appended from `agldimvalue` (`dim_position == '5'`, `dim_description == 'Contract Number'`, `dim_value` → `u4_contract_id`), with every other commitment-specific column left blank (HOL has no equivalent rich data) and tagged `_source = 'gl_dimension_values'` — **gated by real spend** (see "hol_unit4_spend.csv — a materiality gate" above): a HOL GL dimension code with no recorded spend in `hol_unit4_spend.csv` never makes it into this frame at all.

`UNIT4_COMMIT_NOT_IN_CONTRACTS`'s own `table` field points at `unit4_contract_refs` (its population is this frame, house-filtered as normal). `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS` keeps `atamis_contracts` as its own table/population (unchanged — every Atamis contract, both houses) but its `joined_table` and lambda (`_atamis_contract_not_in_commitments`) now check membership against `unit4_contract_refs['u4_contract_id']` instead of `unit4_commitments['u4_contract_id']` directly — so a HOL contract is correctly tested against HOL's real source (the GL dimension value) rather than against a Commitments extract that was never going to contain it. Every other check on `unit4_commitments` is untouched by any of this.

`_build_unit4_contract_refs` is called from `load_data()` right after `_derive_atamis_houses()` and, like it, is hashed into `_engine_sig()` so a future edit to this logic correctly busts the per-check cache for both checks (same reasoning as the house-derivation cache gap found earlier); the per-check cache's `rel_fps` tracking also covers `unit4_contract_refs` appearing as either a check's own `table` or its `joined_table`. `python run_dashboard.py atamis` (tab-scoped mode) now also loads `gl_dimension_values` for this reason. The modal evidence for `UNIT4_COMMIT_NOT_IN_CONTRACTS` shows `house` and `UNIT4_COMMITMENTS.source` so it's visible at a glance which of the two source systems a flagged row came from, rather than implying HOL has the same rich commitment data HOC does.

**Known dummy-data limitation:** dummy data's HOL `dim_position == '5'` attribute (`LCTPT`) is labelled `'Counterpart'`, not `'Contract Number'` — a pre-existing invented label from before this real-data fact was known. `_build_unit4_contract_refs`'s HOL population is therefore empty on dummy data (0 rows, filtered out entirely), so neither check picks up any HOL-sourced GL dimension matches locally — confirmed as a generator gap, not a logic bug, via forced synthetic cases for both checks (HOC- and HOL-sourced rows resolving and flagging correctly in both directions). Not fixed in the generator, since doing so would mean either repurposing the existing `LCTPT`/`Counterpart` attribute (removing dummy Counterpart coverage) or fabricating a second unrelated attribute at the same `dim_position` that no real client would actually have.

### DQ checks (24 total, `dashboard/core/rules/atamis_rules.py`)
**Naming convention: the check ID prefix reflects which system the row itself belongs to, not which table it's compared against.** Checks on `contracts_report`/`supplier_data_report` (genuinely Atamis's own data) are prefixed `ATAMIS_CONTRACT_*`/`ATAMIS_SUPPLIER_*`. Checks on `contract_total_commitments`/`contracts_spend_details` are prefixed `UNIT4_COMMIT_*`/`UNIT4_SPEND_*` — **not** `ATAMIS_COMMIT_*`/`ATAMIS_SPEND_*` as originally built. Renamed August 2026 per direct request after the original naming was found misleading in the modal (it implied this data came from Atamis, when both of these files are Unit4/Agresso views). The internal frame keys were renamed to match (`atamis_commitments` → `unit4_commitments`, `atamis_spend` → `unit4_spend`), so the modal's column-prefix labels for the generic (non-early-return) checks now correctly read `unit4_commitments.*`/`unit4_spend.*` instead of `atamis_commitments.*`/`atamis_spend.*`. `contracts_report`/`supplier_data_report`'s own frame keys (`atamis_contracts`/`atamis_suppliers`) are correctly named and unaffected.

Completeness/Validity/Uniqueness checks per table (contract reference/dates/organisation validity, commitment date and remaining-amount arithmetic, supplier Creditor Ref presence/uniqueness), plus the cross-system checks that are this domain's main value:
- `ATAMIS_SUPPLIER_NOT_IN_UNIT4` — Atamis supplier with no matching Unit4 supplier record. (The reverse-direction check, `UNIT4_SUPPLIER_NOT_IN_ATAMIS`, was removed per direct request — see "Removed checks" below.)
- `ATAMIS_CONTRACT_REF_NOT_IN_PO` — Atamis contract with no matching PO line.
- `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS` / `UNIT4_COMMIT_NOT_IN_CONTRACTS` — contract existence in each direction, via the confirmed Contract Reference / Contract Id join (see The join keys, above). The reverse direction (a Unit4 commitment with no Atamis contract at all) is more surprising, so it's High rather than Medium severity.
- `ATAMIS_CONTRACT_VALUE_MISMATCH` — for a matched contract, Atamis's own `Total Award Value` disagrees with the Commitments view's `Contract Award Amount` by more than 2% or £1 (whichever is larger). **VAT-variation exemption (added August 2026, per direct request):** a ~20% difference where one side is exactly the other × 1.2 (e.g. Unit4 `112,500` vs Atamis `135,000`) is one side recorded VAT-inclusive and the other VAT-exclusive — not a genuine data issue — and is excluded from the flag even though it exceeds the normal tolerance. Checked in both directions (either system could be the VAT-inclusive one), with a small rounding allowance (0.5% of the Atamis value or £1, whichever is larger).
- `ATAMIS_CONTRACT_DATE_MISMATCH` (added August 2026, direct request) — for a matched contract, Atamis's own `Start Date`/`End Date` disagree with the Commitments view's `Contract Date From`/`Contract Date To`. Same shape as `ATAMIS_CONTRACT_VALUE_MISMATCH` — same blank-`contract_ref` exclusion to avoid a spurious blank-matches-blank merge, unmatched contracts left unflagged (nothing to compare), each side's own blank date excluded from its half of the comparison so a genuinely missing date isn't misread as a mismatch (that's `ATAMIS_CONTRACT_NO_DATES`'s own concern). **HOC only** — HOL's contract reference comes from the GL dimension value (`unit4_contract_refs`, see above), which has no date fields of its own; its `period_from`/`period_to` describe when that dimension code was valid for GL postings, not the contract's actual start/end date, so it isn't a safe substitute and wasn't used. Modal evidence enriches with the matched commitment's own dates via an explicit named join (same pattern as `ATAMIS_CONTRACT_VALUE_MISMATCH`), so the disagreement is directly visible.
- `UNIT4_COMMIT_SUPPLIER_ORPHAN` / `UNIT4_SPEND_CONTRACT_ORPHAN` — Unit4-side records that don't resolve against the supplier master / the other Unit4 view.
- `UNIT4_COMMIT_VS_SPEND_MISMATCH` — the two Unit4 views' own `Posted` figures disagree by more than a materiality threshold on the same contract; Parliament flagged this as a known possible discrepancy area between the systems.
- `UNIT4_COMMIT_OVERSPEND` — a contract posted beyond its authorised `Contract Amount Limit`.
- `UNIT4_COMMIT_REMAINING_MISMATCH` — Remaining Amount is expected to equal Amount Limit minus Committed Amount. **Revised August 2026, per direct request:** "Committed Amount" here is the Spend Details view's own `Amount (C)` field (`contracts_spend_details.csv` / `unit4_spend.amount_c`), summed per contract, **not** the Commitments view's own `committed_amount` column — was originally `Amount Limit − Posted Amount`, both fields sourced from `unit4_commitments` itself. Now a genuine cross-table check (`_unit4_commit_remaining_mismatch(df, frames)` in `atamis_rules.py`, table `unit4_commitments` joined to `unit4_spend`); a commitment with no matching Spend Details record at all is left unflagged, same "nothing to compare against" convention as every other cross-system check in this domain. Applies uniformly across every house bucket the check appears under, including Unknown, since it's one shared function. **Known dummy-data limitation:** shows ~100% failing on dummy data since `generate_atamis_dummy_data.py` generates `unit4_commitments.remaining_amount`/`amount_limit` and `unit4_spend.amount_c` independently, so the exact reconciliation formula essentially never coincidentally holds — confirmed as a generator gap, not a logic bug, via a forced synthetic case (matching and mismatching contracts, plus one with no Spend Details match at all, all evaluated correctly).
- `UNIT4_COMMIT_VS_PO_MISMATCH` (added August 2026, direct request, after a back-and-forth to establish exactly what the user meant by "discrepancies in PO spend against contracts" — see below) — for a contract with PO lines tagged to it, the Commitments view's own `Posted Amount` disagrees materially with the sum of `apodetail.invoiced` across every PO line sharing that Contract Id. **Does not go via Atamis at all** — `unit4_commitments.u4_contract_id` and `apodetail.contract_id` are already the same identifier directly (the confirmed direct join `ATAMIS_CONTRACT_REF_NOT_IN_PO` also relies on), so Atamis's own contract master isn't needed for this specific comparison. Uses PO's `invoiced` field, not `amount` — "Posted" means an invoice has actually been processed through the ledger, which is what `invoiced` represents; `amount` is only the ordered/committed value (a different, not-yet-built comparison against Commitments' own `committed_amount`). `arr_amount` and `vow_amount` were both confirmed not relevant to this specific test. Unmatched contracts (no PO lines tagged at all) are left unflagged — nothing to compare against. Added to `_ATAMIS_OPEN_ONLY_CHECKS` alongside every other `UNIT4_COMMIT_*` check. Verified via a forced synthetic case (three contracts: matching, mismatching, and no PO match at all) — correctly flags only the mismatching one. Shows 0 failures on dummy data since PO's and Atamis's dummy generators use disjoint contract reference pools (same known cross-domain ID mismatch documented elsewhere) — no PO invoiced total ever resolves for a dummy Commitments contract, so nothing has anything to compare against.

**This check followed a separate design conversation, distinct from "Untagged Spend for Contracted Suppliers" (see PO Domain section above).** The user initially asked for PO-vs-contract discrepancy analysis, which was first built as the PO tab's own untagged-spend card — then the user paused and asked "what do I actually want to test," pointing out that card never actually joined to Unit4 Commitments or Atamis at all, just looked at PO internally. Talked through in plain conversation (not a build-first-ask-later approach) to reach three explicit decisions: (1) the real test is PO's actual spend vs Commitments' own `Posted Amount`, not just "does PO have a contract tag at all"; (2) keep both analyses — the untagged-spend card answers a tagging-completeness question, this new check answers a value-reconciliation question, genuinely different concerns; (3) `invoiced` (not `amount`) is the right PO field for "Posted", since Posted implies an actual ledger posting, and `vow_amount`/`arr_amount` were confirmed not relevant.

### Modal drill-down
Most checks fall through to `get_failing_records()`'s generic tail (no early-return block needed — same convention as every other domain's simple checks), which prefixes columns with the lowercase table name (e.g. `atamis_contracts.contract_ref`) and still narrows correctly via `get_check_columns()`'s substring-based `base_cols` matching in `app.py`. Seven checks have explicit early-return blocks (same reasoning as PO's cross-domain checks — the generic referential-integrity auto-join's only common column between these tables is `house`, which would dedupe the joined side down to one arbitrary row per house and attach it to every failing row, or — for `UNIT4_COMMIT_VS_PO_MISMATCH` — no common column with `apodetail` at all, which has no `house` column): `ATAMIS_CONTRACT_REF_NOT_IN_PO`, `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS`, `UNIT4_COMMIT_NOT_IN_CONTRACTS`, `ATAMIS_CONTRACT_VALUE_MISMATCH`, `ATAMIS_CONTRACT_DATE_MISMATCH`, `UNIT4_COMMIT_VS_SPEND_MISMATCH`, and `UNIT4_COMMIT_VS_PO_MISMATCH` (the value/date-comparison checks each enrich with the matched record's own figure from the other table, so the two systems' disagreement is directly visible rather than just implied).

**`UNIT4_SUPPLIER_NOT_IN_ATAMIS` was removed (August 2026) per direct request** — the check, its `_unit4_supplier_not_in_atamis` lambda, `get_check_columns()` entry, and `get_failing_records()` early-return block were all deleted from `atamis_rules.py`/`data_engine.py`. `ATAMIS_SUPPLIER_NOT_IN_UNIT4` (the other direction — an Atamis supplier with no matching Unit4 record) is unaffected and still live.

**Blank-key merges — a bug class found in `ATAMIS_CONTRACT_VALUE_MISMATCH` (August 2026), fixed there and pre-emptively in `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS`.** Any check that joins on `contract_ref`/`u4_contract_id` without first excluding blanks on both sides can produce a spurious match: a contract with no reference at all can pair up with an unrelated commitment record that also has a blank/missing Contract Id (blank equals blank in a pandas merge), producing a fake value comparison against a completely unrelated amount. Caught directly by the user, who noticed a flagged row with a blank Contract Reference that nonetheless showed a joined award amount — impossible unless the join itself was matching on the blank. Fixed by excluding blank keys from both the left (population-level, mirroring `ATAMIS_CONTRACT_REF_NOT_IN_PO`'s existing pattern) and right (inside `commit`/`commit_link`, before the merge) sides in both `_atamis_contract_value_mismatch()` (`atamis_rules.py`) and its `get_failing_records()` early-return block. `UNIT4_COMMIT_NOT_IN_CONTRACTS` was already safe from this specific failure mode (its own blank-`u4_contract_id` exclusion — see "Table-wide population" above for where that now lives), and `unit4_spend`'s own blank `u4_contract_id` rows are filtered at load time (the grand-total row), so `UNIT4_COMMIT_VS_SPEND_MISMATCH` was never exposed to it either.

**A stale-cache gap this bug surfaced (August 2026), now fixed.** The two house-derivation fixes above (Joint resolved via commitments, then corrected again to use Contract Reference/Contract Id rather than a name match) each changed which Atamis rows land in which house — but neither edit touched `run_dq_analysis`'s own source, and `_derive_atamis_houses()` is called from `load_data()`, not from `run_dq_analysis`. Since `_engine_sig()` (the per-check cache's freshness signal) only ever hashed `run_dq_analysis`'s source, changes to house derivation silently never busted the cache — the DQ scorecard kept serving pre-fix summary counts indefinitely (e.g. `ATAMIS_CONTRACT_VALUE_MISMATCH` showing "35 flagged" under `Unknown` long after the fix that shrank that population to 8 rows), while `get_failing_records()` — which is never cached — correctly showed the small, current result on every click. That mismatch (a scorecard number with no matching drill-down rows) is what surfaced it. `_engine_sig()` now also hashes `_derive_atamis_houses()`'s source, so any future edit to house derivation correctly invalidates every Atamis per-check cache entry. Verified: cleared the cache, re-ran, and confirmed every one of the 43 `dq_results` rows for this domain now has a `get_failing_records()` row count that matches its `failing` figure exactly.

### Organisation Field Reliability (volumetrics-only, added August 2026, per direct request)
A new card in `_compute_metrics()`/`_render_org_reliability()` (`dashboard/tabs/atamis.py`), placed directly under the existing "Contracts by Organisation" pie. Purely informational — no RAG scoring, no `dq_results` row — the user explicitly asked for this "as volumetrics", not a DQ check.

**The gap it closes:** `_derive_atamis_houses()`'s Joint-resolution lookup only cross-checks the Supplier ID / Contract Number chain for contracts whose Organisation *doesn't already* cleanly map to HOC/HOL (`needs_resolution = ~house.isin(['HOC','HOL'])`) — by design, a contract Organisation already calls `HOC` or `HOL` is trusted outright and never gets that lookup. That means the resolved `house` column used by every DQ check can never surface cases the user found directly on real data: a contract labelled `HOL` whose matched commitment's own Supplier ID is actually a HOC supplier, or a contract labelled `HOC` that also matches HOL's GL Contract Number dimension. This card runs the same underlying lookup **on every contract with a reference, regardless of what Organisation already says**, and cross-tabs the result against the raw Organisation field.

**Verdict logic (`org_reliability_detail`):** for each contract, look up every distinct `house` value its `contract_ref` resolves to across `unit4_contract_refs` (which already carries both signals — a commitment's own supplier-derived house, and a flat `'HOL'` tag for a GL Contract Number match):
- No `contract_ref` at all → `No Reference`
- Has a reference, but it matches nothing in either source → `No Match`
- Matches something, resolves to exactly one house → that house (`HOC`, `HOL`, or `Unknown` if the matched commitment's own supplier doesn't resolve either)
- Matches more than one distinct house across the two sources → `Conflicting` — the two sources disagree with *each other*, independent of what Organisation claims

**Row totals reconcile exactly with the Contracts by Organisation totals above (fixed August 2026, found directly by the user).** An earlier version silently excluded contracts with a blank `contract_ref` from the table and only reported their count as a single overall footnote number — which meant a given Organisation's row total in this matrix (e.g. HOC 485) didn't match its total in the pie above (HOC 486), by however many of that house's contracts had no reference. Fixed by giving `No Reference` its own verdict column instead of dropping those rows, so `org_reliability_detail()` now covers every contract, and every Organisation's row total matches the pie exactly. The one remaining, deliberate exception: the pie above is explicitly scoped to the three confirmed Organisation categories (`mix[mix['house'].isin(_ORG_ORDER)]` in `_render_org_split`) and omits the blank/unrecognised-Organisation `'Unknown'` row entirely, whereas this table keeps it as its own row — documented in the card's own footnote rather than silently causing a second mismatch.

**Reading the table:** rows = raw Organisation (HOC/HOL/Joint/Unknown), columns = derived verdict. Green = Organisation agrees with the resolved verdict. **Amber = Organisation says one house but the data resolves to the other** — a genuine label/data disagreement on a contract that wasn't even ambiguous by Organisation's own account. **Red = Conflicting** — the two underlying sources disagree with each other. Three neutral shades, darkest to lightest: dark grey = `Unknown` (matched something, but that record's own supplier is unresolved), mid grey = `No Match` (had a reference, matched nothing), light grey = `No Reference` (nothing to even check). All cells are solidly filled (added per direct request — green/Unknown/No Match originally showed as plain coloured text rather than a filled box like amber/red already had).

**Known dummy-data limitation:** since dummy HOL's `dim_position == '5'` attribute is still labelled `'Counterpart'` (not `'Contract Number'` — see `unit4_contract_refs` above), no dummy contract_ref ever carries a `'HOL'` signal from the GL dimension side, so the `HOL` and `Conflicting` columns always read 0 on dummy data. The `HOC`-labelled-but-resolves-to-`HOC`, and `HOL`-labelled-but-resolves-to-`HOC` cells (the pure commitments-chain signal) do populate correctly on dummy data and were used to verify the logic.

**Cells are clickable, opening the same modal used for DQ drill-downs (added August 2026, per direct request).** The user wanted to trace individual conflicting/mismatched records, not just see the summary counts. The per-contract logic behind the crosstab was pulled out of `_compute_metrics()` into two module-level functions in `dashboard/tabs/atamis.py` so both the summary and the drill-down use identical matching logic:
- `org_reliability_detail(frames)` — the full per-contract detail frame (one row per contract, including reference-less ones), with enrichment columns `commitment_id`/`commitment_supplier_id`/`commitment_supplier_name`/`commitment_house` (from the matched `unit4_commitments` row, if any) and `gl_dim_match` (bool — whether the reference also matches HOL's GL Contract Number dimension). `_compute_metrics()` now just crosstabs this frame's `_org_clean`/`_derived` columns for the summary card.
- `get_org_reliability_records(frames, organisation, verdict)` — filters that detail frame to one matrix cell; called by app.py's modal callback.

Each non-zero matrix cell is rendered as an `html.Button` (styled transparent/borderless so it still looks like a plain cell) with a pattern-matching id `{'type': 'atamis-org-rel-cell', 'org': ..., 'verdict': ...}` — zero-value cells stay as plain, unclickable text since there's nothing to drill into. `app.py`'s `handle_atamis_org_reliability_click` callback targets the *same* `modal-overlay`/`modal-title`/`modal-content` components as the DQ drill-down (`handle_modal_logic`), via `allow_duplicate=True` — same pattern already used by `close_modal` to reset those same outputs. This isn't a DQ check (no severity/RAG/thresholds), so the modal content is deliberately simpler than the DQ inspector: just a `dash_table.DataTable` of the underlying contracts, styled to match (dark `#1e1528` header, same cell/border colours), with columns tracing exactly which source(s) resolved each contract and to what house — so a `Conflicting` cell's rows show both a populated `commitment_house` *and* `gl_dim_match = Yes` side by side, making the disagreement directly visible rather than just implied by the cell's label. Verified via a raw `_dash-update-component` POST simulating a pattern-matching Input click (not just a rendered-HTML check, since this is the first pattern-matching-Input callback added to this codebase) — confirmed HTTP 200, correct title text, and correct underlying rows for both an agreeing cell (Organisation=HOC → resolves to HOC) and a disagreeing one (Organisation=HOL → resolves to HOC).

### Tab volumetrics must use the same source as the DQ checks (found and fixed, August 2026)
The "Contract Overlap: Atamis ↔ Commitments" reconciliation bar in `_compute_metrics()` (`dashboard/tabs/atamis.py`) computed its own matched/unmatched counts independently of the DQ checks — and had not been updated when `unit4_contract_refs` was introduced, so it kept checking every contract (both houses) against `unit4_commitments` alone. Since `unit4_commitments` is HOC-only in practice, every HOL contract with a populated reference showed as "Atamis only" regardless of whether it genuinely matched HOL's real source (the GL dimension value) — caught by the user directly comparing the widget's "Atamis only: 79" against the DQ checks' own failing counts across HOC/HOL/Unknown, which summed to only 63. Fixed by pointing both directions of the calculation (`commit_ids` for the Atamis-only/matched split, and the reverse `commit_not_in_contracts`/`commit_total_all`) at `frames['unit4_contract_refs']` instead of `frames['unit4_commitments']`, with the same blank-`u4_contract_id` exclusion the DQ checks use. Verified: `contract_commit_unmatched` now equals `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS`'s failing sum across every house exactly (48 = 48 on dummy data), and `commit_not_in_contracts` equals `UNIT4_COMMIT_NOT_IN_CONTRACTS`'s failing sum exactly (41 = 41). The card's subtitle was also updated to name both sources rather than only the Commitments view. This is a standing risk worth remembering: any DQ check with custom population logic that also has a volumetrics widget summarizing "the same thing" needs both updated together, or they silently drift apart — as happened here.

### Tab (`dashboard/tabs/atamis.py`)
Dark navy + Parliament green design (distinct from PO's teal), following the same hero/section-card/DQ-scorecard structure as every other tab: hero banner, an Organisation split (HOC/HOL/Joint — the only Atamis dataset with a genuine three-way house split, `contracts_report`'s own raw field, deliberately NOT the resolved `house` column — see "Not split by house" above), a **Cross-System Reconciliation** section (the flagship view — two side-by-side three-segment overlap bars, one for Atamis-only/matched/Unit4-only suppliers and one for the confirmed Contract Reference ↔ Contract Id linkage, plus five stat cards for the remaining cross-system checks including the award-value agreement check), top-15 contracts by award value, contract lifecycle (active/expired/expiring-within-90-days by `End Date`), a contract financials summary comparing the two Unit4 views, then the DQ section.

**DQ section is split into two, not one (August 2026, per direct request):** `render_tab()` partitions `dq_results` into `resolved_dq` (`house` in `HOC`/`HOL`) and `unresolved_dq` (`house == 'Unknown'`) before rendering. `resolved_dq` gets the standard `render_dimension_scorecard()`/`render_dimension_grid()` under a "Data Quality Checks" heading — genuinely comparable per-house DQ, exactly like every other domain. `unresolved_dq` gets its own **"Unresolved Records"** section (`_render_unresolved_section()`), reusing the same two shared components but under an explanatory banner making clear `'Unknown'` is not a third house — it's every record whose Creditor Ref/Supplier ID/Contract Reference didn't resolve to a real Unit4 record in either house, or (for contracts) a Joint contract whose supplier name didn't match anything. Rationale: showing `Unknown` as a peer column alongside HOC/HOL in the same scorecard implied it was a comparable segment of the migration population with its own DQ score, which misrepresented what it actually is. The checks themselves are unchanged — same population, same logic — only how the results are grouped and framed changed. (A third "Table-Wide Checks" section existed briefly for the 7 house-unrelated Unit4 Commitments/Spend checks — removed per direct request once the Joint-resolution widening made table-wide fragmentation unnecessary; see "Table-wide population" above.)

**Four checks excluded from the Unresolved Records section specifically (added August 2026, per direct request):** `_UNRESOLVED_EXCLUDED_CHECKS` in `dashboard/tabs/atamis.py` filters `ATAMIS_CONTRACT_NO_SUPPLIER`, `ATAMIS_CONTRACT_NO_REF`, `ATAMIS_CONTRACT_NO_DATES`, and `ATAMIS_CONTRACT_ORG_INVALID` out of `unresolved_dq` only — they're still scored normally under `resolved_dq` (HOC/HOL), where they're meaningful. Reasoning: a blank Contract Reference or an invalid Organisation value is very often the *exact reason* a contract couldn't be resolved to a house in the first place, so surfacing it again as its own failing check under Unknown mostly restates what the Organisation Field Reliability card's `No Reference` column and the house-resolution logic itself already say, rather than adding new information — noise on top of a section whose whole point is investigating the resolution gap, not re-explaining it.

**Real-data finding that prompted a closer look at this (August 2026):** running the diagnostic script below against real Parliament data showed HOC/HOL supplier IDs never collide (0 overlap, unlike the dummy data — see below), but two separate real findings emerged: (1) `contract_total_commitments.csv`'s Supplier IDs matched almost exclusively HOC suppliers (4,143 of 4,148, zero HOL) — worth confirming with Parliament whether this extract is scoped to HOC only or whether HOL genuinely has near-zero Unit4 commitment activity; (2) `supplier_data_report.csv`'s Creditor Ref only matched real Unit4 suppliers ~15% of the time (841 of 5,562) — inspecting the unmatched values showed many aren't IDs at all (`'ACCESS SYSTEMS (UK) LIMITED'`, `'see Addison Lee Limited'`, `'8723692 a'`) — a real Atamis data quality issue (wrong kind of value in the Creditor Ref field), not a matching bug. A follow-up check distinguishing "malformed/non-ID Creditor Ref" from "genuinely orphaned ID" has been discussed but not yet built.

### Diagnostic script (`scripts/diagnose_atamis_house.py`)
Read-only — makes no changes. Run directly (`python scripts/diagnose_atamis_house.py`) against whichever data is loaded (needs the full dashboard, not tab-scoped, so `asuheader` is available) to print: the raw overlap between HOC's and HOL's `apar_id` sets, and for `atamis_suppliers`/`unit4_commitments` a breakdown of each ID into only-HOC / only-HOL / in-both (genuine collision) / in-neither (orphan or malformed), plus sample values for both the unmatched IDs and real HOL `apar_id`s side by side so a formatting mismatch is visible at a glance. Was essential in distinguishing the dummy-data ID collision (fixable by regenerating dummy IDs, not yet done — see below) from the two genuinely different real-data findings above.

### Dummy data (`scripts/generate_atamis_dummy_data.py`)
Reads the real HOC/HOL supplier master CSVs and `po_header_HOC.csv` (already generated by their own dummy generators) to build genuine cross-references rather than a disjoint ID space, then deliberately injects the mismatches the DQ checks are meant to catch: orphan Creditor Refs, orphan Supplier IDs, contracts with no PO match, commitments/spend disagreements, a few of Atamis's own real sample/test supplier rows (`Sample Child Supplier 2`, `Atamis Test supplier`, etc.), and the grand-total row at the top of `contracts_spend_details.csv`.

**Known dummy-data limitation, not yet fixed:** `generate_ap_dummy_data.py` numbers HOC's and HOL's dummy suppliers identically (`SUP0001`–`SUP0080` in both, independently) — confirmed via `diagnose_atamis_house.py` (80/80 collision, 0 HOL-only IDs). Since Atamis house resolution checks HOC's ID set first, this means no dummy Atamis/Commitments/Spend record can ever resolve to HOL — everything either matches HOC or falls to `Unknown`. Confirmed as a dummy-data-only artifact: real Parliament data has zero HOC/HOL supplier ID overlap (see the diagnostic finding above). Fixing it would mean regenerating HOC/HOL dummy supplier IDs with non-overlapping ranges, which ripples into every other tab that reads the same supplier master files (Suppliers, AP, PO, Assets) — left unfixed pending a decision on whether that's worth doing, since the real-data behaviour is already confirmed correct.

### Tab-scoped mode loads its cross-domain dependencies too (unlike PO)
`python run_dashboard.py atamis` also loads `supplier_master` (`asuheader`), `po_header`/`po_detail` (`apoheader`/`apodetail`), and — since the `UNIT4_COMMIT_NOT_IN_CONTRACTS` HOL-source fix above — `gl_dimension_values` (`agldimvalue`), alongside the four Atamis files — added explicitly in `load_data()`'s `names_to_load` for `tab == 'atamis'`. Unlike PO (where cross-domain checks are a minority of the suite and the tab-scoped gap is left as a documented limitation), Atamis's cross-system checks are the domain's main value, so `atamis` tab-scoped mode pulls in what it needs to reconcile against rather than leaving everything as `Unknown`. Verified: `run_dq_analysis(frames, tab='atamis')` in tab-scoped mode produces identical check totals/failures to the full dashboard.

---

## Budgets Domain — Implementation Details

**Migration scope: Seq 23 — GL Budgets & Forecasts.** HOC only — there is no HOL equivalent of the budget datacube.

### Data source: `aaghocbud` (the HOC budget datacube)

`aaghocbud` is a pre-aggregated balance table in Unit4 Business World. It pulls data from three source modules automatically via AGRDWS (the Agresso data warehouse service):
- **General Ledger** → `amount` column (GL actuals, updated automatically)
- **Purchasing** → `po_rest_com_amt` column (committed PO balance)
- **Planner module (`apltransact`)** → all `pl*_amount` columns (budget versions)

Balance table metadata: type `AA`, `Aggregated`, `Active`, updated by AGRDWS.

### Confirmed dimension mapping

`aaghocbud` uses generic `dim1`–`dim6` column names. Unlike every other table in this codebase, **account is in `dim1`, not a separate column**.

| Column in `aaghocbud` | Attribute | Meaning |
|---|---|---|
| `dim1` | ACCOUNT | Account code — join to `aglaccounts` on `account` |
| `dim2` | COSTC | Cost centre |
| `dim3` | UNIT | Unit code (5-char, e.g. `B0130`) — parent rollup of HAIS code |
| `dim4` | RESNO | Resource number — sparsely populated, capital/project lines only |
| `dim5` | HAISCODE | HAIS code (8-char, e.g. `B0130110`) — the level Finance forecasts at |
| `dim6` | RECHARGE | HOC/HOL — the house split within the datacube |

### Confirmed `pl*` column to budget version mapping

The `pl*` columns in `aaghocbud` correspond to "Planner Data" slots (DA, DB, DC...) defined in the balance table configuration. Each slot maps to a named budget version in `apltransact`:

| `aaghocbud` column | Planner slot | Version code | Meaning |
|---|---|---|---|
| `amount` | — | GL | **GL actuals** (automated via AGRDWS) |
| `number_1` | — | GL | GL headcount/FTE |
| `po_rest_com_amt` | — | Purchasing | Committed PO balance |
| `pla_amount` | DA | `2026ORIG` | Original budget set at year start |
| `plb_amount` | DB | `2026CURR` | **Current approved budget for 2025/26** (confirmed by Parliament) |
| `plc_amount` | DC | `2026FUNDS` | Funds budget |
| `pld_amount` | DD | TBC | Not yet confirmed |
| `ple_amount` | DE | `2026CFSTSP` | Live forecast — **also where SAT posts monthly actuals manually** |
| `plf_amount` | DF | `2026PFST` | Pre-financial statement forecast |
| `plg_amount` | DG | `2026Q1FC` | Q1 forecast recast |
| `plh_amount` | DH | `2026Q2FC` | Q2 forecast recast |
| `pli_amount` | DI | `2026Q3FC` | Q3 forecast recast |
| `plk_amount` | DK | `2026MTIP` | Medium term investment plan |
| `plm_amount` | DM | `2026BASE` | Base budget |
| `plo_amount` | DO | `2026MYP` | Multi-year plan |

**Two actuals fields exist and are different:**
- `amount` — automated GL actuals pulled by AGRDWS. Should match `aglperiodic` exactly.
- `ple_amount` (CFSTSP) — SAT posts manual adjustments here monthly (e.g. on the 6th of each month) to bring the forecast figure in line with that period's GL actuals. It is a blended figure: past periods = actuals; future periods = forecast. Do not use it as a pure actuals source.

**`2025CURR` is the current approved budget for 2025/26** — confirmed by Parliament. Original budget is posted into `2026ORIG` and `2026CURR` at year start, then copied into `2026CFSTSP` which is updated throughout the FY.

### Version codes in `apltransact`

`apltransact` is the Planner module's transactional table (millions of rows). It has an `account` column and is the normalized source that feeds `aaghocbud`. Versions are year-stamped (e.g. `2026ORIG`, `2026CFSTSP`). There are 135 year-stamped versions in total, collapsing to ~23 distinct type suffixes (ORIG, CURR, CFSTSP, FUNDS, MYP, PFST, Q1FC/Q2FC/Q3FC, MTIP, BASE, VIRE, ADJT, BUDT, etc.). `apltransact` is not yet loaded into the dashboard — use `aaghocbud` for the dashboard tab.

### Pre-built Finance report

Parliament's Finance team can supply a pre-built report that is richer than the raw `aaghocbud` extract — it has account and HAIS code descriptions pre-joined, the full department/directorate/cost centre hierarchy decoded, and both HOC and HOL in one file. Confirmed columns:

`Mipck-l1`, `Mipck-l1(T)`, `Mipck-l2`, `Mipck-l2(T)`, `Mipck-l3`, `Account`, `Account(T)`, `Department`, `Directorate`, `Costc`, `Haiscode`, `Haiscode(T)`, `Recharge`, `Year`, `Period`, `Amount`, `Amount DA`, `Amount DB`, `Amount DE`, `Amount DF`, `Amount DG`, `Amount DH`, `Amount DI`, `Unit`

**Scope confirmed**: `Mipck-l1(T)` covers all budget types — HOL income, impairments, depreciation, office supplies, property, salaries, write-offs, telecommunications, Revenue RCOB, capital expenditure, etc. It is not filtered to CAPEX only. Full FY 2025 (FY2025/26). `Recharge` = HOC/HOL.

If this report is used as the data source instead of the raw SQL extract, the file would load as a single combined file (not split HOC/HOL) with `Recharge` used as the house column — same pattern as Atamis.

### SQL extract

`sql/budget_HOC_run.sql` queries `aaghocbud` directly for the current FY. Output: `data/budgets/budgets_HOC.csv`. This is the raw extract; the pre-built Finance report is richer but both cover the same underlying data.

### Not yet built

- Dashboard tab (`dashboard/tabs/budgets.py` — placeholder not yet created)
- DQ rules (`dashboard/core/rules/budget_rules.py` — not yet written)
- Dummy data generator
- Data engine registration (`load_data()`, `run_dq_analysis()`)

**Likely DQ checks once tab is built:**
- Budget lines with account (`dim1`) not in `aglaccounts` (Consistency, High)
- Budget lines on closed accounts (`status = 'C'`) (Consistency, Medium)
- Budget lines with no HAIS code (`dim5` blank) (Completeness, Medium)
- Budget lines with no cost centre (`dim2` blank) (Completeness, Low)
- `plb_amount` (CURR) zero where account has GL actuals — unbudgeted spend (Consistency, Medium)
- Accounts in `aglaccounts` with no budget line at all — coverage gap (Completeness, Low)

---

## Navigation

The horizontal tab bar was replaced (October 2026) by a menu button at the top left of the header that opens a drawer (`nav-drawer`) listing every section, grouped by migration area (`NAV_SECTIONS` in `app.py`). The selected section is a `dcc.Store` still called `master-tabs` (callbacks read `data`, not `value`). `handle_navigation` must pass the section through on first load: returning `no_update` there stops `render_tab_content` firing and the page loads blank. Adding a section = one entry in `NAV_SECTIONS` plus a branch in `render_tab_content`.

---

## Projects Domain (Seq 22) — Implementation Details

Full design, open questions (Q1–Q8) and build notes: **`build_spec/projects_tab.md`**. Read it before changing this tab.

- **Sources:** `data/projects/project_list.csv` (Krishna: one row per HAIS code with Department > Directorate > Cost Centre > Unit > HAIS hierarchy, Projcat, Projgrp, status) and `data/projects/project_financials.csv` (Ben: account × HAIS code × Recharge house × period, with Committed purchase / Actuals / Current Budget / Current Forecast, from April 2020). Single combined files loaded through `single_files` with `_PROJECT_RENAME`; `Year` is the start-year convention, `Period` YYYYPP (both numeric, never dates).
- **A project is a Unit**; HAIS codes are its cost lines (confirmed by Krishna). Projcat: `F-MAJP` CAT A, `F-MINP` CAT B, `F-MNSP` Other (CAT C?), `F-ANRP` Annual Requirements. Whether Annual Requirements count as projects is undecided (Q1), so the tab has a Scope filter.
- **Opening position** (per Unit × house): spend to date = Σ actuals; commitments = Σ committed purchase (confirmed on real data that it doesn't repeat across periods, so summing is safe); budget to date = Σ current budget rolled up to the Unit (budget can sit on different accounts or cost lines from spend); remaining = budget − spend.
- **`dashboard/core/projects.py`** builds `project_lines`, `project_codes` (house `Parliament`), `project_units` and `project_commitments` at the end of `load_data()` (never pickled; the whole module is hashed into `_engine_sig()`). Views (`scope_view`, `opening_table`, `unit_detail`, `drill_records`, `coverage`, `profile`) are shared by the tab, drill-downs and the SI extract so the figures always agree. Aggregation lives here, not in the rule lambdas.
- **Performance (Ben's file is ~440k rows).** Views never touch `project_lines` directly: they run off `project_summary` (rolled up to Unit × HAIS code × house × year × cost type, with first / last active period) and `project_unit_attrs` (each Unit's classification, computed once, vectorised). `scope_view`, `coverage` and `profile` are cached per filter combination in `_CACHE`, which `build_project_frames` clears on every load. Only the project view's account breakdown, the cost-type drill and the unit CSV export read raw lines (`raw_lines()`, filtered to one Unit first). On a 428k-row / 6k cost line / 2k Unit test: tab render 40s → 0.2s, each click ~13s → under 0.3s, startup build 25s → 6s. Avoid per-group Python lambdas and loops over cost lines in anything that runs on a click.
- **17 checks** in `project_rules.py`, scope 34 (`Scope.PROJECTS`; 22 was taken). List checks run once under house `Parliament`; `run_dq_analysis` loops `[PROJECT_LIST_HOUSE]` for `project_codes`. Populations: `project_population()`. Evidence: `project_evidence()` (prefixed `PROJECTS.`).
- **Tab** (`dashboard/tabs/projects.py`): hero, sticky filters (Scope / Cost types / House), headline, category and portfolio charts, opening position table, history chart, coverage and reconciliation, DQ, Data Profile (answers Q3–Q6 from the data), SI extract download. Callbacks in `app.py`: `update_projects_scope`, `handle_project_drill` (pattern-matching `prj-chart` / `prj-drill` / `prj-table`), `export_projects_si`, plus a `projects` branch in `export_modal_to_csv`; `close_modal` resets `prj-chart` clickData and `prj-table` active_cell.
- **SI extract:** `python scripts/generate_projects_export.py [--projects-only] [--expenditure-only]` → `trackers/projects/projects_scope.xlsx` (same as the tab's button). Tracker: `python scripts/generate_tracker.py projects HOC|HOL|Parliament`.
- **Dummy data:** `python scripts/generate_projects_dummy_data.py` writes both files with the real headers and prints one planted case per check.
- **Status:** built and verified on dummy data only (October 2026). Run against the real files on the Parliament laptop before relying on any figure.

---

## Migration Scope Engine (`migration_scope/`) — November 2026

A separate, self-contained module answering "what are we migrating?" rather than "what is wrong?". Full design, rules, decisions workflow and how to extend: **`migration_scope/README.md`**. Read it before changing the module. Design decisions agreed with the user are listed there; don't re-ask them.

- **Suppliers only** so far (both Houses); customers registered as "Planned".
- Reached from **Menu → Migration → Migration Scope**. The only changes outside the folder: the nav entry, the `scope` route and `register_migration_scope(app, frames)` in `app.py`, and `dashboard/assets/migration_scope.css` (scoped to `.ms-root`).
- Reuses the dashboard's loaded frames read-only on the Parliament laptop; on this laptop `data/migration_scope/settings.json` = `{"source": "dummy"}` points it at its own dummy set (`python -m migration_scope.dummy.generate`).
- Reuses the existing DQA supplier tests from `ap_rules.py` unchanged, tagged by test ID.
- Parameters and rules: `migration_scope/config.py`. Change only on this laptop; bump `RULESET_VERSION` + `CHANGELOG`.
- Decisions and snapshots: SQLite at `data/migration_scope/scope.db` (gitignored, append-only, backed up before every upload).
- Tests: `python -m pytest migration_scope/tests -q`. These are the repo's first automated tests.

---

## Current State (as of June 2026)

**Implemented and running against real data on Parliament laptop:**
- Suppliers / AP (master, open transactions, history) — full check suite live
- Customers / AR (master, open transactions, history) — full check suite live
- Fixed Assets (master, depreciation, balances, groups, transactions) — checks live. Depreciation method codes confirmed (LNA/LNB/MAN/NOD) and checks updated accordingly. Amount sign convention confirmed September 2026 (amounts are positive magnitudes). **NBV rule confirmed September 2026** (HOC only: sum all trans_types where `account` starts `1` and ends `00`/`15`, per depreciation book), and `asset_balances` now extracted by `account`. **NBV section built on the Assets tab** (HoC only — analytics, drill-downs, asset inspector, 7 `DQ-NBV-*` checks), re-extracted with both `dc_flag` values (October 2026). `DQ-OS-*` and `DQ-AF-X01` removed; see "Removed checks" in the Fixed Assets section. See Fixed Assets Domain section above and QUESTIONS_FOR_PARLIAMENT.md Q3. `asset_balances_HOC.csv` re-extracted to exclude closed assets (join to `aatasset WHERE status != 'C'`); HOL re-extract blocked by SELECT permission on `aatasset` in `agresso_HoL` — permission likely reset by database refresh (June 2026).
- Executive Summary (cross-domain overview, scope heatmap, severity breakdown)
- Modal drill-down inspector (dark header, sidebar metrics, flat content panels)
- Aging analysis (AP and AR) with HOC/HOL/Both toggle
- Cross-house uniqueness checks for suppliers (VAT, company reg, IBAN, bank account+sort code, name)

**GL tab — iterative build in progress (21 checks total):**
- Chart of Accounts (`aglaccounts`) loaded — 11 checks live (GL_ACC_*)
- Opening Balances (`aglyearend` / `aglperiodic`) loaded — 3 checks live (GL_BAL_*): AMT_MISSING, ORPHAN_ACC, PL_NONZERO
- Dimension Configuration (`gl_dimconfig`) loaded — 2 checks live (GL_DIM_ATTR_*) + treemap visualisation
- Dimension Values (`agldimvalue`) loaded — 5 checks live (GL_DIM_*): DESC_MISSING, PERIOD_MISSING, PERIOD_INV, ORPHAN_REL, DUP
- **GL Journals (`gl_journals` / `agltransact`) loaded — volumetrics only, no DQ checks yet.** HOC: ~650k rows FY2025/26. HOL: re-extract required with `fiscal_year = 2025` (was incorrectly using 2026). Intro card shows lines, vouchers, accounts, users, period range, voucher type bars.
- GL tab layout: intro cards (CoA · Journals · Dimension Structure) → dimension scorecard → DQ checks section → treemap
- Deferred: `GL_ACC_BFLAG_CON` — bflag reconciliation bit not yet confirmed from real data
- Skipped: `GL_BAL_FX_MISSING` (currency always GBP), `GL_BAL_TOTAL_NET` (aggregate, does not fit row-level model), `GL_DIM_WF_STUCK` (wf_state not used at Parliament), voucher balance integrity check (status filter makes it unreliable — see GL Journals section above)
- Next: DQ checks on `gl_journals` — completeness (missing account, description, dim_1), validity (future trans_date), orphan account cross-reference

**PO tab — DQ checks live, not yet run against real data:**
- 20 checks defined in `dashboard/core/rules/po_rules.py` (scope 15) — `PO_TERMINATED_WITH_INVOICING`, `PO_LINE_NEVER_MATCHED`, `PO_LINE_MATCH_EXCEEDS_RECEIPT`, `PO_LINE_ARR_CALC_MISMATCH`, `PO_HDR_LINE_DATE_MISMATCH`, `PO_HDR_LINE_STATUS_MISMATCH`, and `PO_LINE_NO_ACCOUNT` were all removed (August 2026) per direct request, and the 3-tier unmatched-receipt-aging check was consolidated back into a single `PO_LINE_UNINVOICED_RECEIPT_OVER3M` (also August 2026), dropping the count from 28 to 19; a new check, `PO_HDR_LINE_CONTRACT_MISMATCH` (flags line vs header `contract_id` divergence, including blank-vs-populated), was then added, bringing it back to 20. `PO_LINE_NEG_AMOUNT` and `PO_LINE_VOW_CALC_MISMATCH` were re-scoped from all rows to open POs (`status IN (O,N,A)`) only. 19 currently appear in `dq_results` against dummy data; `PO_LINE_UNINVOICED_RECEIPT_OVER3M` has an empty shared population on dummy data and so doesn't appear at all (see the "shared base population is empty" note above), which is expected engine behaviour, not a bug. Includes 4 cross-domain checks against Suppliers (`asuheader`)/GL (`aglaccounts`) — see PO Domain section above for the full list
- Every `apodetail`-table check's modal now always shows `amount`, `vow_amount`, `vow_val`, `arr_amount`, `arr_val`, `invoiced`, and `unit_price`, regardless of which field triggered the check — see "PO Line standard fields" in the Modal Drill-Down Inspector section above
- Tab wired with `render_dimension_scorecard()` + `render_dimension_grid()` matching every other domain's modal drill-down
- Built and verified against dummy data only this session — needs a run on the Parliament laptop to confirm real-data behaviour, same caution as GL/Assets checks built ahead of real-data confirmation
- The two orphan cross-domain checks show inflated failure rates against dummy data (disjoint dummy ID ranges across domains, not a logic bug — see PO Domain section above)

**Atamis tab — new this session (August 2026), built entirely against dummy data:**
- 24 checks across all four files (`dashboard/core/rules/atamis_rules.py`, scopes 30–33) — see the Atamis Domain section above for the full design (house derivation, join keys, the 7 cross-system checks with custom modal enrichment)
- **Contract Reference (Atamis) ↔ Contract Id (Unit4 Commitments) confirmed as a direct join** (August 2026, corrected after initial build assumed they were unrelated schemes) — added `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS`, `UNIT4_COMMIT_NOT_IN_CONTRACTS`, and `ATAMIS_CONTRACT_VALUE_MISMATCH`, plus a second overlap bar in the tab's Cross-System Reconciliation section
- **`ATAMIS_COMMIT_*`/`ATAMIS_SPEND_*` renamed to `UNIT4_COMMIT_*`/`UNIT4_SPEND_*`** (August 2026, per direct request) — those two files are Unit4/Agresso views, not Atamis's own data; the original naming misattributed them in both the check ID and the modal's column-prefix labels. Internal frame keys renamed to match (`atamis_commitments`→`unit4_commitments`, `atamis_spend`→`unit4_spend`) so the fix applies to every check on those tables, not just the ones with custom modal enrichment.
- **DQ scorecard split into three sections, then back to two (August 2026, per direct request each time):** first split into resolved (HOC/HOL), Unresolved Records (`Unknown`), and a Table-Wide Checks section for the 7 Unit4 Commitments/Spend checks whose subject has nothing to do with house — surfaced when a `UNIT4_COMMIT_NOT_IN_CONTRACTS` result ("1 flagged of 5 total") turned out to be a fragment of a much larger real number, plus a genuine bug where a blank Contract Id was being counted as an orphan rather than excluded as incomplete. Once the Joint-resolution lookup was widened to cover every unresolved contract, real rows resolve cleanly to HOC/HOL, and the Table-Wide section was folded back into the normal per-house scorecard — the blank-Contract-Id fix was kept, just moved to an ordinary per-house population branch. See "Table-wide population" above for the full history.
- Tab (`dashboard/tabs/atamis.py`) built with a distinct dark-navy/Parliament-green visual identity: hero, HOC/HOL/Joint organisation split, a flagship Cross-System Reconciliation section (supplier overlap bar + 4 cross-system stat cards), top-15 contracts by value, contract lifecycle, contract financials, then the two-section (resolved + Unresolved Records) DQ scorecard/grid described above
- Verified end-to-end against dummy data this session: loader, house derivation, all 20 checks' population/failing counts, and all 6 checks with custom `get_failing_records()` handling (3 early-return blocks, 3 using the shared `_atamis_existence_population()` helper) — confirmed via direct Python smoke tests and a live Dash callback round-trip (`_dash-update-component` POST for the `atamis` tab returned 200 with no exception and every expected section present)
- Needs a run against real Parliament data to confirm real-world reconciliation rates, same caution as every other domain built ahead of real-data confirmation
- `python run_dashboard.py atamis` (tab-scoped mode) also loads `asuheader`/`apoheader`/`apodetail`/`agldimvalue` so cross-system checks work standalone — unlike PO's own tab-scoped mode, which still has this gap (see Atamis Domain section above)
- **Both directions of the Contract ↔ Commitment reconciliation given a HOL-specific source (August 2026, per direct request, in two steps)** — HOL has no usable Commitments extract of its own (confirmed by the user: real data resolves that file almost entirely to HOC), so contract reference is instead sourced from `gl_dimension_values_HOL.csv`'s `dim_position == '5'` (`dim_description == 'Contract Number'`) rows for HOL. First applied to `UNIT4_COMMIT_NOT_IN_CONTRACTS`, then the user asked for the same fix on the reverse-direction check, `ATAMIS_CONTRACT_NOT_IN_COMMITMENTS` (a HOL Atamis contract was otherwise always being tested against a Commitments extract that could never contain it). Both checks now share one frame, `unit4_contract_refs`, built by `_build_unit4_contract_refs()` — see "unit4_contract_refs — a shared frame for both directions of the Contract ↔ Commitment join" above for the full design (cache-signature and tab-scoped-loading consequences). Verified via forced synthetic cases in both directions (HOC- and HOL-sourced rows resolve and flag correctly); shows HOC-only on dummy data since dummy HOL's `dim_position == '5'` attribute is still labelled `'Counterpart'`, a known generator gap.

**Not yet implemented:**
- Budgets tab — data analysis complete, dimension/version mapping confirmed (see Budgets Domain section above), tab and DQ rules not yet built
- PBF tab (`dashboard/tabs/pbf.py` is a placeholder)
- Cross-domain checks between Atamis and GL (e.g. contract spend vs GL account/dimension values) — not yet built, same "don't add checks speculatively" principle as everywhere else in this codebase

**Dummy data generator** (`scripts/generate_gl_dummy_data.py`) updated to match all confirmed real formats:
- Chart of accounts: Excel serial dates, CA/CM/LA clients, bflag powers of 2
- Opening balances: signed amounts, dc_flag=0, trans_date=1, dim_1 only, YYYYPP periods
- Dimension config: summary counts per (client, attribute_id), dim_position 0–7 / letter / X
- Dimension values: YYYYMM period_from/period_to integers, Excel serial last_update, blank wf_state, rel_value references actual dim_value codes, all status='N'

**If the Parliament laptop needs to pull a code update**, run `git pull` — the `data/` folder is ignored so real data files are never touched. If git complains about untracked files in `data/`, run `git rm --cached -r data/` first (this happened once during the initial `.gitignore` setup).

**SQL files in `sql/`** are the extraction specs — each has a `HOW TO RUN` header with the exact SSMS database and output filename. The Python rule lambdas in `rules/` are the executable equivalents of the `DATA QUALITY TESTS` sections in each SQL file.
