// Receives bug reports from the app: a Cloudflare Worker with a D1 database bound as DB (schema.sql).
//
//   POST /report {"device", "build", "model", "ios", "kind": "crash" | "manual", "note", "log",
//                 "pictures": [JPEGs in Base64]}
//     -> {"ok": true, "id"} or {"ok": false, "reason": "bad" | "slow" | "full" | "error"}
//   GET /report/<key>           -> the report's log
//   GET /report/<key>/<number>  -> one of its pictures, from 0
//
// "device" is a random number the app made for itself. "key" is a long random one, found only in the
// database, so nobody else can read a report. Source: tools/report-worker in the app's repository.

const DEVICE = /^[0-9a-f]{32}$/;
const PICTURE = /^\/9j\/[A-Za-z0-9+/]+=*$/;
const LARGEST_BODY = 4_000_000;
const LARGEST_LOG = 450_000;
const LARGEST_PICTURE = 700_000;
const PICTURES = 3;
const WAIT = 60_000;
const DAY = 86_400_000;
const REPORTS_A_DAY = 300;
const KEPT_REPORTS = 180;
const KEPT_DAYS = 60;

const answer = (body, status = 200) => Response.json(body, { status });
const text = (value, length) => (typeof value === "string" ? value.slice(0, length) : "");

async function receive(request, db) {
  if (Number(request.headers.get("content-length") ?? Infinity) > LARGEST_BODY) {
    return answer({ ok: false, reason: "bad" }, 413);
  }
  const body = await request.json().catch(() => null);
  const device = text(body?.device, 33);
  // The end of a log tells what went wrong.
  const log = typeof body?.log === "string" ? body.log.slice(-LARGEST_LOG) : "";
  const pictures = Array.isArray(body?.pictures) ? body.pictures : [];
  const fine = (picture) =>
    typeof picture === "string" && picture.length <= LARGEST_PICTURE && PICTURE.test(picture);
  if (!DEVICE.test(device) || !log || pictures.length > PICTURES || !pictures.every(fine)) {
    return answer({ ok: false, reason: "bad" }, 400);
  }
  const now = Date.now();
  const [last, today] = await db.batch([
    db.prepare("SELECT MAX(at) AS at FROM reports WHERE device = ?").bind(device),
    db.prepare("SELECT COUNT(*) AS n FROM reports WHERE at > ?").bind(now - DAY),
  ]);
  if (now - (last.results[0].at ?? 0) < WAIT) {
    return answer({ ok: false, reason: "slow" }, 429);
  }
  if (today.results[0].n >= REPORTS_A_DAY) {
    return answer({ ok: false, reason: "full" }, 429);
  }
  const added = await db
    .prepare("INSERT INTO reports (key, at, device, build, model, ios, kind, note, log) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
    .bind(crypto.randomUUID(), now, device, text(body.build, 16), text(body.model, 40), text(body.ios, 16),
          body.kind === "crash" ? "crash" : "manual", text(body.note, 2000), log)
    .run();
  const id = added.meta.last_row_id;
  await db.batch([
    ...pictures.map((picture, number) =>
      db.prepare("INSERT INTO pictures (report, number, data) VALUES (?, ?, ?)").bind(id, number, picture)),
    db.prepare("DELETE FROM reports WHERE at < ? OR id <= ?").bind(now - KEPT_DAYS * DAY, id - KEPT_REPORTS),
    db.prepare("DELETE FROM pictures WHERE report NOT IN (SELECT id FROM reports)"),
  ]);
  return answer({ ok: true, id });
}

async function read(path, db) {
  const [, key, number] = path.match(/^\/report\/([0-9a-f-]{36})(?:\/(\d))?$/) ?? [];
  if (!key) {
    return answer({ ok: false }, 404);
  }
  const headers = { "cache-control": "no-store", "x-content-type-options": "nosniff" };
  if (number === undefined) {
    const log = await db.prepare("SELECT log FROM reports WHERE key = ?").bind(key).first("log");
    return log === null ? answer({ ok: false }, 404)
      : new Response(log, { headers: { ...headers, "content-type": "text/plain; charset=utf-8" } });
  }
  const data = await db
    .prepare("SELECT data FROM pictures JOIN reports ON id = report WHERE key = ? AND number = ?")
    .bind(key, Number(number)).first("data");
  return data === null ? answer({ ok: false }, 404)
    : new Response(Uint8Array.from(atob(data), (c) => c.charCodeAt(0)),
                   { headers: { ...headers, "content-type": "image/jpeg" } });
}

export default {
  async fetch(request, env) {
    const path = new URL(request.url).pathname;
    try {
      if (request.method === "POST" && path === "/report") {
        return await receive(request, env.DB);
      }
      return request.method === "GET" ? await read(path, env.DB) : answer({ ok: false }, 404);
    } catch (error) {
      console.error(error);
      return answer({ ok: false, reason: "error" }, 500);
    }
  },
};
