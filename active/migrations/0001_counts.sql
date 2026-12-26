-- start is the period's first UTC day; weeks start on Monday
CREATE TABLE counts (
  period TEXT NOT NULL CHECK (period IN ('day', 'week', 'month')),
  start TEXT NOT NULL,
  version TEXT NOT NULL,
  channel TEXT NOT NULL,
  macs INTEGER NOT NULL,
  PRIMARY KEY (period, start, version, channel)
) WITHOUT ROWID;
