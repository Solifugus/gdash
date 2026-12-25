# gdash — Design

**Status:** rulings from initial design sessions, Aug 2026. This is the record
of decisions and their reasons. Phase briefs cite it; when implementation
contradicts it, the contradiction is a finding to resolve, not a silent edit.

## 1. What gdash is

A dashboarding web application written in gBASIC. Comparables are PowerBI and
Tableau; gdash aims to be more seamless, more robust, and far simpler to build
and maintain. It is a product: an organization stands it up on a Linux VM in
an afternoon, typically on an intranet.

The differentiators, each a consequence of one structural choice:

- **One language.** SQL is the only computation language an author learns.
  There is no M, no DAX, no calc-language layer.
- **Text records.** A dashboard is a diffable JSON record. Version control,
  meaningful diffs between published versions, AI authoring, and hand editing
  all follow.
- **Nested flex layout.** No absolute canvas, no pixel pushing; dashboards
  reflow.
- **Explicit interaction.** Parameters are the only interaction mechanism.
  Nothing filters anything implicitly.
- **Load-time red/green.** A dashboard validates completely before any source
  database is contacted.

## 2. Record format

One JSON record per dashboard: `format` version, name/title, `access`,
`datasets`, `params`, `controls`, `visuals`, `tabs`. Reference example lives
alongside this doc; the shape rulings:

- **Datasets** name a server-level connection profile and carry the fetch SQL
  plus a refresh policy (`manual` / `on_open` / `interval`). Dataset names
  share a namespace and must be valid SQL identifiers (each becomes a table).
  Datasets are private to their record. A refresh **content-hashes its
  result** and, when nothing has changed, discards the staging table and
  leaves the version unbumped, which matters because a version bump reloads
  every open tab. Sharing a *fetch* between two dashboards that ask for the
  same thing is a different mechanism, deferred with first-class dataset
  sharing until it earns its complexity.
- **Params** declare name + default, and optionally a `type` (`string`,
  `integer`, `number`, `date`, `money`). A value is converted to its type when
  the request arrives and refused by name if it does not convert. The reserved `user_*` namespace
  (`user_email`, `user_name`, `user_groups`) is injected by the server from
  the authenticated identity — personalization is parameter binding, not a
  feature.
- **Controls** are layout leaves that publish a param. A select's options may
  come from a query over a dataset.
- **Visuals** are a dataset + a SQL query + an `encoding`: a mark type plus a
  mapping of result columns onto channels (`x`, `y`, `series`, `value`,
  `format`, ...). One record shape for all marks; expanding the chart
  vocabulary never changes the format. The `table` mark is the deliberate odd
  one out: it renders result columns in SELECT order with a per-column
  `formats` map — the SQL stays the single place where shape is decided.
- **Layout**: `tabs[]`, each a tree of `{"vert": [...]}` / `{"horiz": [...]}`
  containers. A child with `weight` flexes; a child without one takes natural
  size; `space` (`between`/`around`/`evenly`/`start`/`end`/`center`) governs
  leftover room and is ignored (with a validation warning) when every child is
  weighted; `gap` sets inter-child spacing. Leaves reference visuals or
  controls.
- **Styling stays out of the record** in v1. A server-level theme supplies
  fonts, palette, card treatment. Series colors come from a fixed categorical
  palette in result order. First styling knob to add later: per-series color
  override.
- No credentials, ever, anywhere in a record.

### Dependency semantics — derived, never declared

The server scans query text for `:name` bindings. A binding resolves against
`params`, then `user_*`, then dataset-level server-supplied constants. When a
control publishes a new value, exactly the visual queries whose text binds
that param re-run. A visual that doesn't bind the param deliberately stays
put. There is no wiring section to drift out of sync with the SQL.

**Params may appear only in visual queries.** A param in a dataset query would
make a slicer change re-fetch from the source, silently reintroducing
pass-through cost. Dataset queries get only server-supplied constants.
Enforced at validation.

### Load-time validation

Before touching any database: every binding resolves; every layout leaf names
a defined visual/control; dataset names are legal identifiers; params absent
from dataset queries; dead `space` warned. With G-SQL's `db.columns` (prepare-without-execute,
GDASH-21): every encoding channel names a real result column, once the
dashboard's data exists. Before a first refresh, channel checks happen at first
render.

