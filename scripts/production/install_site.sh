#!/usr/bin/env bash
# One-time setup of nathanbrenton.com on web-prod-02, in phases. Nathan runs each phase with sudo
# inside an SSH session, from the staged source or the live release:
#
#   sudo bash ~/nathanbrenton.com-deploy-source/scripts/production/install_site.sh check
#   sudo bash …/install_site.sh http    folders, form rate limit + caching map, HTTP-only nginx file
#   (certificate: issued by certbot, see the site's DEPLOY.md)
#   sudo bash …/install_site.sh https   full nginx file (needs the certificate)
#   sudo bash …/install_site.sh form    Postmark token, form unit, Monit check (needs a deployed release)
#
# Each phase checks first and changes nothing while anything is missing (NEED lines). nginx files are
# backed up and put back if `nginx -t` fails. Deploys never run this; deploy_release.sh only says
# when a release's nginx files differ from the installed ones.
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "ERROR: run with sudo" >&2; exit 1; }

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"   # a staged source or a release
SITE_ROOT="/srv/nathanbrenton.com"
AVAILABLE="/etc/nginx/sites-available/nathanbrenton.com.conf"
ENABLED="/etc/nginx/sites-enabled/nathanbrenton.com.conf"
HTTP_CONF="/etc/nginx/conf.d/nathanbrenton-com-http.conf"
CERT="/etc/letsencrypt/live/nathanbrenton.com/fullchain.pem"
WEBROOT="/var/www/letsencrypt"
CRED_DIR="/etc/nathanbrenton-form"
TOKEN="${CRED_DIR}/postmark-token"
UNIT="/etc/systemd/system/nathanbrenton-form.service"
MONIT="/etc/monit/conf.d/site-nathanbrenton-form"
PHASE="${1:-check}"
NEEDS=0

need() { echo "NEED: $*"; NEEDS=$((NEEDS + 1)); }
pass() { echo "PASS: $*"; }
fail() { echo "ERROR: $*" >&2; exit 1; }

[ "$(hostname)" = "web-prod-02" ] || fail "this is $(hostname), not web-prod-02"

base_checks() {
  command -v nginx >/dev/null || need "nginx (RUNBOOK §2)"
  for f in /etc/nginx/snippets/security-headers.conf /etc/nginx/snippets/hidden-paths.conf \
    /etc/nginx/conf.d/00-default-deny.conf /etc/nginx/conf.d/10-access-log.conf; do
    [ -f "${f}" ] || need "${f} (web-prod-02 nginx/install_nginx_base.sh)"
  done
  [ -d "${WEBROOT}" ] || need "${WEBROOT} (host/bootstrap_debian13.sh)"
  for f in nginx/nathanbrenton.com.http-only.conf nginx/nathanbrenton.com.conf \
    nginx/nathanbrenton-com-http.conf form/nb_form.py \
    form/nathanbrenton-form.service form/monit-nathanbrenton-form; do
    [ -f "${SRC}/${f}" ] || need "${SRC}/${f} (stage a release first)"
  done
}

# Install nginx files, check, reload; put the old ones back if the check fails.
install_nginx() {
  local site_file="$1" backup
  backup="$(mktemp -d /root/nginx-nathanbrenton.XXXXXX)"
  [ -f "${AVAILABLE}" ] && cp -a "${AVAILABLE}" "${backup}/site"
  [ -f "${HTTP_CONF}" ] && cp -a "${HTTP_CONF}" "${backup}/http"
  install -o root -g root -m 0644 "${SRC}/nginx/nathanbrenton-com-http.conf" "${HTTP_CONF}"
  install -o root -g root -m 0644 "${site_file}" "${AVAILABLE}"
  ln -sfn "${AVAILABLE}" "${ENABLED}"
  if ! nginx -t 2>"${backup}/nginx-t.txt"; then
    cat "${backup}/nginx-t.txt" >&2
    if [ -f "${backup}/site" ]; then cp -a "${backup}/site" "${AVAILABLE}"; else rm -f "${AVAILABLE}" "${ENABLED}"; fi
    if [ -f "${backup}/http" ]; then cp -a "${backup}/http" "${HTTP_CONF}"; else rm -f "${HTTP_CONF}"; fi
    nginx -t 2>/dev/null && echo "Old nginx files put back (backup in ${backup})"
    fail "nginx -t failed; nothing reloaded"
  fi
  systemctl reload nginx
  sleep 2   # old workers finish their requests first; give the new configuration a moment
  pass "nginx -t, reloaded ($(basename "${site_file}"); old files in ${backup})"
}

