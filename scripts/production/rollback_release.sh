#!/usr/bin/env bash
# Put an earlier nathanbrenton.com release back live (the deploy standard).
#
#   sudo /srv/nathanbrenton.com/current/scripts/production/rollback_release.sh 20261218T120000Z
#
# With no argument it lists the releases. It switches `current`, restarts the form if its code
# differs, and runs the same live checks as a deploy.
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "ERROR: run with sudo" >&2; exit 1; }

SITE_ROOT="/srv/nathanbrenton.com"
RELEASES="${SITE_ROOT}/releases"
CURRENT="${SITE_ROOT}/current"
ORIGIN="https://nathanbrenton.com"
FORM_UNIT="nathanbrenton-form.service"
FORM_HEALTH="http://127.0.0.1:18770/api/health"
TARGET="${1:-}"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

LIVE="$(readlink -f "${CURRENT}")"

if [ -z "${TARGET}" ]; then
  echo "Releases (newest first; * = live):"
  find "${RELEASES}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -r | while read -r name; do
    if [ "${RELEASES}/${name}" = "${LIVE}" ]; then echo "  * ${name}"; else echo "    ${name}"; fi
  done
  echo
  echo "usage: sudo $0 RELEASE_TIMESTAMP"
  exit 2
fi

[[ "${TARGET}" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || fail "release must look like 20261218T120000Z"
RELEASE="${RELEASES}/${TARGET}"
[ -d "${RELEASE}" ] || fail "no such release: ${RELEASE}"
[ "${RELEASE}" != "${LIVE}" ] || fail "${TARGET} is already live"

exec 9>"${SITE_ROOT}/.deploy.lock"
flock -n 9 || fail "another deploy or rollback is running"

echo "===== CHECK RELEASE ${TARGET} ====="
python3 "${RELEASE}/scripts/production/verify_staged_source.py" verify "${RELEASE}"

echo
echo "===== SWITCH ====="
ln -sfn "${RELEASE}" "${CURRENT}.new"
mv -Tf "${CURRENT}.new" "${CURRENT}"
echo "PASS: ${CURRENT} -> releases/${TARGET} (was $(basename "${LIVE}"))"

if systemctl cat "${FORM_UNIT}" >/dev/null 2>&1; then
  if ! diff -rq "${LIVE}/form" "${RELEASE}/form" >/dev/null 2>&1; then
    systemctl restart "${FORM_UNIT}"
    echo "Form code differs: restarted ${FORM_UNIT}"
  fi
  ok=false
  for _ in $(seq 1 15); do
    if [ "$(curl -fsS --max-time 2 "${FORM_HEALTH}" 2>/dev/null)" = "ok" ]; then ok=true; break; fi
    sleep 1
  done
  "${ok}" && echo "PASS: form health" || echo "FAIL: form health check (${FORM_HEALTH})"
fi

echo
echo "===== LIVE CHECKS ====="
if RESOLVE_TO=127.0.0.1 bash "${RELEASE}/scripts/production/verify_release.sh" "${ORIGIN}"; then
  echo
  echo "PASS: nathanbrenton.com is live on release ${TARGET}"
else
  echo
  echo "FAIL: release ${TARGET} is live but failed its checks."
fi
echo
echo "To undo this rollback:"
echo "  sudo ${CURRENT}/scripts/production/rollback_release.sh $(basename "${LIVE}")"
