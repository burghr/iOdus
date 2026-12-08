-- One report for each install, game and runtime. A new report replaces the old one.
CREATE TABLE reports (
  id INTEGER PRIMARY KEY,
  product_id TEXT NOT NULL,
  install_id TEXT NOT NULL,
  score INTEGER NOT NULL CHECK (score BETWEEN 1 AND 5),
  runtime TEXT NOT NULL,
  iodus_version TEXT NOT NULL,
  recipe_version INTEGER,
  mac_chip TEXT,
  macos TEXT,
  notes TEXT,
  status TEXT NOT NULL DEFAULT 'approved' CHECK (status IN ('approved', 'pending', 'rejected')),
  created_at TEXT NOT NULL DEFAULT (datetime('now')),
  UNIQUE (product_id, install_id, runtime)
);
CREATE INDEX reports_game ON reports (product_id, status);

-- The last summary that the cron trigger made, as JSON. It has one row.
CREATE TABLE summary (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  json TEXT NOT NULL
);