acme_self_test() {
  local name token body
  name="selftest-$$"
  token="nathanbrenton-${RANDOM}${RANDOM}"
  install -d -m 0755 "${WEBROOT}/.well-known/acme-challenge"
  printf '%s' "${token}" > "${WEBROOT}/.well-known/acme-challenge/${name}"
  chmod 0644 "${WEBROOT}/.well-known/acme-challenge/${name}"
  for host in nathanbrenton.com www.nathanbrenton.com; do
    for addr in 127.0.0.1 '[::1]'; do
      body=""
      for _ in 1 2 3 4 5; do
        body="$(curl -fsS --max-time 5 -H "Host: ${host}" "http://${addr}/.well-known/acme-challenge/${name}" 2>/dev/null || true)"
        [ "${body}" = "${token}" ] && break
        sleep 1
      done
      if [ "${body}" = "${token}" ]; then pass "ACME challenge served for ${host} on ${addr}"; else
        rm -f "${WEBROOT}/.well-known/acme-challenge/${name}"; fail "ACME challenge not served for ${host} on ${addr}"; fi
    done
  done
  rm -f "${WEBROOT}/.well-known/acme-challenge/${name}"
}

case "${PHASE}" in
  check)
    base_checks
    [ -d "${SITE_ROOT}/releases" ] && pass "${SITE_ROOT}/releases" || echo "TODO: ${SITE_ROOT}/releases (phase http)"
    [ -f "${AVAILABLE}" ] && echo "INFO: ${AVAILABLE} installed ($(grep -q 'listen 443' "${AVAILABLE}" && echo HTTPS || echo HTTP-only))" || echo "TODO: nginx file (phase http)"
    [ -f "${CERT}" ] && pass "certificate $(openssl x509 -in "${CERT}" -noout -enddate)" || echo "TODO: certificate"
    [ -L "${SITE_ROOT}/current" ] && pass "current -> $(readlink "${SITE_ROOT}/current")" || echo "TODO: first deploy"
    [ -s "${TOKEN}" ] && pass "Postmark token present" || echo "TODO: Postmark token (phase form)"
    systemctl is-active --quiet nathanbrenton-form.service && pass "form running" || echo "TODO: form (phase form)"
    [ -f "${MONIT}" ] && pass "Monit check" || echo "TODO: Monit check (phase form)"
    ;;

  http)
    base_checks
    if [ -f "${AVAILABLE}" ] && grep -q 'listen 443' "${AVAILABLE}"; then
      need "nothing: the full HTTPS file is already installed (phase http would undo it)"
    fi
    [ "${NEEDS}" -eq 0 ] || fail "${NEEDS} thing(s) missing; nothing changed"
    install -d -o root -g root -m 0755 "${SITE_ROOT}" "${SITE_ROOT}/releases"
    pass "${SITE_ROOT}/releases"
    install_nginx "${SRC}/nginx/nathanbrenton.com.http-only.conf"
    acme_self_test
    echo
    echo "Next: the first deploy and the form (phase form); the certificate and phase https come"
    echo "with the DNS switch (DEPLOY.md, First install)."
    ;;

  https)
    base_checks
    [ -f "${CERT}" ] || need "the certificate ${CERT}"
    [ -d "${SITE_ROOT}/releases" ] || need "phase http first"
    [ "${NEEDS}" -eq 0 ] || fail "${NEEDS} thing(s) missing; nothing changed"
    openssl x509 -in "${CERT}" -noout -checkend 604800 >/dev/null || fail "certificate expires within 7 days"
    for name in nathanbrenton.com www.nathanbrenton.com; do
      openssl x509 -in "${CERT}" -noout -checkhost "${name}" | grep -q 'does match' || fail "certificate doesn't cover ${name}"
    done
    pass "certificate covers both names, $(openssl x509 -in "${CERT}" -noout -enddate)"
    install_nginx "${SRC}/nginx/nathanbrenton.com.conf"
    acme_self_test
    if [ -L "${SITE_ROOT}/current" ]; then
      RESOLVE_TO=127.0.0.1 bash "${SITE_ROOT}/current/scripts/production/verify_release.sh" https://nathanbrenton.com
    else
      echo "NOTE: no release deployed yet, so pages answer 404 until the first deploy"
    fi
    ;;

  form)
    base_checks
    [ -f "${SITE_ROOT}/current/form/nb_form.py" ] || need "a deployed release (${SITE_ROOT}/current/form/nb_form.py)"
    systemctl cat sites.slice >/dev/null 2>&1 || need "sites.slice (web-prod-02 host/install_sites_egress.sh)"
    command -v monit >/dev/null || need "Monit (web-prod-02 monitoring/install_monit.sh)"
    [ "${NEEDS}" -eq 0 ] || fail "${NEEDS} thing(s) missing; nothing changed"

    install -d -o root -g root -m 0700 "${CRED_DIR}"
    if [ ! -s "${TOKEN}" ]; then
      read -r -s -p "Postmark server token for nathanbrenton.com (from Proton Pass; hidden): " value; echo
      [ -n "${value}" ] || fail "no token given; nothing changed"
      header="$(mktemp)"; chmod 0600 "${header}"
      printf 'X-Postmark-Server-Token: %s\n' "${value}" > "${header}"
      reply="$(curl -sS --max-time 10 -H 'Accept: application/json' -H "@${header}" -w '\n%{http_code}' https://api.postmarkapp.com/server || true)"
      rm -f "${header}"
      [ "$(printf '%s' "${reply}" | tail -1)" = "200" ] || fail "Postmark refused the token (nothing is sent by this check); nothing saved"
      server_name="$(printf '%s' "${reply}" | sed '$d' | python3 -c 'import json,sys; print(json.load(sys.stdin).get("Name","?"))')"
      # Each client has its own Postmark server (docs/ISOLATION.md B7): a token from another one
      # would send this site's mail as that client. Stop unless it is this site's server.
      if [ "${server_name}" != "nathanbrenton.com" ]; then
        read -r -p "Postmark says this token belongs to server \"${server_name}\", not \"nathanbrenton.com\". Save it anyway? [y/N] " answer
        [ "${answer}" = "y" ] || [ "${answer}" = "Y" ] || fail "not saved; rerun with the nathanbrenton.com server token"
      fi
      ( umask 077; printf '%s' "${value}" > "${TOKEN}" )
      unset value
      pass "token accepted by Postmark (server \"${server_name}\"), saved to ${TOKEN} (root, 0600)"
    else
      pass "Postmark token already in ${TOKEN} (to replace it, delete the file and rerun)"
    fi

    install -o root -g root -m 0644 "${SRC}/form/nathanbrenton-form.service" "${UNIT}"
    systemd-analyze verify "${UNIT}" 2>&1 | grep -v '^$' || true
    systemctl daemon-reload
    systemctl enable --now nathanbrenton-form.service
    systemctl restart nathanbrenton-form.service
    ok=false
    for _ in $(seq 1 15); do
      [ "$(curl -fsS --max-time 2 http://127.0.0.1:18770/api/health 2>/dev/null)" = "ok" ] && { ok=true; break; }
      sleep 1
    done
    "${ok}" || { journalctl -u nathanbrenton-form.service -n 20 --no-pager; fail "form didn't answer /api/health"; }
    pass "form running in $(systemctl show -p Slice --value nathanbrenton-form.service), healthy"
    systemd-analyze security nathanbrenton-form.service --no-pager | tail -1

    install -o root -g root -m 0600 "${SRC}/form/monit-nathanbrenton-form" "${MONIT}"
    monit -t >/dev/null 2>&1 || { rm -f "${MONIT}"; fail "monit -t failed; check removed"; }
    monit reload
    pass "Monit check ${MONIT}"
    ;;

  *)
    fail "unknown phase ${PHASE} (check, http, https, form)"
    ;;
esac
