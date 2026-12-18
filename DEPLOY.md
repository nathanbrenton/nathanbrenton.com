# Deploying nathanbrenton.com (web-prod-02)

The site ships the standard way for every client site (web-prod-02 `docs/DEPLOY-STANDARD.md`):
stage one exact commit from the Mac, then Nathan runs one `sudo` command on the server that makes
it live, prints PASS/FAIL and the rollback command. Only committed work ships.

| | |
|---|---|
| Server | web-prod-02 (`ssh web-prod-02`, admin user `n8`) |
| Releases | `/srv/nathanbrenton.com/releases/<UTC timestamp>/`, never edited; `current` points at the live one |
| In a release | `public/` (the web root), `form/` (quote form code, blocklist, unit, Monit check), `nginx/`, `scripts/production/` |
| nginx | `/etc/nginx/sites-available/nathanbrenton.com.conf` (from `deploy/web-prod-02/`), `/etc/nginx/conf.d/nathanbrenton-com-http.conf` (from `deploy/nginx/`) |
| Form | `nathanbrenton-form.service`, 127.0.0.1:18770, runs the live release's `form/nb_form.py` in `sites.slice`; Postmark token in `/etc/nathanbrenton-form/postmark-token` (root only; Proton Pass) |
| Certificate | `/etc/letsencrypt/live/nathanbrenton.com/` (ECDSA, both names) |

## Every release

On the Mac, from this repo, with the change committed:

```bash
scripts/production/stage_release_rsync.sh
```

It refuses placeholder text ("lorem ipsum"), missing pages, and anything that must not be public.
(The unfinished ASAP case study lives on branch `asap-case-study` until the client's quote is in;
merging it adds its page back to the stage's required files and the live checks.)
It ends with the deploy command; on the server, inside `ssh web-prod-02`:

```bash
sudo ~/nathanbrenton.com-deploy-source/scripts/production/deploy_release.sh ~/nathanbrenton.com-deploy-source
```

The deploy checks the staged files against their manifest, makes the new release, switches to it,
restarts the form only if its files changed, and checks the site through this server's own nginx
(pages, hidden paths, redirects, security headers, form health). A failed check puts the earlier
release back by itself. It ends with the rollback command:

```bash
sudo /srv/nathanbrenton.com/current/scripts/production/rollback_release.sh <timestamp>
```

(no argument lists the releases). Deploys never change nginx: when a release's nginx files differ
from the installed ones, the deploy says so, and `install_site.sh https` installs them.

To check the live site from the Mac: `bash scripts/production/verify_release.sh https://nathanbrenton.com`
(add `RESOLVE_TO=66.42.96.212` in front to check web-prod-02 whatever DNS says).

## First install (once)

All on the server inside `ssh web-prod-02`, after staging a release; each phase checks first and
changes nothing while something is missing. Everything but the certificate is done before DNS
moves, so the switch itself takes a few minutes.

**Before the switch** (web-prod-01 keeps serving the site):

1. `sudo bash ~/nathanbrenton.com-deploy-source/scripts/production/install_site.sh http`:
   folders, the form rate limit and caching map, the HTTP-only nginx file, and a check that the
   ACME challenge folder is served for both names on IPv4 and IPv6.
2. First deploy (above). Until the HTTPS file is in, it checks the files against their manifest
   and skips the live checks, saying so.
3. `sudo bash /srv/nathanbrenton.com/current/scripts/production/install_site.sh form`: asks for
   the Postmark token (hidden; checked with Postmark's API, nothing sent), installs the unit and
   the Monit check, starts the form and checks its health.
4. Lower the TTL of the apex and `www` A records to 300, at least an hour (the old TTL) ahead.

**The switch** (a few minutes; only visitors whose resolver picks up the new address in that
window see an HTTPS error, everyone else stays on web-prod-01):

5. DNS: apex and `www` A → 66.42.96.212; add AAAA → 2001:19f0:6000:33f2:5400:7ff:fe29:560d.
6. As soon as the authoritative servers (`dig +short @ns-cloud-c1.googledomains.com nathanbrenton.com`,
   and `www.`) show web-prod-02, the certificate by webroot (Let's Encrypt asks those servers, so
   caches don't matter):
   `sudo certbot certonly --webroot -w /var/www/letsencrypt --key-type ecdsa --cert-name nathanbrenton.com -d nathanbrenton.com -d www.nathanbrenton.com`
7. `sudo bash /srv/nathanbrenton.com/current/scripts/production/install_site.sh https`: the full
   nginx file, then the live checks.

**After:**

8. `sudo certbot renew --cert-name nathanbrenton.com --dry-run --run-deploy-hooks` (renewal and
   the nginx reload hook), a test quote from the live form, and from the Mac
   `bash scripts/production/verify_release.sh https://nathanbrenton.com`.

A site with real traffic (Hiplingo next) gets its first certificate before the switch instead,
with a DNS challenge (two `_acme-challenge` TXT records), so there is no gap at all.

## web-prod-01 (retired 2026-12-18)

The site moved to web-prod-02 on 2026-12-18. web-prod-01's copy (site, form, Monit check,
certificate) was archived to `/root/retired-nathanbrenton.com-20261218.tar.gz` on web-prod-01 and
removed. Its deploy scripts (`scripts/deploy.sh`, `scripts/rollback.sh`) and its unit, Monit and
nginx files left this repo the same day; they are in git history. `deploy/form/nb_form.py`,
`deploy/form/blocklist.txt` and `deploy/nginx/nathanbrenton-com-http.conf` are still used by the
web-prod-02 stage. Inbound mail for nathanbrenton.com still runs through web-prod-01 for now.
