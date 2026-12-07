"""HoC asset team review register (December 2026).

The HoC asset team went through every failing CA asset and recorded an outcome
per (asset, test). Tom added his own action alongside theirs. The register is
data/assets/asset_rules_HoC.csv (or .xlsx); it lives in the gitignored data
folder, so each laptop keeps its own copy.

TL Action drives everything:
  Exclude  the whole asset is out of migration scope. It is dropped from every
           HoC asset table at load, so it disappears from every test and from
           the NBV figures.
  Remain   still fails, but the asset team has explained it. Counted as
           "accepted": still shown in the drill-down, but RAG and error rate
           are scored on the open (unreviewed) failures only.
  Clear    the asset team fixed it in Unit4. Nothing is hidden: if it still
           fails on a rerun it stays open and is tagged so the fix can be
           chased.
Any other value (e.g. "?") is treated as not reviewed.

HoC only. Matching is on asset_id + test ID; the register's test IDs are
normalised (e.g. "DQ-Af_X01" -> "DQ-AF-X01").
"""
import hashlib
import os

import pandas as pd

REVIEW_HOUSE = 'HOC'
REVIEW_DIR = os.path.join('data', 'assets')
REVIEW_BASENAME = 'asset_rules_HoC'

# Tables whose checks are matched against the register. asset_groups has no
# asset_id, so nothing in it can match.
REVIEW_TABLES = ('asset_master', 'asset_depreciation', 'asset_balances',
                 'asset_trans_flags', 'asset_nbv')

ACCEPTED, CLEARED, EXCLUDED = 'Remain', 'Clear', 'Exclude'

# Drill-down / export columns added for reviewed checks
OUTCOME_COL, COMMENT_COL, REVIEWER_COL = 'review_outcome', 'review_comment', 'reviewer'
REVIEW_COLS = [OUTCOME_COL, COMMENT_COL, REVIEWER_COL]
OUTCOME_LABELS = {
    ACCEPTED: 'Accepted by asset team (Remain)',
    CLEARED:  'Cleared by asset team but still failing',
}
NOT_REVIEWED = 'Not reviewed'

# Where the frames dict keeps the loaded register and its summary
FRAME_KEY = 'asset_review'
EXCLUDED_FRAME_KEY = 'asset_review_excluded'


def review_path():
    """The register file, CSV or XLSX. If both exist, the newer one wins."""
    found = [os.path.join(REVIEW_DIR, REVIEW_BASENAME + ext) for ext in ('.csv', '.xlsx')]
    found = [p for p in found if os.path.exists(p)]
    if not found:
        return None
    return max(found, key=os.path.getmtime)


def normalise_check_id(value) -> str:
    return str(value).strip().upper().replace('_', '-')


def _normalise_action(value) -> str:
    v = str(value).strip().capitalize() if pd.notna(value) else ''
    return v if v in (ACCEPTED, CLEARED, EXCLUDED) else ''


def _find_col(columns, *names):
    lookup = {str(c).strip().lower(): c for c in columns}
    for n in names:
        if n in lookup:
            return lookup[n]
    return None


def _read(path: str) -> pd.DataFrame:
    if path.lower().endswith('.xlsx'):
        return pd.read_excel(path, dtype=str)
    for enc in ('utf-8-sig', 'cp1252'):
        try:
            return pd.read_csv(path, dtype=str, encoding=enc)
        except UnicodeDecodeError:
            continue
    return pd.read_csv(path, dtype=str, encoding='latin-1')


def load_review(path=None) -> pd.DataFrame:
    """One row per (asset_id, check_id) with the action, comment and reviewer.

    The register repeats an asset+test pair once per evidence line; those
    collapse to one row. Empty frame if the file is missing or unreadable.
    """
    cols = ['asset_id', 'check_id', 'action', 'asset_team_status', 'comment', 'reviewer']
    path = path or review_path()
    if not path:
        return pd.DataFrame(columns=cols)
    try:
        raw = _read(path)
    except Exception as e:
        print(f"  Asset review: could not read {path}: {e}")
        return pd.DataFrame(columns=cols)

    c_asset  = _find_col(raw.columns, 'asset id', 'asset_id')
    c_check  = _find_col(raw.columns, 'file', 'test', 'test id', 'check_id', 'test reference')
    c_action = _find_col(raw.columns, 'tl action')
    if not (c_asset and c_check and c_action):
        print(f"  Asset review: {path} needs 'Asset ID', 'File' and 'TL Action' columns — ignored")
        return pd.DataFrame(columns=cols)
    c_status  = _find_col(raw.columns, 'rerun status')
    c_comment = _find_col(raw.columns, 'comments', 'comment')
    # The reviewer's name sits in an unheaded column in the asset team's sheet
    c_reviewer = _find_col(raw.columns, 'reviewer', 'reviewed by') or next(
        (c for c in raw.columns if str(c).startswith('Unnamed')), None)

    df = pd.DataFrame({
        'asset_id': raw[c_asset].astype(str).str.strip(),
        'check_id': raw[c_check].map(normalise_check_id),
        'action': raw[c_action].map(_normalise_action),
        'asset_team_status': raw[c_status].fillna('').str.strip() if c_status else '',
        'comment': raw[c_comment].fillna('').str.strip() if c_comment else '',
        'reviewer': raw[c_reviewer].fillna('').str.strip() if c_reviewer else '',
    })
    df = df[(df['asset_id'] != '') & (df['asset_id'].str.lower() != 'nan')]
    return df.drop_duplicates(['asset_id', 'check_id'], keep='last').reset_index(drop=True)


