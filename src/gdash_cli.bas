' gdash — command line.
'
' usage:
'   gdash_cli.bas --root <dir> validate <dashboard>
'   gdash_cli.bas --root <dir> refresh  <dashboard> [dataset] [--draft]
'   gdash_cli.bas --root <dir> schedule
'   gdash_cli.bas --root <dir> publish   <dashboard>
'   gdash_cli.bas --root <dir> rollback  <dashboard> [snapshot]
'   gdash_cli.bas --root <dir> snapshots <dashboard>
'   gdash_cli.bas --root <dir> diff      <dashboard> [from] [to]
'   gdash_cli.bas --root <dir> user list
'   gdash_cli.bas --root <dir> user add    <name> [--admin] [--email E] [--groups a,b]
'   gdash_cli.bas --root <dir> user passwd <name>
'   gdash_cli.bas --root <dir> user groups <name> a,b
'   gdash_cli.bas --root <dir> user disable|enable|remove <name>
'
' The password is read from STDIN, never from argv and never from the
' environment: argv is world-visible in ps, and an environment variable
' outlives the command that set it.
'
' Authoring in this phase is the record file itself (design §10), so the CLI
' is what an author uses to check a record and pull data.
'
' `refresh` is a person asking, so it is always a manual trigger. It operates
' on whatever the dashboard SERVES -- the published data when the dashboard is
' published, the draft when it is not -- because a published dashboard whose
' dataset is `manual` would otherwise have no way to be refreshed at all
' outside the browser. `--draft` forces the draft, which is what an author
' wants while editing. `schedule` runs one policy pass over every published
' dashboard; gdash_scheduler.bas is that pass on a period.

