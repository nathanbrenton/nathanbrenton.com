#!/usr/bin/env bash
# Check nathanbrenton.com as a browser would (the deploy standard's smoke test).
#
#   bash scripts/production/verify_release.sh https://nathanbrenton.com
#   RESOLVE_TO=66.42.96.212 bash scripts/production/verify_release.sh https://nathanbrenton.com
#
# RESOLVE_TO sends every request to that address instead of what DNS says: the deploy uses
# 127.0.0.1 (this server's own nginx); from the Mac, web-prod-02's address checks it before DNS moves.
set -euo pipefail

ORIGIN="${1:-}"
[ -n "${ORIGIN}" ] || { echo "usage: $0 https://nathanbrenton.com"; exit 2; }
ORIGIN="${ORIGIN%/}"
HOST="${ORIGIN#https://}"
FAILURES=0

CURL=(curl --silent --show-error --max-time 10 --proto '=http,https')
if [ -n "${RESOLVE_TO:-}" ]; then
  for name in "${HOST}" "www.${HOST}"; do
    CURL+=(--resolve "${name}:443:${RESOLVE_TO}" --resolve "${name}:80:${RESOLVE_TO}")
  done
  echo "(every request goes to ${RESOLVE_TO})"
fi

check_status() {
  local url="$1" expected="$2" actual
  actual="$("${CURL[@]}" --output /dev/null --write-out '%{http_code}' "${url}" || true)"
  if [ "${actual}" = "${expected}" ]; then
    echo "PASS: ${url#"${ORIGIN}"} -> ${actual}"
  else
    echo "FAIL: ${url} expected HTTP ${expected}, got ${actual:-no answer}"
    FAILURES=$((FAILURES + 1))
  fi
}

check_redirect() {
  local url="$1" expected="$2" got
  got="$("${CURL[@]}" --output /dev/null --write-out '%{http_code} %{redirect_url}' "${url}" || true)"
  if [ "${got}" = "301 ${expected}" ]; then
    echo "PASS: ${url} -> 301 ${expected}"
  else
    echo "FAIL: ${url} expected 301 ${expected}, got ${got:-no answer}"
    FAILURES=$((FAILURES + 1))
  fi
}

echo "===== PAGES ====="
# The ASAP case study (branch asap-case-study) adds /work/asap-plumbing/ here when it ships.
for path in / /services/ /work/ /about/ /contact/ /privacy/ /terms/ \
  /resume/Nathan-Brenton-Resume.pdf /styles.css /quote-form.js /robots.txt /sitemap.xml; do
  check_status "${ORIGIN}${path}" 200
done
check_status "${ORIGIN}/no-such-page-$$" 404

echo
echo "===== NOT PUBLIC ====="
for path in /.git/config /.env /.release-manifest.json /.release-revision /README.md /DEPLOY.md \
  /form/nb_form.py /scripts/production/deploy_release.sh /nginx/nathanbrenton.com.conf /deploy/ /docs/; do
  check_status "${ORIGIN}${path}" 404
done
check_status "${ORIGIN}/api/quote-request" 403

echo
echo "===== ONE ADDRESS ====="
check_redirect "https://www.${HOST}/contact/" "${ORIGIN}/contact/"
check_redirect "http://${HOST}/contact/" "${ORIGIN}/contact/"
check_redirect "http://www.${HOST}/" "${ORIGIN}/"

echo
echo "===== SECURITY HEADERS ====="
HEADERS="$("${CURL[@]}" --dump-header - --output /dev/null "${ORIGIN}/" || true)"
for header in Strict-Transport-Security Content-Security-Policy Permissions-Policy \
  X-Content-Type-Options X-Frame-Options Referrer-Policy; do
  if printf '%s\n' "${HEADERS}" | grep -qi "^${header}:"; then
    echo "PASS: ${header}"
  else
    echo "FAIL: missing ${header}"
    FAILURES=$((FAILURES + 1))
  fi
done

echo
if [ "${FAILURES}" -eq 0 ]; then
  echo "PASS: all live checks"
else
  echo "FAIL: ${FAILURES} check(s) failed"
  exit 1
fi
