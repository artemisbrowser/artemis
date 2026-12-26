#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# totals.sh [--local]: the last 14 days, 8 weeks and 12 months, then the newest day by version and channel.
# Without --local it reads the live database, with the wrangler sign-in of the account that owns it.
cd ${0:h}
npx wrangler d1 execute artemis-active ${1:---remote} --command "
SELECT start AS day, sum(macs) AS macs FROM counts WHERE period = 'day' GROUP BY start ORDER BY start DESC LIMIT 14;
SELECT start AS week_from, sum(macs) AS macs FROM counts WHERE period = 'week' GROUP BY start ORDER BY start DESC LIMIT 8;
SELECT start AS month_from, sum(macs) AS macs FROM counts WHERE period = 'month' GROUP BY start ORDER BY start DESC LIMIT 12;
SELECT start AS day, version, channel, macs FROM counts WHERE period = 'day' AND start = (SELECT max(start) FROM counts WHERE period = 'day') ORDER BY macs DESC;"
