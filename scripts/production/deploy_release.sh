#!/usr/bin/env bash
# Make a staged nathanbrenton.com release live on web-prod-02 (the deploy standard:
# web-prod-02/docs/DEPLOY-STANDARD.md). Nathan runs it inside an SSH session:
#
#   sudo ~/nathanbrenton.com-deploy-source/scripts/production/deploy_release.sh ~/nathanbrenton.com-deploy-source
#
# Copies the staged files into a new release that is never edited, switches `current` to it in
# one step, restarts the quote form if its code changed, checks the site as a browser would, rolls
# back by itself if a check fails, and ends with the rollback command.
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "ERROR: run with sudo" >&2; exit 1; }

SITE_ROOT="/srv/nathanbrenton.com"
RELEASES="${SITE_ROOT}/releases"
CURRENT="${SITE_ROOT}/current"
ORIGIN="https://nathanbrenton.com"
FORM_UNIT="nathanbrenton-form.service"
FORM_HEALTH="http://127.0.0.1:18770/api/health"
RELEASE_RETENTION_COUNT=5
STAGE="${1:-}"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

[ -n "${STAGE}" ] || fail "usage: $0 STAGED_SOURCE_DIR"
STAGE="$(cd "${STAGE}" && pwd)"
[ -d "${RELEASES}" ] || fail "${RELEASES} is missing; run install_site.sh first"

exec 9>"${SITE_ROOT}/.deploy.lock"
flock -n 9 || fail "another deploy or rollback is running"

form_installed() {
  systemctl cat "${FORM_UNIT}" >/dev/null 2>&1
}