## 3. Execution model

Two tiers:

- **Datasets** materialize source query results into tables in a local G-SQL
  database, one per dashboard and stage — the expensive fetch, governed by
  refresh policy.
- **Visual queries** are plain SELECTs against those files — milliseconds,
  which is what decouples interaction cost from source cost. The source is
  touched only at refresh.

**Pass-through** (a visual query running directly against the source) is a
deferred execution policy on the same record shape, not a competing design.
V1 has none, which keeps the renderer, wiring, and format ignorant of source
dialects.

**Two dialects** (source SQL + G-SQL) is the accepted honest cost; still
strictly better than SQL+M+DAX. Cross-source joins fall out free: two
datasets from different sources land in the same database as two tables; a
visual query joins them by name. Non-SQL sources (CSV, xlsx) unify by loading rows into a
dataset file — connects to the spreadsheet-engine work.

### Staging store: G-SQL

gBASIC's own database, part of the interpreter, so there is still nothing to
install and the suite stays hermetic — the reason Postgres was ruled out as a
staging store (it would put a database service under every deployment, dev
checkout and CI run) stands. Its values are gBASIC values, so money and
integers past 2^53 cross no boundary (§4). One database per (dashboard, stage),
each dataset a table in it. A dashboard's SQL can therefore name its own
datasets and nothing else: the wall between dashboards is the directory, as the
wall between tenants is. All staging access still goes through `gdash_store`.
It went from SQLite to G-SQL as one module's rewrite (GDASH-20), as this
paragraph promised when it ruled for SQLite.

### Refresh

Refresh runs as a child process (`process.start`): profile + SQL + staging
path in; child fetches via the source module (synchronous `pg` is fine — the
child's whole job is to block), writes the `<dataset>__staging` table, exits.
Parent polls, and on success drops the live table and renames the staging one
over it **in one transaction**, bumps the version file, notifies. On failure or
hang (`process.stop` + `force_after`) the old table is untouched:
**stale-but-coherent beats broken**; the UI shows "data as of HH:MM".
Credentials reach the child via 0600 temp file, never argv. A reader inside a
read transaction keeps the snapshot it began with until it finishes; the next
read sees the new table.

Refresh children are **capped**, per root and server-wide, by slots taken
without waiting: a refresh that finds none free is deferred to the next pass,
not failed. Each child runs under its own memory limit, so a result too large
for the machine kills only the child that fetched it. *(Ruled 2026-11-08,
GDASH-16.)*

Draft datasets refresh manually only. Published datasets follow their policy.

## 4. Money — exact by construction

gdash works with business finance; money accuracy is critical. Ruling:
**exact money values** — gBASIC's money type, stored as itself in G-SQL.
(Until GDASH-20 the ruling was integer minor units, which SQLite could hold
exactly and nothing else could.)

- A dataset column declared `{ "type": "money", "scale": s, "currency": c }`
  materializes as `money(c)`: gBASIC's money, exact, with its currency.
- `s` is the **display** scale. Values are stored exactly as the source gave
  them and rounded half-even only when a person is shown them. Only a value
  the currency cannot hold (more places than its minor unit plus four guard
  digits) is refused, and it fails the refresh.
- Aggregation is exact as money, up to the currency's range (about USD 9.2
  trillion); a sum past it raises warning 2112 and fails its visual.
- Display scale and currency per column live in `_gdash_meta`.
- Rendering goes through gBASIC's money type at the format layer
  (`"format": "currency"`), at the column's display scale.
- Division (averages, percentages) happens after exact sums; error is bounded
  to display rounding, or the division is done in gBASIC money.
- `pg` returns `numeric`/`bigint` as strings precisely to avoid float loss —
  the mapping consumes that directly.

Undeclared columns map: integer-looking → `integer`, numeric → `number`, else
`string` (gBASIC kinds).

## 5. Server architecture

