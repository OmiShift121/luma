# Sample Healthcheck reports in SQLite

This optional Linux x86-64 program reads a local `health.json` and saves
the counts in SQLite. The watcher and HTTP reader run independently of the
database. To use just the latest report, skip this project.

## Try it

Use the full Luma compiler 0.10.10 or later, Git, a C linker and SQLite
development files. On Ubuntu install `git build-essential libsqlite3-dev sqlite3`.
The SQLite CLI is only for inspecting the database. Keep the parent
`src` directory alongside this project for the shared snapshot parser.

Start the [HTTP demo](../README.md#serve-a-health-report). From
`examples/healthcheck` in the same shell, run

```sh
(cd history && luma install --locked && luma build --release)
history/build/release/health-history "$demo/reports" "$demo/history.db" --keep 100
sqlite3 "$demo/history.db" 'SELECT at_ms, total, failed FROM health_samples ORDER BY at_ms DESC LIMIT 5'
```

The first command restores [sqlite 0.2.0](https://github.com/luma-lang/library/tree/0d2638d980882664dd64733ca8ceaef738aecb2c/database/sqlite)
from the committed lockfile. With the cache populated, use
`luma install --locked --offline` to verify it without a network connection.

For continuous sampling, use

```sh
history/build/release/health-history "$demo/reports" "$demo/history.db" \
  --keep 100 --poll-ms 100 --stop-file "$demo/stop" &
```

## What gets stored

- The first transaction creates schema version 1. Each transaction records
  the published time and counts and keeps the newest N rows. The version
  check, insert and retention change succeed or roll back together. A
  different schema version rejects the write. Use a dedicated database in
  a private directory.
- A publication timestamp identifies a sample. Reading the same timestamp
  again leaves the original row unchanged. The sampler can miss updates
  between polls, during a lock or while stopped. It can import an older
  snapshot, but rejects a timestamp in the future.
- `--keep` accepts 1 to 1000000 rows and defaults to 10000. The limit
  counts rows, not bytes. SQLite can retain space for future inserts.
- Without `--poll-ms` the command exits with 0 after a successful transaction,
  1 on a missing or invalid report or database error, and 2 for usage errors.
  In polling mode (1 to 86400000 ms), it logs a change in error state,
  retries on the next poll and stops when the optional stop file appears.

See the [systemd instructions](../README.md#install-as-a-user-service)
for a persistent setup.
