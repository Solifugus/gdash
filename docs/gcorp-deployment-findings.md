# gCorp deployment compatibility findings

Date: 2026-11-16. Baseline: `060a93f28e236739cf8b6f9e96ba1aae10fc83ad`.

The gCorp server build of gBASIC includes G-SQL, HTTP/TLS, cryptography, and
password hashing while excluding optional SQL connectors. Running the gDash
suite exposed a stale namespace probe: it loaded SQLite even though
`gdash_store` and the application now use G-SQL. The application suites passed,
including the live HTTP end-to-end checks; the audit failed before checking
any namespaces. The probe now loads G-SQL, retaining the same collision checks
and refusal behavior. This changes test coverage to the actual store module;
it adds no SQLite requirement to the product.

The README also retained the old TLS refusal claim. Current server code and
the operations guide support native TLS, reject half-configured credentials,
and check the resulting listener's TLS flag. The README now matches them.

No application behavior, data format, authentication, or pricing was changed.
gCorp integration uses separate single-tenant roots and operating-system
accounts; the shared multi-tenant mode remains available for its existing uses.
