# Changelog

gdash's releases. The newest entry's number is the one `gdash --version`
prints, and the e2e suite fails when the two disagree.

## 0.9.1 — 2026-12-24

- **Relicensed, open core.** gdash is now AGPL-3.0-only, and enterprise
  features and the hosted service are commercial. `LICENSING.md` gives the
  map. 0.9.0 carried a proprietary license, so cite 0.9.1 or later.
- Apart from `--version`, behaviour is unchanged from 0.9.0.

## 0.9.0 — 2026-12-24

The first numbered release: everything built through GDASH-21 and the
alignment with gBASIC 1.0. Requires gBASIC **1.0.0-rc1** or later.

Phases GDASH-15, 16, 17, 19, 20 and 21 are built and at review, not yet signed
off. GDASH-18 (the onboarding surface) is partly built and waits on a hosting
ruling. `docs/gdash_development_plan.md` is the authoritative record of each
phase. In brief:

- **Records and rendering:** JSON dashboard records with tabs, datasets,
  visuals and slicers, plus a full validation catalog. The chart vocabulary is
  rendered server-side as SVG fragments (GDASH-0, 1, 7, 10).
- **Refresh:** interval, on-open and manual policies, run on the server's
  timer. A refresh is stale-but-coherent: a failed one leaves the old data in
  place. A dashboard's datasets are staged and swapped together in one
  transaction (GDASH-2, G57).
- **Lifecycle:** draft and publish, snapshots, rollback and diff (GDASH-3).
  Publish carries the draft's data across per dataset.
- **Access:** local accounts, sessions, CSRF protection, per-dashboard
  view/edit groups, and `access: open` as an opt-in. Everything fails closed
  (GDASH-4). LDAP(S) sign-in, `user_*` params and preview-as (GDASH-5).
- **Sources:** PostgreSQL, ODBC (GDASH-9) and a fixture source for tests.
- **Interactivity:** the worker a viewer holds (GDASH-11), and controls,
  including date ranges over a closed vocabulary (GDASH-19).
- **Questions in English** over a dashboard's own data (GDASH-12).
- **Money:** `money(<currency>)` stored exactly and rounded half-even only for
  display (GDASH-13, 20).
- **Deployment:** FHS install, systemd units and native TLS (GDASH-8).
  Multi-tenancy with each tenant as a root, plus limits, export, import, purge
  and migrate (GDASH-14 to 17).
- **Staging store on G-SQL**, replacing SQLite (GDASH-20). Channels are
  checked against what a query returns (GDASH-21).
