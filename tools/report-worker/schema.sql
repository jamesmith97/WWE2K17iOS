CREATE TABLE IF NOT EXISTS reports (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  key TEXT NOT NULL,
  at INTEGER NOT NULL,
  device TEXT NOT NULL,
  build TEXT,
  model TEXT,
  ios TEXT,
  kind TEXT,
  note TEXT,
  log TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS reports_key ON reports (key);
CREATE INDEX IF NOT EXISTS reports_device ON reports (device, at);
CREATE INDEX IF NOT EXISTS reports_at ON reports (at);

-- JPEGs in Base64.
CREATE TABLE IF NOT EXISTS pictures (
  report INTEGER NOT NULL,
  number INTEGER NOT NULL,
  data TEXT NOT NULL,
  PRIMARY KEY (report, number)
);