program main(args)
    load gdash_shadow from "gdash_shadow.bas"
    load gdash_paths from "gdash_paths.bas"
    load gdash_record from "gdash_record.bas"
    load gdash_refresh from "gdash_refresh.bas"
    load gdash_store from "gdash_store.bas"
    load gdash_tenants from "gdash_tenants.bas"
    load gdash_export from "gdash_export.bas"
    load gdash_limits from "gdash_limits.bas"
    load gdash_spend from "gdash_spend.bas"
    load gdash_channels from "gdash_channels.bas"
    load gdash_publish from "gdash_publish.bas"
    load gdash_diff from "gdash_diff.bas"
    load gdash_users from "gdash_users.bas"
    load gdash_authcfg from "gdash_authcfg.bas"
    load gdash_auth from "gdash_auth.bas"
    load gdash_auth_ldap from "gdash_auth_ldap.bas"
    load gdash_source_odbc from "gdash_source_odbc.bas"
    load gdash_sched from "gdash_sched.bas"
    load gdash_format from "gdash_format.bas"
    load gdash_ask from "gdash_ask.bas"

    ' A bare-name `load` searches THIS directory, recursively, before the
    ' stdlib, so a stray crypto.bas here would be the password hasher. Loads
    ' resolve before the body runs, so this cannot prevent the load -- but a
    ' gBASIC library body defines functions rather than running them, so a
    ' shadow is inert until something calls it, and gdash refuses first.
    shadows = gdash_shadow.enforce()

    p = gdash_paths.from_args(args)

    verb = ""
    rest = []
    force_draft = false
    promote_as = ""
    model_named = ""
    tenant_id = ""
    tenant_hosts = []
    tenant_base = ""
    without_data = false
    import_as = ""
    purge = false
    purge_backup = ""
    i = 0
    while i < count(args)
        a = args[i]
        if a = "--draft" then
            force_draft = true
            i += 1
        else if a = "--root" then
            i += 2
        else if a = "--tenant" then
            if i + 1 < count(args) then
                tenant_id = args[i + 1]
            end if
            i += 2
        else if a = "--host" then
            if i + 1 < count(args) then
                tenant_hosts = append(tenant_hosts, args[i + 1])
            end if
            i += 2
        else if a = "--without-data" then
            without_data = true
            i += 1
        else if a = "--purge" then
            purge = true
            i += 1
        else if a = "--as" then
            if i + 1 < count(args) then
                import_as = args[i + 1]
            end if
            i += 2
        else if a = "--backup" then
            if i + 1 < count(args) then
                purge_backup = args[i + 1]
            end if
            i += 2
        else if a = "--base" then
            if i + 1 < count(args) then
                tenant_base = args[i + 1]
            end if
            i += 2
        else if a = "--promote" then
            if i + 1 < count(args) then
                promote_as = args[i + 1]
            end if
            i += 2
        else if a = "--model" then
            if i + 1 < count(args) then
                model_named = args[i + 1]
            end if
            i += 2
        else if a = "--version" then
            verb = "version"
            i += 1
        else if a = "--help" or a = "-h" or a = "help" then
            ' Not a verb. Without this, `--help` fell through to the verb slot
            ' and gdash answered "which dashboard?", which is the least useful
            ' thing it could have said to somebody who had just asked for help.
            verb = ""
            rest = []
            i = count(args)
        else if verb = "" then
            verb = a
            i += 1
        else
            rest = concat(rest, [a])
            i += 1
        end if
    end while

    ' The release this source is. CHANGELOG.md heads its newest entry with the
    ' same number, and the e2e suite fails when the two disagree.
    if verb = "version" then
        print("gdash 0.9.0")
        exit(0)
    end if

    ' --- tenants (GDASH-15) -------------------------------------------------
    '
    ' The registry lives in the BASE deployment's config (--root, or the FHS
    ' paths), and the CLI is the only API: an onboarding service calls these
    ' verbs rather than writing gdash's files.
    if verb = "tenant" then
        sub = ""
        if count(rest) > 0 then
            sub = rest[0]
        end if
        tid = ""
        if count(rest) > 1 then
            tid = rest[1]
        end if
        if sub = "list" then
            listed = gdash_tenants.tenant_list(p)
            if count(listed) = 0 then
                print("no tenants (" + gdash_paths.tenants_file(p) + ")")
            end if
            for each t in listed
                print(t.id + "  " + t.status + "  " + join(t.hosts, ",") + "  " + t.root)
            next
            exit(0)
        end if
        ' --- migrate (GDASH-17) ---
        if sub = "migrate" then
            ids = []
            if tid = "--all" then
                for each t in gdash_tenants.tenant_list(p)
                    ids = append(ids, t.id)
                next
            else if tid != "" then
                ids = [tid]
            else
                print to error "usage: gdash tenant migrate --all | <id>"
                exit(2)
            end if
            bad = 0
            for each r in gdash_tenants.migrate(p, ids)
                line = r.id + "  " + r.status
                if not is_unknown(r.from) then
                    line = line + "  format " + string(r.from)
                    if r.status = "migrated" then
                        line = line + " -> " + string(r.to)
                    end if
                end if
                if r.message != "" then
                    line = line + "  (" + r.message + ")"
                end if
                print(line)
                if not contains(["current", "migrated"], r.status) then
                    bad += 1
                end if
            next
            if bad > 0 then
                exit(1)
            end if
            exit(0)
        end if
        if tid = "" or not contains(["create", "suspend", "resume", "delete", "limits", "limit", "export", "import"], sub) then
            print to error "usage: gdash [--root <dir>] tenant create <id> --host <host> [--host <host>] [--base <dir>]   (the base defaults to " + gdash_paths.tenants_base(p) + ")"
            print to error "       gdash [--root <dir>] tenant list | suspend <id> | resume <id> | delete <id>"
            print to error "       gdash [--root <dir>] tenant limits <id> | limit <id> <name> <value>"
            print to error "       gdash [--root <dir>] tenant export <id> <dir> [--without-data]"
            print to error "       gdash [--root <dir>] tenant import <dir> [--as <id>] [--host <host> ...]"
            print to error "       gdash [--root <dir>] tenant delete <id> --purge --backup <export dir>"
            print to error "       gdash [--root <dir>] tenant migrate --all | <id>"
            exit(2)
        end if
        ' --- export, import, purge (GDASH-17) ---
        ' Backup, moving between servers and deletion are one directory
        ' operation. An export holds the tenant's credentials.
        if sub = "export" then
            if count(rest) < 3 then
                print to error "usage: gdash tenant export <id> <dir> [--without-data]"
                exit(2)
            end if
            ex = gdash_export.export_tenant(p, tid, rest[2], not without_data)
            if not ex.ok then
                print to error "error: " + ex.message
                exit(1)
            end if
            print("exported tenant " + tid + " to " + rest[2] + ": " + string(ex.files) + " files, " + gdash_limits.bytes_text(ex.bytes) + ", " + string(ex.datasets) + " dataset databases")
            print("  it holds the tenant's credentials: keep it as you keep /etc/gdash")
            exit(0)
        end if
        if sub = "import" then
            ' Here the second word is the export, not an id.
            im = gdash_export.import_tenant(p, tid, import_as, tenant_hosts)
            if not im.ok then
                print to error "error: " + im.message
                exit(1)
            end if
            print("imported tenant " + im.tenant + " at " + im.root)
            print("  start its scheduler:  systemctl enable --now gdash-scheduler@" + im.tenant + ".timer")
            exit(0)
        end if
        if sub = "delete" and purge then
            if purge_backup = "" then
                print to error "error: --purge removes the tenant's directory for good; name an export of it with --backup <dir>"
                exit(2)
            end if
            pg = gdash_export.purge_tenant(p, tid, purge_backup)
            if not pg.ok then
                print to error "error: " + pg.message
                exit(1)
            end if
            print("tenant " + tid + " removed from the registry, and its directory deleted: " + pg.root)
            print("  the export it can be restored from was made " + pg.made + ": " + purge_backup)
            exit(0)
        end if
        ' --- limits (GDASH-16) ---
        ' `limits` shows what governs the tenant now, defaults included, and
        ' this month's model spend; `limit` sets one in its registry entry.
        if sub = "limit" then
            if count(rest) < 4 then
                print to error "usage: gdash tenant limit <id> <name> <value>   (names: " + join(gdash_limits.limit_names(), ", ") + ")"
                exit(2)
            end if
            w = gdash_limits.set_tenant_limit(p, tid, rest[2], rest[3])
            if not w.ok then
                print to error "error: " + w.message
                exit(1)
            end if
            print("tenant " + tid + ": " + rest[2] + " set")
            exit(0)
        end if
        if sub = "limits" then
            tr = gdash_tenants.roles_for(p, tid)
            if not tr.ok then
                print to error "error: " + tr.message
                exit(1)
            end if
            lim = gdash_limits.for_root(tr.p)
            if not lim.ok then
                print to error "error: " + lim.message
                exit(1)
            end if
            for each nm in gdash_limits.limit_names()
                print(nm + "  " + gdash_limits.shown(nm, lim[nm]))
            next
            print("server refresh_children  " + string(lim.server_children))
            vol = gdash_limits.volume_check(tr.p, lim)
            avail = "unreadable"
            if not is_unknown(vol.available) then
                avail = gdash_limits.bytes_text(vol.available)
            end if
            print("server disk_reserve  " + gdash_limits.shown("disk_bytes", lim.disk_reserve) + "  (available " + avail + ")")
            split = gdash_limits.disk_split(tr.p)
            print("disk used  " + gdash_limits.bytes_text(gdash_limits.disk_used(tr.p)) + "  (datasets " + gdash_limits.bytes_text(split.tables) + ", logs of open databases " + gdash_limits.bytes_text(split.logs) + ")")
            cur = "USD"
            if lim.model_budget != "none" then
                cur = string(lim.model_budget["currency"])
            end if
            led = gdash_spend.read_ledger(tr.p, gdash_spend.this_month(), cur)
            if default(led["unreadable"], false) then
                print("model spend " + gdash_spend.this_month() + "  unreadable")
            else
                print("model spend " + gdash_spend.this_month() + "  " + money.text(led.spent, 2) + " " + led.currency + " over " + string(led.calls) + " questions")
            end if
            exit(0)
        end if
        if sub = "create" then
            made = gdash_tenants.create_tenant(p, tid, tenant_hosts, tenant_base)
            if not made.ok then
                print to error "error: " + made.message
                exit(1)
            end if
            print("created tenant " + tid + " at " + made.root)
            print("  give it a first admin:  gdash --tenant " + tid + " user add <name> --admin")
            exit(0)
        end if
        if sub = "suspend" or sub = "resume" then
            st = "suspended"
            if sub = "resume" then
                st = "active"
            end if
            w = gdash_tenants.set_tenant_status(p, tid, st)
            if not w.ok then
                print to error "error: " + w.message
                exit(1)
            end if
            print("tenant " + tid + " is " + st)
            exit(0)
        end if
        gone = gdash_tenants.remove_tenant(p, tid)
        if not gone.ok then
            print to error "error: " + gone.message
            exit(1)
        end if
        print("tenant " + tid + " removed from the registry and unreachable")
        print("  its directory is kept: " + gone.root)
        print("  remove it yourself once you are sure nothing in it is wanted")
        exit(0)
    end if

    ' Every other verb, for one tenant: its root, from the registry. An
    ' operator may act on a suspended tenant; only requests are refused.
    if tenant_id != "" then
        tr = gdash_tenants.roles_for(p, tenant_id)
        if not tr.ok then
            print to error "error: " + tr.message
            exit(2)
        end if
        p = tr.p
    end if

    ' --- a source, checked ------------------------------------------------
    '
    ' The shape `auth check` established: connect, ask the smallest possible
    ' question, and say what came back. Without it the first evidence that a
    ' driver is missing is a refresh failing at 3am with a SQLSTATE.
    '
    ' It prints NO CONNECTION STRING. That string carries PWD=.
    if verb = "source" then
        sub = ""
        if count(rest) > 0 then
            sub = rest[0]
        end if
        if sub != "check" then
            print to error "usage: gdash --root <dir> source check [profile]"
            exit(2)
        end if
        profiles = gdash_refresh.load_profiles(p)
        have = sort(keys(profiles))
        if count(rest) < 2 then
            if count(have) = 0 then
                print("no connection profiles in " + gdash_paths.connections_file(p))
                exit(0)
            end if
            j = 0
            while j < count(have)
                print(have[j] + "  kind: " + string(default(profiles[have[j]]["kind"], "(none)")))
                j += 1
            end while
            print("")
            print("give a profile to test it: gdash source check <profile>")
            exit(0)
        end if
        pname = rest[1]
        prof = profiles[pname]
        if is_unknown(prof) then
            print to error "no connection profile named '" + pname + "'"
            print to error "profiles are defined in " + gdash_paths.connections_file(p)
            exit(1)
        end if
        kind = string(default(prof["kind"], ""))
        print(pname + ": kind " + kind)
        if kind != "odbc" then
            print("  only 'odbc' profiles can be checked from here; a '" + kind + "' profile is exercised by a refresh")
            exit(0)
        end if
        drivers = gdash_source_odbc.describe_drivers()
        print("  drivers this host can load: " + join(drivers, ", "))
        dsns = gdash_source_odbc.describe_sources()
        if count(dsns) > 0 then
            print("  configured DSNs: " + join(dsns, ", "))
        else
            print("  configured DSNs: none -- name a Driver= in the connection string")
        end if
        got = gdash_source_odbc.fetch(prof, "select 1 as probe", 0)
        if not got.ok then
            print to error "  FAILED: " + got.message
            exit(1)
        end if
        print("  connected, and a trivial query answered " + string(count(got.rows)) + " row(s)")
        print("  values arrive as: " + type(got.rows[0][0]) + " (money depends on this being text)")
        exit(0)
    end if

    ' --- the auth configuration -------------------------------------------
    '
    ' Without this, the first evidence that a group strategy is wrong is a
    ' dashboard refusing everyone while the log shows successful logins
    ' (finding G5-4). It prints what it resolved and never a password.
    if verb = "auth" then
        sub = ""
        if count(rest) > 0 then
            sub = rest[0]
        end if
        if sub != "check" then
            print to error "usage: gdash --root <dir> auth check [username]"
            exit(2)
        end if
        cfg = gdash_authcfg.load_config(p)
        if not cfg.ok then
            print to error "the auth configuration is not usable:"
            j = 0
            while j < count(cfg.errors)
                print to error "error: " + cfg.errors[j]
                j += 1
            end while
            print to error "local accounts still work; the directory is not consulted until this is fixed"
            exit(1)
        end if
        if not gdash_authcfg.has_directory(cfg.config) then
            print("auth: local accounts only (no directory configured in " + gdash_paths.auth_file(p) + ")")
            exit(0)
        end if
        d = cfg.config["directory"]
        print("auth: local accounts, then " + string(default(d["name"], "directory")) + " (" + string(d["host"]) + ", " + string(d["security"]) + ")")
        if count(rest) < 2 then
            print("give a username to test the directory end to end: gdash auth check <username>")
            exit(0)
        end if
        who = rest[1]
        ' A local account of the same name would shadow the directory, and an
        ' operator checking the directory deserves to be told rather than left
        ' wondering why their change had no effect.
        loaded_users = gdash_users.load_users(p)
        if loaded_users.ok and not is_unknown(gdash_users.lookup(loaded_users.db, who)) then
            print("NOTE: '" + who + "' is also a LOCAL account, and local is consulted first, so the directory below is not what signs them in")
        end if
        told = gdash_auth_ldap.explain(gdash_auth_ldap.directory_ctx(d, gdash_auth_ldap.live_directory()), who)
        j = 0
        while j < count(told.steps)
            print("  " + told.steps[j])
            j += 1
        end while
        if not told.ok then
            exit(1)
        end if
        print("  dn: " + told.dn)
        print("  email: " + told.email)
        print("  raw group values: " + join(told.raw, " | "))
        print("  groups gdash would use: " + join(told.groups, ", "))
        if count(told.groups) = 0 then
            print to error "no groups resolved: every dashboard gated on a group would refuse this user"
            exit(1)
        end if
        admin_now = gdash_auth_ldap.is_admin(d, told.groups)
        if admin_now then
            print("  and this user is a gdash administrator (admin_groups)")
        end if
        exit(0)
    end if

    ' --- accounts ---------------------------------------------------------
    if verb = "user" then
        opt_admin = false
        opt_email = ""
        opt_groups = ""
        k = 0
        while k < count(args)
            if args[k] = "--admin" then
                opt_admin = true
            end if
            if args[k] = "--email" and k + 1 < count(args) then
                opt_email = args[k + 1]
            end if
            if args[k] = "--groups" and k + 1 < count(args) then
                opt_groups = args[k + 1]
            end if
            k += 1
        end while

        loaded_users = gdash_users.load_users(p)
        if not loaded_users.ok then
            print to error loaded_users.message
            exit(1)
        end if
        db = loaded_users.db

        sub = ""
        if count(rest) > 0 then
            sub = rest[0]
        end if
        who = ""
        if count(rest) > 1 then
            who = rest[1]
        end if

        if sub = "list" then
            have = gdash_users.names(db)
            if count(have) = 0 then
                print("no users yet -- create the first with: gdash user add <name> --admin")
                exit(0)
            end if
            j = 0
            while j < count(have)
                u = gdash_users.lookup(db, have[j])
                marks = []
                if default(u["admin"], false) = true then
                    marks = concat(marks, ["admin"])
                end if
                if default(u["disabled"], false) = true then
                    marks = concat(marks, ["disabled"])
                end if
                tail = ""
                if count(marks) > 0 then
                    tail = " [" + join(marks, ", ") + "]"
                end if
                print(have[j] + "  groups: " + join(gdash_users.groups_of(u), ",") + tail)
                j += 1
            end while
            exit(0)
        end if

        if who = "" then
            print to error "which user?"
            exit(2)
        end if
        existing = gdash_users.lookup(db, who)

        if sub = "add" or sub = "passwd" then
            if sub = "add" and not is_unknown(existing) then
                print to error "user '" + who + "' already exists; use passwd or groups"
                exit(1)
            end if
            if sub = "passwd" and is_unknown(existing) then
                print to error "no such user: " + who
                exit(1)
            end if
            pw = input("password for " + who + ": ")
            again = input("again: ")
            if pw != again then
                print to error "those did not match; nothing was changed"
                exit(1)
            end if
            if trim(pw) = "" then
                print to error "an empty password is not a password"
                exit(1)
            end if
            groups = []
            email = opt_email
            admin = opt_admin
            disabled = false
            if not is_unknown(existing) then
                groups = gdash_users.groups_of(existing)
                if email = "" then
                    email = gdash_users.email_of(existing)
                end if
                if sub = "passwd" then
                    admin = default(existing["admin"], false) = true
                    disabled = default(existing["disabled"], false) = true
                end if
            end if
            if opt_groups != "" then
                groups = split(opt_groups, ",")
            end if
            db = gdash_users.upsert(db, who, password_hash(pw), email, groups, admin, disabled)
            if not gdash_users.save(p, db) then
                print to error "could not write the user file"
                exit(1)
            end if
            print("ok: " + who)
            exit(0)
        end if

        if is_unknown(existing) then
            print to error "no such user: " + who
            exit(1)
        end if

        if sub = "groups" then
            g = []
            if count(rest) > 2 then
                g = split(rest[2], ",")
            end if
            db = gdash_users.upsert(db, who, "", gdash_users.email_of(existing), g, default(existing["admin"], false) = true, default(existing["disabled"], false) = true)
        else if sub = "disable" then
            db = gdash_users.upsert(db, who, "", gdash_users.email_of(existing), gdash_users.groups_of(existing), default(existing["admin"], false) = true, true)
        else if sub = "enable" then
            db = gdash_users.upsert(db, who, "", gdash_users.email_of(existing), gdash_users.groups_of(existing), default(existing["admin"], false) = true, false)
        else if sub = "remove" then
            db = gdash_users.drop_user(db, who)
        else
            print to error "unknown user command: " + sub
            exit(2)
        end if

        if not gdash_users.save(p, db) then
            print to error "could not write the user file"
            exit(1)
        end if
        print("ok: " + who)
        exit(0)
    end if

    if verb = "" then
        ' ALL of them, grouped by what somebody is trying to do. The old text
        ' named five verbs of eight and left out every one a person needs to
        ' give themselves a login -- so the first thing a new operator had to
        ' do was the one thing the help did not mention.
        print to error "usage: gdash [--root <dir>] <command> [...]"
        print to error ""
        print to error "  dashboards"
        print to error "    list                                  what dashboards exist, and how fresh"
        print to error "    validate  <dashboard>                 check a record without running it"
        print to error "    refresh   <dashboard> [dataset] [--draft]   pull data now"
        print to error "    schedule                              one refresh pass over every published dashboard"
        print to error "    ask       <dashboard> \"<question>\"    ask the staged data a question in English"
        print to error "                [--promote <visual>] [--model <profile>]"
        print to error ""
        print to error "  versions"
        print to error "    publish   <dashboard>                 make the draft the version people see"
        print to error "    snapshots <dashboard>                 list published versions"
        print to error "    rollback  <dashboard> [snapshot]      go back to one"
        print to error "    diff      <dashboard> [from] [to]     what changed between two"
        print to error ""
        print to error "  people"
        print to error "    user list"
        print to error "    user add    <name> [--admin] [--email E] [--groups a,b]"
        print to error "    user passwd <name>                    password is read from stdin, never argv"
        print to error "    user groups <name> a,b"
        print to error "    user disable|enable|remove <name>"
        print to error ""
        print to error "  checking a configuration before it fails at 3am"
        print to error "    source check [profile]                connect, and say what answered"
        print to error "    auth   check [username]               the same for the directory"
        print to error ""
        print to error "  version                                 which gdash release this is"
        print to error ""
        print to error "  --root <dir> runs against a directory tree instead of the installed"
        print to error "  FHS paths; it is how gdash is developed and tested."
        exit(2)
    end if

    ' One pass, then exit. A cron entry and gdash_scheduler.bas are the same
    ' code path; there is no server-side timer to hang either on (finding
    ' G2-1).
    if verb = "schedule" then
        result = gdash_refresh.pass(p)
        j = 0
        while j < count(result.notes)
            print(result.notes[j])
            j += 1
        end while
        print("schedule: " + string(result.checked) + " checked, " + string(result.refreshed) + " refreshed, " + string(result.unchanged) + " unchanged, " + string(result.failed) + " failed, " + string(result.deferred) + " deferred, " + string(result.swept) + " sessions swept")
        if result.failed > 0 then
            exit(1)
        end if
        exit(0)
    end if

    ' --- what is here ------------------------------------------------------
    '
    ' gdash had no way to answer "what dashboards do I have?". Every other verb
    ' takes a name, the server's root page said "open /d/<dashboard>" without
    ' saying which, and the only way to find out was to list a directory --
    ' which means knowing where the state directory is, which is the thing the
    ' resolver exists to stop people needing to know.
    if verb = "list" then
        names = gdash_refresh.dashboards(p)
        if count(names) = 0 then
            print("no dashboards in " + gdash_paths.dashboards_dir(p))
            print("a dashboard is a directory there with a draft.json in it")
            exit(0)
        end if
        k = 0
        while k < count(names)
            nm = names[k]
            pub = gdash_paths.publication(p, nm)
            state = "draft only"
            if pub.published then
                state = "published " + pub.snapshot
            end if
            loaded = gdash_record.load_file(pub.record_file)
            if not loaded.ok then
                ' A record that does not load is the most important thing on
                ' this list, so it says so instead of being skipped.
                print(nm + "  " + state + "  -- DOES NOT VALIDATE: " + join(loaded.errors, "; "))
            else
                dsn = keys(loaded.record["datasets"])
                ' The OLDEST dataset, not the newest: a dashboard is only as
                ' current as its stalest part, and a line reporting the
                ' freshest would be reassuring and wrong. Compared as epochs
                ' and formatted once at the end -- comparing the formatted
                ' strings happens to work while the format is ISO and stops
                ' working silently the day it is not.
                oldest_at = 0
                any_never = false
                m = 0
                while m < count(dsn)
                    st = gdash_sched.read_state(gdash_paths.dataset_state(p, nm, pub.mode, dsn[m]))
                    at = number(default(st.last_success, 0))
                    if at = 0 then
                        any_never = true
                    else if oldest_at = 0 or at < oldest_at then
                        oldest_at = at
                    end if
                    m += 1
                end while
                if count(dsn) = 0 then
                    oldest = "no datasets"
                else if any_never then
                    oldest = "never refreshed"
                else
                    oldest = "data as of " + gdash_format.when(oldest_at)
                end if
                print(nm + "  " + state + "  " + string(count(dsn)) + " dataset(s), " + oldest)
            end if
            k += 1
        end while
        exit(0)
    end if

    ' The verb is checked BEFORE the dashboard name is demanded. Every verb
    ' below takes a dashboard, so an unrecognised one used to be answered with
    ' "which dashboard?" -- which asks the reader for the wrong thing and does
    ' not mention that the word they typed is not a command.
    if not contains(["validate", "refresh", "ask", "publish", "rollback", "snapshots", "diff"], verb) then
        print to error "unknown command: " + verb
        print to error "known commands: list validate refresh ask schedule publish snapshots rollback diff user source auth version"
        print to error "run gdash --help for what each one takes"
        exit(2)
    end if

    if count(rest) < 1 then
        print to error "which dashboard? -- " + verb + " takes the name of one"
        print to error "run gdash --help for what each command takes"
        exit(2)
    end if
    name = rest[0]

    ' --- the §7 lifecycle. These run before the draft is loaded, because
    ' publish must be able to REFUSE an invalid draft and say why, and the
    ' other three do not read the draft at all. ---

    if verb = "publish" then
        r = gdash_publish.publish(p, name)
        if not r.ok then
            print to error r.message
            j = 0
            while j < count(r.errors)
                print to error "error: " + r.errors[j]
                j += 1
            end while
            for each nt in default(r.notes, [])
                print to error "note: " + nt
            next
            exit(1)
        end if
        print("published " + name + " as " + r.snapshot)
        for each nt in default(r.notes, [])
            print("note: " + nt)
        next

        ' PUBLISHED AND EMPTY IS A REAL STATE, AND IT USED TO BE A SILENT ONE.
        '
        ' Draft and published data never share a directory (design §7), so a
        ' dashboard whose draft is full of data is, the moment it is published,
        ' a dashboard with none -- every visual reads "No data yet" for every
        ' viewer until something refreshes the published copy. The natural
        ' first-run sequence is validate, refresh, publish, and it ends with a
        ' broken-looking dashboard.
        '
        ' Whether publish should CARRY the draft's data across is a design
        ' question and not the CLI's to answer: §7 authorises copying the
        ' record and is silent on the data. What the CLI can do is stop the
        ' state being a surprise, and name the one command that fixes it.
        pubmode = gdash_paths.publication(p, name)
        loaded_pub = gdash_record.load_file(pubmode.record_file)
        if loaded_pub.ok then
            dsn = keys(loaded_pub.record["datasets"])
            pubdb = gdash_paths.stage_db(p, name, "published")
            empty = 0
            m = 0
            while m < count(dsn)
                if not gdash_store.has_dataset(pubdb, dsn[m]) then
                    empty += 1
                end if
                m += 1
            end while
            if empty > 0 then
                print("")
                print("note: the published copy has no data yet (" + string(empty) + " of " + string(count(dsn)) + " dataset(s)).")
                print("      published and draft data are kept apart, so publishing does not carry")
                print("      the draft's data across. Viewers will see \"No data yet\" until this runs:")
                print("")
                print("        gdash refresh " + name)
            end if
        end if
        exit(0)
    end if

    if verb = "rollback" then
        target = ""
        if count(rest) > 1 then
            target = rest[1]
        end if
        r = gdash_publish.rollback(p, name, target)
        if not r.ok then
            print to error r.message
            exit(1)
        end if
        print("rolled " + name + " back to " + r.snapshot)
        exit(0)
    end if

    if verb = "snapshots" then
        have = gdash_publish.snapshots(p, name)
        if count(have) = 0 then
            print(name + " has never been published")
            exit(0)
        end if
        at = gdash_paths.read_pointer(p, name)
        j = 0
        while j < count(have)
            mark = "  "
            if have[j] = at then
                mark = "* "
            end if
            print(mark + have[j])
            j += 1
        end while
        exit(0)
    end if

    if verb = "diff" then
        have = gdash_publish.snapshots(p, name)
        if count(have) < 1 then
            print to error name + " has no snapshots to compare"
            exit(1)
        end if
        ' Default: the version now in force against the one before it -- the
        ' question design §7 poses, which is what changed since last time.
        to_leaf = gdash_paths.read_pointer(p, name)
        if to_leaf = "" then
            to_leaf = have[count(have) - 1]
        end if
        from_leaf = ""
        k = 0
        while k < count(have)
            if have[k] = to_leaf and k > 0 then
                from_leaf = have[k - 1]
            end if
            k += 1
        end while
        if count(rest) > 1 then
            from_leaf = rest[1]
        end if
        if count(rest) > 2 then
            to_leaf = rest[2]
        end if
        if from_leaf = "" then
            print to error name + " has only one snapshot; there is nothing to compare it with"
            exit(1)
        end if
        a = gdash_publish.snapshot_text(p, name, from_leaf)
        if is_unknown(a) then
            print to error "no such snapshot: " + from_leaf
            exit(1)
        end if
        b = gdash_publish.snapshot_text(p, name, to_leaf)
        if is_unknown(b) then
            print to error "no such snapshot: " + to_leaf
            exit(1)
        end if
        body = gdash_diff.unified(string(a), string(b), from_leaf, to_leaf, 3)
        if body = "" then
            print(from_leaf + " and " + to_leaf + " are identical")
            exit(0)
        end if
        print(body)
        exit(0)
    end if

    loaded = gdash_record.load_file(gdash_paths.record_file(p, name))

    if verb = "validate" then
        if loaded.ok then
            ' The record is sound; now its visuals against the draft's staged
            ' data (GDASH-21), which is what publish will check too.
            chk = gdash_channels.check_channels(loaded.record, gdash_paths.stage_db(p, name, "draft"))
            for each w in chk.warnings
                print("warning: " + w)
            next
            for each u in chk.unchecked
                print("not checked: " + u)
            next
            if count(chk.errors) > 0 then
                for each er in chk.errors
                    print to error "error: " + er
                next
                exit(1)
            end if
            print("ok: " + name + " validates")
            exit(0)
        end if
        j = 0
        while j < count(loaded.errors)
            print to error "error: " + loaded.errors[j]
            j += 1
        end while
        exit(1)
    end if

    if verb = "refresh" then
        ' Refresh what the dashboard serves, not what it is being edited into.
        target = gdash_paths.publication(p, name)
        if force_draft then
            target = { mode: "draft", record_file: gdash_paths.record_file(p, name), published: false, snapshot: "" }
        end if
        loaded = gdash_record.load_file(target.record_file)
        if not loaded.ok then
            ' A dashboard validates completely before any source database is
            ' contacted (design §1).
            j = 0
            while j < count(loaded.errors)
                print to error "error: " + loaded.errors[j]
                j += 1
            end while
            exit(1)
        end if
        rec = loaded.record
        profiles = gdash_refresh.load_profiles(p)

        targets = keys(rec["datasets"])
        if count(rest) > 1 then
            targets = [rest[1]]
        end if

        ' THE WHOLE DASHBOARD IS ONE REFRESH (G57): staged together, swapped
        ' in one transaction, one version. Naming a dataset refreshes that
        ' one alone, which is what an author fixing one query wants.
        if count(rest) <= 1 then
            for each dn in targets
                if is_unknown(profiles[rec["datasets"][dn]["profile"]]) then
                    print to error "no connection profile named '" + string(rec["datasets"][dn]["profile"]) + "'"
                    print to error "  dataset '" + dn + "' of dashboard '" + name + "' asks for it"
                    print to error "  profiles are defined in " + gdash_paths.connections_file(p)
                    print to error "  `gdash source check` lists the ones that are"
                    exit(1)
                end if
            next
            u = gdash_refresh.run_together(p, name, target.mode, rec, targets, profiles, "manual")
            if not u.ok then
                print to error "refresh failed: " + u.message
                exit(1)
            end if
            if u.deferred then
                print(u.message)
                exit(0)
            end if
            for each dn in sort(u.unchanged)
                print("unchanged " + name + "." + dn + " (" + string(u.rows[dn]) + " rows, version " + string(u.version) + " stands)")
            next
            for each dn in sort(u.refreshed)
                print("refreshed " + name + "." + dn + " -> version " + string(u.version))
            next
            exit(0)
        end if

        j = 0
        while j < count(targets)
            dn = targets[j]
            ds = rec["datasets"][dn]
            if is_unknown(ds) then
                print to error "no such dataset: " + dn
                exit(1)
            end if
            prof = profiles[ds["profile"]]
            if is_unknown(prof) then
                ' NAME THE FILE. A record referring to a profile that is not
                ' configured is the first wall a new operator hits, and the
                ' message used to stop at "no profile named X" -- true, and no
                ' help at all to somebody who does not yet know that profiles
                ' live in a file, let alone which one.
                print to error "no connection profile named '" + string(ds["profile"]) + "'"
                print to error "  dataset '" + dn + "' of dashboard '" + name + "' asks for it"
                print to error "  profiles are defined in " + gdash_paths.connections_file(p)
                print to error "  `gdash source check` lists the ones that are"
                exit(1)
            end if
            r = gdash_refresh.run(p, name, target.mode, rec, dn, prof, "manual")
            if not r.ok then
                print to error "refresh failed: " + r.message
                exit(1)
            end if
            if default(r["deferred"], false) then
                print(r.message)
            else if r.unchanged then
                print("unchanged " + name + "." + dn + " (" + string(r.rows) + " rows, version " + string(r.version) + " stands)")
            else
                print("refreshed " + name + "." + dn + " -> version " + string(r.version))
            end if
            j += 1
        end while
        exit(0)
    end if

    ' --- asking the data a question ----------------------------------------
    '
    ' WHAT COMES BACK IS A DRAFT, NOT AN ANSWER. The generated SQL, what the
    ' numbers in it mean in the columns\' own units, when the data was last
    ' refreshed, and the rows -- for a person who can read SQL to look at
    ' before any of it becomes a dashboard. `--promote` is the second step, and
    ' it is deliberately a separate one.
    '
    ' It reads the DRAFT record, because promotion edits the draft record: a
    ' published dashboard is unchanged until somebody publishes again.
    if verb = "ask" then
        if not loaded.ok then
            j = 0
            while j < count(loaded.errors)
                print to error "error: " + loaded.errors[j]
                j += 1
            end while
            exit(1)
        end if
        ' Everything after the dashboard name is the question, joined back
        ' together -- a shell that split it on spaces has not changed what was
        ' asked, and requiring quotes to be right is a bad first experience.
        qwords = []
        j = 1
        while j < count(rest)
            qwords = concat(qwords, [rest[j]])
            j += 1
        end while
        question = join(qwords, " ")
        if trim(question) = "" then
            print to error "usage: gdash ask " + name + " \"<question>\" [--promote <visual>]"
            exit(2)
        end if

        prof = gdash_ask.model_profile(p, model_named)
        if not prof.ok then
            print to error prof.message
            exit(1)
        end if

        draft = gdash_ask.ask(p, name, "draft", loaded.record, question, gdash_ask.live_model(prof.profile), {})

        if not draft.ok then
            print to error "no answer: " + draft.message
            if count(draft.candidates) > 0 then
                print to error "  it could mean:"
                j = 0
                while j < count(draft.candidates)
                    print to error "    " + string(draft.candidates[j])
                    j += 1
                end while
            end if
            if draft.sql != "" then
                print to error "  the query it wrote:"
                print to error "    " + draft.sql
            end if
            j = 0
            while j < count(draft.problems)
                print to error "    " + string(draft.problems[j])
                j += 1
            end while
            exit(1)
        end if

        print("question: " + draft.question)
        print("")
        print(draft.sql)
        print("")
        j = 0
        while j < count(draft.as_of)
            print("  " + draft.as_of[j].dataset + ": data as of " + draft.as_of[j].text)
            j += 1
        end while
        ' Whether the model was told which currency each money column holds.
        ' Money is stored as money (GDASH-20), so there is no unit to misread,
        ' but a model not told the currency can still write a number in the
        ' wrong one.
        if not draft.units_told then
            print("")
            print("  NOTE: the installed nlq library is too old to be told what the money")
            print("        columns hold, so the model wrote this query without knowing their")
            print("        currencies. Check the numbers below with care.")
        end if
        if count(draft.notes) > 0 then
            print("")
            print("  check the numbers in that query:")
            j = 0
            while j < count(draft.notes)
                n = draft.notes[j]
                print("    " + n.column + " " + n.literal + " means " + n.means)
                j += 1
            end while
        end if
        print("")
        if count(draft.rows) = 0 then
            print("  no rows")
        else
            ' `nlq.settle` gives THE answer -- the first column of the first
            ' row -- which is the right shape for "how many" and the wrong one
            ' for "by region". So a single-row single-column result prints as a
            ' figure and everything else prints as rows: a person promoting
            ' this to a chart needs to see the shape, not a corner of it.
            cols = keys(draft.rows[0])
            if count(draft.rows) = 1 and count(cols) = 1 then
                print("  " + string(draft.answer.column) + ": " + string(draft.answer.value))
            else
                print("  " + join(cols, " | "))
                j = 0
                while j < count(draft.rows) and j < 20
                    cells = []
                    k = 0
                    while k < count(cols)
                        cells = concat(cells, [string(draft.rows[j][cols[k]])])
                        k += 1
                    end while
                    print("  " + join(cells, " | "))
                    j += 1
                end while
                if count(draft.rows) > 20 then
                    print("  ... " + string(count(draft.rows) - 20) + " more row(s)")
                end if
            end if
        end if

        if trim(promote_as) = "" then
            print("")
            print("promote it with: gdash ask " + name + " \"" + draft.question + "\" --promote <visual-name>")
            exit(0)
        end if

        vis = gdash_ask.draft_visual(draft, loaded.record, draft.scaled)
        done = gdash_ask.promote(p, name, promote_as, vis)
        if not done.ok then
            print to error done.message
            exit(1)
        end if
        print("")
        print(done.message + " on dashboard " + name + ", as a " + string(vis.encoding["mark"]) + " over dataset " + vis.dataset)
        print("  gdash validate " + name + "   to check it")
        print("  gdash publish  " + name + "   when people should see it")
        exit(0)
    end if

    ' Naming the alternatives, because a bare refusal makes the reader go
    ' looking for a manual that does not exist yet.
    print to error "unknown command: " + verb
    print to error "known commands: list validate refresh ask schedule publish snapshots rollback diff user source auth version"
    print to error "run gdash --help for what each one takes"
    exit(2)
end program
