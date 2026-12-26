// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

/** the first UTC day of the day, week and month `now` is in, as YYYY-MM-DD; weeks start on Monday */
export function starts(now) {
  const text = (date) => date.toISOString().slice(0, 10);
  const day = text(now);
  const monday = new Date(day);
  monday.setUTCDate(monday.getUTCDate() - ((monday.getUTCDay() + 6) % 7));
  return { day, week: text(monday), month: `${day.slice(0, 7)}-01` };
}