def review_signature(review: pd.DataFrame) -> str:
    """Changes whenever the register's content does, so cached asset checks rerun."""
    if review is None or review.empty:
        return 'none'
    raw = review.sort_values(['asset_id', 'check_id']).to_csv(index=False)
    return hashlib.md5(raw.encode()).hexdigest()[:10]


def excluded_asset_ids(review: pd.DataFrame) -> set:
    """Whole-asset exclusion: one Exclude line takes the asset out of scope."""
    if review is None or review.empty:
        return set()
    return set(review.loc[review['action'] == EXCLUDED, 'asset_id'])


def ids_for(review: pd.DataFrame, check_id: str, action: str) -> set:
    if review is None or review.empty:
        return set()
    sel = (review['check_id'] == check_id) & (review['action'] == action)
    return set(review.loc[sel, 'asset_id'])


def apply_asset_review(frames: dict, tables, path=None) -> None:
    """Loads the register into frames and drops excluded HoC assets from every
    asset table. Called on every load, after the client scope filter and before
    the NBV frames are built, so NBV excludes them too."""
    review = load_review(path)
    frames[FRAME_KEY] = review
    excluded = excluded_asset_ids(review)

    summary = (review[review['asset_id'].isin(excluded)]
               .sort_values(['asset_id', 'check_id'])
               .groupby('asset_id', as_index=False)
               .agg(tests=('check_id', lambda s: ', '.join(sorted(set(s)))),
                    comment=('comment', lambda s: ' | '.join(dict.fromkeys(x for x in s if x))),
                    reviewer=('reviewer', lambda s: ', '.join(dict.fromkeys(x for x in s if x)))))
    present = set()
    for table in tables:
        df = frames.get(table)
        if df is None or df.empty or 'asset_id' not in df.columns or 'house' not in df.columns:
            continue
        hit = (df['house'] == REVIEW_HOUSE) & df['asset_id'].astype(str).str.strip().isin(excluded)
        present |= set(df.loc[hit, 'asset_id'].astype(str).str.strip())
        if hit.any():
            frames[table] = df[~hit].reset_index(drop=True)
    summary['in_current_extract'] = summary['asset_id'].isin(present)
    frames[EXCLUDED_FRAME_KEY] = summary
    if not review.empty:
        print(f"  Asset review: {len(review):,} asset/test pairs loaded, "
              f"{len(excluded)} assets excluded ({len(present)} present in this extract)")


def split_failing(review: pd.DataFrame, check_id: str, failing_df: pd.DataFrame):
    """(accepted, cleared_still_failing) record counts for one check's failures."""
    if review is None or review.empty or 'asset_id' not in failing_df.columns or failing_df.empty:
        return 0, 0
    ids = failing_df['asset_id'].astype(str).str.strip()
    return (int(ids.isin(ids_for(review, check_id, ACCEPTED)).sum()),
            int(ids.isin(ids_for(review, check_id, CLEARED)).sum()))


def annotate(df: pd.DataFrame, review: pd.DataFrame, check_id: str) -> pd.DataFrame:
    """Adds the review outcome, comment and reviewer to a check's failing records."""
    if df is None or df.empty or review is None or review.empty:
        return df
    # Raw drill-downs use asset_id; labelled ones (DQ-AB-V02, X05, NBV) use "Asset"
    id_col = next((c for c in df.columns if str(c).split('.')[-1].lower() in ('asset_id', 'asset')), None)
    if id_col is None:
        return df
    sub = review[review['check_id'] == check_id].set_index('asset_id')
    ids = df[id_col].astype(str).str.strip()
    action = ids.map(sub['action']).fillna('')
    out = df.copy()
    out[OUTCOME_COL]  = action.map(OUTCOME_LABELS).fillna(NOT_REVIEWED)
    out[COMMENT_COL]  = ids.map(sub['comment']).where(action != '', '').fillna('')
    out[REVIEWER_COL] = ids.map(sub['reviewer']).where(action != '', '').fillna('')

    # Not reviewed for this test, but the asset team reviewed it under another.
    # Still open for this test (a review only covers the test it was made on);
    # labelled so it's clear the asset itself has been looked at.
    other = review[(review['check_id'] != check_id) & (review['action'] != '')]
    if not other.empty:
        other = other.sort_values('check_id')
        by_asset = other.groupby('asset_id').agg(
            outcome=('check_id', lambda s: ', '.join(
                f"{c} ({a})" for c, a in zip(s, other.loc[s.index, 'action']))),
            comment=('check_id', lambda s: ' | '.join(
                f"{c}: {m}" for c, m in zip(s, other.loc[s.index, 'comment']) if m)),
            reviewer=('reviewer', lambda s: ', '.join(dict.fromkeys(x for x in s if x))))
        hit = (action == '') & ids.isin(by_asset.index)
        out.loc[hit, OUTCOME_COL] = 'Reviewed under another test: ' + ids[hit].map(by_asset['outcome'])
        out.loc[hit, COMMENT_COL] = ids[hit].map(by_asset['comment'])
        out.loc[hit, REVIEWER_COL] = ids[hit].map(by_asset['reviewer'])
    # Review columns straight after the asset ID so they're seen first
    pos = list(out.columns).index(id_col) + 1
    order = [c for c in out.columns if c not in REVIEW_COLS]
    return out[order[:pos] + REVIEW_COLS + order[pos:]]
