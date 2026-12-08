# Compatibility service

A Cloudflare Worker with a D1 database. It stores the compatibility reports of
the players and makes the scores that iOdus shows. `src/index.ts` describes the
addresses.

- `npm ci`, then `npm test`: the tests, with a local database.
- `npm run deploy`: puts the Worker on Cloudflare.

## The limits of the protection

The report key is in the app, and the app makes the ID of the Mac from its
hardware ID. A normal player has one vote for each game and runtime, also after
a new install. A person who writes their own client can invent IDs. The rate
limit makes this slower, but does not prevent it.

## Block a sender

The service does not store IP addresses. While false reports come in, the live
log shows the address of each sender:

```
npx wrangler tail iodus-compat --format json --method POST
```

The address is in `cf-connecting-ip`. Then, in the Cloudflare dashboard, open
the domain and add a custom rule (Security > WAF > Custom rules) with the action
Block:

```
(http.host eq "iodus-compat.burghrbytes.com" and http.request.uri.path eq "/reports" and ip.src in {192.0.2.1 2001:db8:1:2::/64})
```

The sender can still read the scores. To block more addresses, add them to the
list in the same rule. For IPv6, block the `/64` network, because one sender can
use all its addresses.

## Remove false reports

Find the reports, for example by their time (UTC):

```
npx wrangler d1 execute DB --remote --command "SELECT id, created_at, product_id, runtime, score, install_id, mac_chip FROM reports ORDER BY id DESC LIMIT 50"
```

Then reject them by `install_id`. The scores change at the next cron run:

```
npx wrangler d1 execute DB --remote --command "UPDATE reports SET status = 'rejected' WHERE install_id = '<ID>'"
```
