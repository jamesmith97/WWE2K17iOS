# Bug reports

The Cloudflare Worker behind **แจ้งบัค** in the launcher. It keeps the newest 180 reports for up to 60 days.

- Worker `wwe2k17-reports`, with the D1 database `wwe2k17-reports` bound as `DB`. The app's copy of its address is `kServer` in [reports.mm](../../ios-app/reports.mm).
- To set up another one, create the database from [schema.sql](schema.sql), then deploy [worker.js](worker.js) with that binding.
- List the reports in the database's console in the Cloudflare dashboard: `SELECT id, datetime(at / 1000, 'unixepoch', '+7 hours') AS time, build, model, ios, kind, note, key FROM reports ORDER BY id DESC;` Then open `/report/<key>` on the Worker for the log, and `/report/<key>/0` for the first picture. Whoever has that address can read the report.
