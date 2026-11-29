# nathanbrenton.com email DNS (SPF, DKIM, DMARC)

DNS is managed at **Squarespace Domains** (domains.squarespace.com → nathanbrenton.com → DNS → Custom records).
The `ns-cloud-c*.googledomains.com` nameservers are left over from Google Domains; there is no Google Cloud DNS.

## Who sends as nathanbrenton.com

| Sender | Header From | Envelope / SPF domain | DKIM | DMARC result |
|---|---|---|---|---|
| Website quote form (Postmark) | `website@nathanbrenton.com` | `pm-bounces.nathanbrenton.com` (CNAME to Postmark) | `d=nathanbrenton.com` (Postmark, verified) | pass via DKIM and SPF (relaxed) |
| web-prod-01 local mail (cron, root, bounces) | `*@nathanbrenton.com` / `MAILER-DAEMON@web-prod-01.nathanbrenton.com` | apex or `web-prod-01` HELO | none | pass via SPF (relaxed) |
| Monitoring alerts | `alerts@ops.nathanbrenton.com` | `ops.nathanbrenton.com` | OpenDKIM `webprod01-202608` | own `_dmarc.ops` record |
| Forwarded mail (SRS) | original sender | `srs.nathanbrenton.com` | original sender's | judged on the original sender |

Nathan does not send as `@nathanbrenton.com` from Gmail or Proton (confirmed 2026-11-23).
If that changes, add the provider to SPF and DKIM **before** tightening DMARC.

## Records (added 2026-11-23)

| Host | Type | Value |
|---|---|---|
| `@` | TXT | `v=spf1 ip4:45.32.88.137 -all` |
| `web-prod-01` | TXT | `v=spf1 ip4:45.32.88.137 -all` |
| `_dmarc` | TXT | `v=DMARC1; p=none; rua=mailto:re+rael4b0wjww@dmarc.postmarkapp.com` (rua changed 2026-11-28, see below) |

Already present before: Postmark DKIM and `pm-bounces` CNAME, `ops` SPF + DKIM + `_dmarc.ops`, `srs` SPF + MX.
`_dmarc.ops` is `v=DMARC1; p=none` with no `rua` on purpose: it covers only the monitoring alerts to Nathan.

## Where DMARC reports go (Postmark free DMARC monitoring)

Since 2026-11-28 both domains send their aggregate reports to **Postmark's free DMARC monitoring**
(dmarc.postmarkapp.com), which emails a plain-English weekly digest (Monday mornings) to the address given at sign-up.
No Postmark account or login; it is separate from the Postmark account that sends the quote form.

| Domain | `_dmarc` value |
|---|---|
| nathanbrenton.com | `v=DMARC1; p=none; rua=mailto:re+rael4b0wjww@dmarc.postmarkapp.com` |
| hiplingo.com | `v=DMARC1; p=none; rua=mailto:re+scshafg2plv@dmarc.postmarkapp.com` |

- Digest address: nathanbrenton@proton.me (delivered direct, not through web-prod-01). Confirm the first Postmark mail
  arrives there; if it never does, the sign-up address was mistyped: sign the domain up again and swap in the new `rua`.
  Changing the digest address otherwise needs Postmark support.
- Free tier: top 10 sending sources, 5 IPs each, 7 days of history, weekly email only.
- **Why not admin@:** reports used to go to admin@nathanbrenton.com, which web-prod-01 forwards to Gmail. Gmail
  rate-limited those forwards (421 4.7.28), the reports sat in the Postfix queue and would have bounced after 5 days.
  Four were rescued from the queue on 2026-11-28 (all clean: web-prod-01/Postmark only, SPF and DKIM pass).
- When changing policy, keep the domain's own `rua` value; only change `p=`.

The `hiplingo.com._report._dmarc` TXT record (`v=DMARC1`, added 2026-11-24 so nathanbrenton.com could accept
hiplingo.com's reports) is no longer needed now that hiplingo.com reports go to Postmark, and can be deleted.

## Tightening schedule

1. **From about 2026-12-07:** if the digests show only web-prod-01 (45.32.88.137) and Postmark, and both pass,
   change `p=none` to `p=quarantine` in `_dmarc` (keep the `rua`).
2. **Two weeks after that,** with clean reports: `p=reject`.

Any failing source in the reports: identify it first, don't tighten past it.

## Check

```bash
dig +short TXT nathanbrenton.com
dig +short TXT web-prod-01.nathanbrenton.com
dig +short TXT _dmarc.nathanbrenton.com
dig +short TXT _dmarc.hiplingo.com
```
