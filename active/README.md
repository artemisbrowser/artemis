# Artemis active count server

A Cloudflare Worker behind `POST https://active.artemisbrowser.app/v1/active`. It takes the app's four fields and adds one to the day's count, and to the week's and month's when the Mac says it is its first. Days are UTC, weeks start on Monday, and the date is the server's.

A row holds the period, its first day, version, channel and a number. Nothing else is written, and logs and traces are off.

- **Tests:** `WRANGLER=<path to wrangler> node --test`. They run wrangler locally in a temporary home, so no sign-in is found.
- **Totals:** `./totals.sh`. There is no web address for reading them: it asks the database through wrangler, so it needs the Cloudflare sign-in that owns it.
- **One-time setup:** create the database, put its id in `wrangler.jsonc`, run the migration, and check that rate limiter id 3001 is free on the account.

## What stops someone inflating the count

- **Five a minute from one address.** The limiter is not given the address. It gets one of 65,536 numbers worked out from it, and about 65,000 IPv4 addresses share each number. A refused Mac tries again within the hour.
- **Websites can't use their visitors.** A page can't send this type of request to another site without asking first, and the server refuses to answer.
- **Exact fields.** Only `release`, `beta` and `nightly`, and versions like `1.2.0`. Made-up versions stand out in the totals and can be deleted.

## What that can't stop

- **A patient sender.** Five a minute is about 7,200 a day from one address, and more from many addresses. Cloudflare counts each of its locations separately and only roughly.
- **A script that sends what the app sends.** The source is public, so any key in the app would be public too. Proving that a request comes from a real Mac would need something that identifies the Mac.
- **False firsts.** The server believes the Mac about "first this week" and "first this month".

So treat the number as an honest estimate, not proof. A sudden jump in one version is the thing to look for. Copied settings, a reset or a second user on one Mac also count twice.

## What "we store nothing about you" leaves out

- Cloudflare sees the address of every request, as it does for any site it carries. It is Cloudflare's record, not ours.
- Cloudflare's database backups can go back to any minute of the last 30 days (7 on the free plan), and that can't be turned off. They hold only totals, but the owner could see which minute a total changed.