One gBASIC process using the PLAT-WEB `server` block: HTML shell, SVG
fragments, version polling, worker pool. Browser is a thin display; **all queries execute
server-side and clients receive only visual query results** — this is what
makes user-filtered dashboards over a shared dataset genuinely secure (the
trust boundary is the server, and the staged dataset never leaves it).

Workers are separate processes; there is **no shared in-memory state**.
Consequences, embraced:

- **Per-viewer interactivity rides request/response.** Parameter values live
  in the page and travel with each request; a param-change POST returns the
  re-rendered fragments for the visuals that bind it. The server holds no
  per-viewer session state for rendering.
- **Global events travel by polling** (`refresh`, `publish`), observed
  through the filesystem: the browser polls `/d/{name}/version`, which
  returns the per-dashboard version file and the publish pointer. Any worker
  can answer independently; the swap transaction guarantees a notified reader
  sees complete data.

**Why polling rather than a held stream.** A parked stream belongs to the
worker that accepted it, and cross-worker reach did not ship and is not
planned. A notification that must reach *every* viewer would therefore mean
`workers: 1`, and worker count is what stops a burst of page loads queueing.
Polling reaches every viewer at every worker count. Measured: a poll costs
~28 ms and a page ~57 ms; thirty viewers on one worker had zero failed
polls.

Rendering: charts are produced server-side as SVG from
(result rows, channel mapping, dimensions). Per the Studio rule, that
function belongs to gBASIC's chart library with gdash as its first caller;
gdash couples to it only through mark and channel names. No JS chart library,
no build step; a small hand-written shim covers fetch/re-fetch, version
polling, and tooltips. Downsampling for huge-point visuals is just SQL in the visual
query.

## 6. Storage layout (FHS)

```
/etc/gdash/        server.json, connections.json (0600), users.json (0600)
/var/lib/gdash/    dashboards/<name>/{draft.json, current, snapshots/NNNN.json}
/var/cache/gdash/  <name>/{published,draft}/data.gsql + version + state
/var/log/gdash/    audit.log
/run/gdash/        pid, control socket
```

Precious state and disposable cache never share a directory: `/var/lib` is
the entire backup set; `/var/cache` may be deleted whenever the service is
stopped. All JSON stores carry `format`, write tmp-then-rename, validate with
`try_decode` + shape check on read.

**One resolver owns every path.** Subsystems ask for roles (`config_dir`,
`state_dir`, `cache_dir`, `log_dir`, `run_dir`); `--root <dir>` collapses all
roles under one directory for dev and hermetic tests; a Windows port would be
one function. Resolved roles logged at startup. `/etc/gdash/server.json` is
found-if-present; `--root` and flags override.

Deployment: dedicated `gdash` user under systemd;
`AmbientCapabilities=CAP_NET_BIND_SERVICE` for direct 80/443 (no nginx
required); `ProtectSystem=strict` + `ReadWritePaths` for sandboxing. gdash
serves TLS itself from a configured certificate pair, and checks that the
listener really is TLS before saying it is listening; a reverse proxy may
terminate TLS instead. Intranet is the typical exposure: TLS recommended, not
hard-required (internal CAs and self-signed are the norm). Seamless updates come from PLAT-WEB's shipped
drain/inherited-socket/`pool_reload` machinery.

**One installation is one organisation** (ruled 2026-12-24). gdash ships
on-premises and hosted, and both are the same single root. Hosting is one
installation per customer, expected to be a container, so the isolation
between customers is the container's and gdash itself need not be
multi-tenant. The tenant layer built in GDASH-15 to 17 (many roots under one
server) remains, but it is not the hosting path.

## 7. Draft and production

Immutable published snapshots + one mutable draft:

- Editing touches `draft.json` only. Publish copies draft →
  `snapshots/NNNN.json` and atomically repoints `current`. Rollback rewrites
  `current` alone. Snapshots are small text; keep all.
- Viewers resolve `current` at session open and **pin** that snapshot for the
  session; new versions arrive on next open or when the version poll offers a
  reload.
  No one sees a half-updated dashboard; publish never coordinates with live
  sessions.