wait_for_form() {
  local attempt
  for attempt in $(seq 1 15); do
    if [ "$(curl -fsS --max-time 2 "${FORM_HEALTH}" 2>/dev/null)" = "ok" ]; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# Point current at a release, in one step (a reader sees the old or the new release, never neither).
switch_to() {
  ln -sfn "$1" "${CURRENT}.new"
  mv -Tf "${CURRENT}.new" "${CURRENT}"
}

# Restart the form when its files differ between two releases (or there is no older one).
restart_form_if_changed() {
  local from="$1" to="$2"
  if ! form_installed; then
    echo "NOTE: ${FORM_UNIT} isn't installed yet (install_site.sh form); the form isn't checked"
    return 0
  fi
  if [ -n "${from}" ] && diff -rq "${from}/form" "${to}/form" >/dev/null 2>&1 \
    && systemctl is-active --quiet "${FORM_UNIT}"; then
    echo "PASS: form code unchanged; no restart"
    return 0
  fi
  systemctl restart "${FORM_UNIT}"
  wait_for_form || return 1
  echo "PASS: form restarted and healthy"
}

check_live() {
  local release="$1"
  if form_installed; then
    wait_for_form || { echo "FAIL: form health check (${FORM_HEALTH})"; return 1; }
    echo "PASS: form health"
  fi
  # Before the certificate (first install, phase http) there is no HTTPS to check yet.
  if ! grep -q 'listen 443' /etc/nginx/sites-available/nathanbrenton.com.conf 2>/dev/null; then
    echo "NOTE: the HTTPS nginx file isn't installed yet (install_site.sh https), so the live checks"
    echo "      are skipped; the files were still checked against their manifest. install_site.sh https"
    echo "      runs these checks once the certificate is in."
    return 0
  fi
  # Ask this server's nginx directly, whatever DNS says.
  RESOLVE_TO=127.0.0.1 bash "${release}/scripts/production/verify_release.sh" "${ORIGIN}"
}

rollback_after_failure() {
  local failed="$1" previous="$2"
  if [ -z "${previous}" ] || [ ! -d "${previous}" ]; then
    echo "CRITICAL: no earlier release to go back to; ${failed} stays live" >&2
    return 1
  fi
  echo
  echo "===== AUTOMATIC ROLLBACK to $(basename "${previous}") ====="
  switch_to "${previous}"
  restart_form_if_changed "${failed}" "${previous}" || true
  if check_live "${previous}"; then
    echo "PASS: the earlier release is live again"
    return 0
  fi
  echo "CRITICAL: the earlier release also fails its checks" >&2
  return 1
}

prune_old_releases() {
  local current_real index=0 name
  current_real="$(readlink -f "${CURRENT}")"
  while read -r name; do
    index=$((index + 1))
    [ "${index}" -le "${RELEASE_RETENTION_COUNT}" ] && continue
    [ "${RELEASES}/${name}" = "${current_real}" ] && continue
    rm -rf -- "${RELEASES:?}/${name}"
    echo "Pruned old release: ${name}"
  done < <(find "${RELEASES}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' \
    | grep -E '^[0-9]{8}T[0-9]{6}Z$' | sort -r)
}

echo "===== STAGED SOURCE ====="
python3 "${STAGE}/scripts/production/verify_staged_source.py" verify "${STAGE}"
REVISION="$(cat "${STAGE}/.release-revision")"

echo
echo "===== NGINX FILES ====="
nginx_same=true
site_file="nathanbrenton.com.conf"
if ! grep -q 'listen 443' /etc/nginx/sites-available/nathanbrenton.com.conf 2>/dev/null; then
  site_file="nathanbrenton.com.http-only.conf"   # first install, before the certificate
fi
for pair in "${site_file}:/etc/nginx/sites-available/nathanbrenton.com.conf" \
            "nathanbrenton-com-http.conf:/etc/nginx/conf.d/nathanbrenton-com-http.conf"; do
  if cmp -s "${STAGE}/nginx/${pair%%:*}" "${pair#*:}"; then
    echo "PASS: ${pair#*:} matches this release"
  else
    nginx_same=false
    echo "NOTE: ${pair#*:} differs from this release's nginx/${pair%%:*}"
  fi
done
"${nginx_same}" || echo "      (deploys never change nginx; after this deploy, install it with: sudo bash ${CURRENT}/scripts/production/install_site.sh https)"
nginx -t 2>&1 | tail -1

echo
echo "===== NEW RELEASE ====="
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
RELEASE="${RELEASES}/${STAMP}"
[ ! -e "${RELEASE}" ] || fail "${RELEASE} already exists"
PREVIOUS_RELEASE=""
if [ -L "${CURRENT}" ]; then
  PREVIOUS_RELEASE="$(readlink -f "${CURRENT}")"
fi
rsync -a --chown=root:root --chmod=D755,F644 "${STAGE}/" "${RELEASE}/"
chmod 0755 "${RELEASE}"/scripts/production/*.sh
python3 "${RELEASE}/scripts/production/verify_staged_source.py" verify "${RELEASE}" "${REVISION}" >/dev/null
echo "PASS: release ${STAMP} matches commit ${REVISION:0:12}"
echo "Previous release: ${PREVIOUS_RELEASE:-none (first deploy)}"

echo
echo "===== SWITCH ====="
switch_to "${RELEASE}"
echo "PASS: ${CURRENT} -> releases/${STAMP}"
if ! restart_form_if_changed "${PREVIOUS_RELEASE}" "${RELEASE}"; then
  echo "FAIL: the form didn't come back after its restart"
  rollback_after_failure "${RELEASE}" "${PREVIOUS_RELEASE}" || fail "deploy failed and rollback didn't recover"
  fail "deploy failed; the earlier release is live"
fi

echo
echo "===== LIVE CHECKS ====="
if ! check_live "${RELEASE}"; then
  rollback_after_failure "${RELEASE}" "${PREVIOUS_RELEASE}" || fail "deploy failed and rollback didn't recover"
  fail "deploy failed its live checks; the earlier release is live"
fi

echo
prune_old_releases

echo
if grep -q 'listen 443' /etc/nginx/sites-available/nathanbrenton.com.conf 2>/dev/null; then
  echo "PASS: nathanbrenton.com is live on release ${STAMP} (commit ${REVISION:0:12})"
else
  echo "PASS: release ${STAMP} (commit ${REVISION:0:12}) is in place; not served over HTTPS yet"
fi
if [ -n "${PREVIOUS_RELEASE}" ]; then
  echo
  echo "Rollback command:"
  echo "  sudo ${CURRENT}/scripts/production/rollback_release.sh $(basename "${PREVIOUS_RELEASE}")"
fi