- Version diff = text diff between snapshots ("what changed between the
  numbers the CFO saw Tuesday and today") — a headline feature for free.
- Self-contained records are what keep publish trivial; a draft edit cannot
  leak into production.
- **Publish carries the draft's data across, per dataset** (ruled 2026-11-08),
  so a published dashboard is not empty until something refreshes it. It
  carries the draft's data when the published side has none, or when the
  dataset's definition (profile, SQL, declared columns) changed and the draft
  fetched it under the new one. It keeps whichever copy is more recent when
  nothing changed, so a republish never replaces fresher published data with
  an older draft's. It refuses when a definition changed and the draft has not
  fetched it: old data under a new definition is the wrong answer. The copy
  goes through the same staging-and-swap as a refresh, before `current` moves.
- **A question in English edits the draft** (GDASH-12; ruled 2026-12-24).
  Asking is authoring, so the draft's edit groups decide who may ask. The
  model writes a visual query over the dashboard's own staged data, and
  nothing else. The proposed visual rides the asker's server-side session
  until they promote it or it expires. Promotion places it on the first tab
  of the draft, where it is versioned, diffed and published like any other
  visual. A question never touches production directly.

## 8. Identity, authorization, personalization

Three tiers, all resolved server-side; the record only ever sees identity
params and a group list:

1. **Local accounts** — base tier and bootstrap (first admin before any
   directory exists). Password hashing via the platform's `password_hash` /
   `password_verify` (yescrypt; salt and parameters embedded in the hash, so
   one field stores it). `password_hash_cost()` reports the measured per-hash
   cost on the machine in front of you, which is how a deployment states its
   KDF posture rather than assuming one.
2. **LDAP(S) bind** — covers most directory-using organizations. **Group
   resolution is configured, not assumed:** stock OpenLDAP does not populate
   `memberOf` (the overlay is off by default), so `group_strategy` is either
   `memberof` or `search` (a `member=`-style group search), chosen per
   deployment, with no default. Provider is a pluggable interface.
3. **OIDC/SAML** — deferred, exactly as pass-through was.

**Local accounts are consulted first, always.** A directory that is down, or
an `auth.json` that does not parse, must not lock out the operator who has to
fix it. The cost is one hash on a directory login; the alternative is a
deployment that can be locked out of itself by its own configuration.

Sessions/login/CSRF follow the model in gbasic's site auth plan (server-side
sessions, HttpOnly SameSite cookie, CSRF tied to session). Candidate for
extraction into a shared stdlib component with gdash as first consumer and
the gbasic site as second — two consumers is the promotion bar.

**Authorization is coarse and per-dashboard:** the record names view groups
and edit groups; optional folder defaults later. `access: open` is a
**per-dashboard opt-in, never a server default** — a half-configured server
must fail closed. In a multi-tenant deployment it is also a **tenant-level
permission, off by default**: the operator grants `open_access`, and a record
saying `open` where it is not granted is served as if it named no access.
*(Ruled 2026-11-08, GDASH-16.)* Provider configuration is necessarily server-level;
everything else rides in the record.

**Personalization** is the injected `user_*` params — a "my performance"
dashboard is an ordinary dashboard whose queries bind them. **Preview-as**
falls out free: in draft mode, an editor overrides the identity params with a
test identity; restricted to draft, restricted to editors, audit-logged.

Audit log: logins, publishes, preview-as, access denials.

## 9. Platform asks (tracked, not assumed)

- Prepare-without-execute for channel validation: shipped as G-SQL's
  `db.columns(sql)` (GDASH-20 ask A2), adopted in GDASH-21.
- Session/auth stdlib extraction (§8) — a ruling for the gbasic repo, driven
  by two consumers.
- Everything else gdash needs shipped already: `server` block + `stream` +
  workers + TLS + drain/reload, `gsql`, `pg`, `process.*`, `try_decode`,
  crypto KDFs, SVG-capable charts.

## 10. Deferred, by name

Pass-through visual queries; dataset sharing across dashboards; OIDC/SAML;
web-based designer GUI (v1 authoring is the record file itself); per-series
color overrides and theme editing; event-driven stream subsystem (platform);
arbitrary-precision aggregation beyond the money type's range; Windows; additional source
connectors beyond Postgres (behind the same profile abstraction).
