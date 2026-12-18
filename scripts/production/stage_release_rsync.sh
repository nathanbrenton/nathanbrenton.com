#!/usr/bin/env bash
# Stage one exact commit of nathanbrenton.com on the server (the deploy standard:
# web-prod-02/docs/DEPLOY-STANDARD.md). Runs on the Mac, needs no sudo, changes nothing live.
#
#   scripts/production/stage_release_rsync.sh [commit] [ssh-host]     (defaults: HEAD, web-prod-02)
#
# It ends by printing the deploy command Nathan runs on the server.
# For a test without a server, give the host as local:/some/folder.
set -euo pipefail

REVISION="${1:-HEAD}"
SSH_TARGET="${2:-${NB_PROD_SSH_TARGET:-web-prod-02}}"
STAGE_NAME="nathanbrenton.com-deploy-source"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "${REPO_ROOT}" ] || fail "run this from inside the nathanbrenton.com repository"
[ -f "${REPO_ROOT}/scripts/production/deploy_release.sh" ] \
  || fail "repository does not contain the production deploy scripts"

FULL_REV="$(git -C "${REPO_ROOT}" rev-parse --verify "${REVISION}^{commit}")"
[[ "${FULL_REV}" =~ ^[0-9a-f]{40}$ ]] || fail "resolved revision is not a 40-character commit ID"

if [ -n "$(git -C "${REPO_ROOT}" status --short)" ]; then
  echo "NOTE: the working tree has uncommitted changes; they are NOT in this release."
fi

TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/nathanbrenton-release.XXXXXX")"
trap 'rm -rf "${TEMP_ROOT}"' EXIT
EXPORT="${TEMP_ROOT}/export"
STAGE="${TEMP_ROOT}/stage"
mkdir -p "${EXPORT}" "${STAGE}/public" "${STAGE}/form" "${STAGE}/nginx" "${STAGE}/scripts/production"

echo "===== EXACT REVISION EXPORT ====="
echo "Repository: ${REPO_ROOT}"
echo "Revision:   ${FULL_REV}"
git -C "${REPO_ROOT}" archive --format=tar "${FULL_REV}" | tar -xf - -C "${EXPORT}"

# The public site: everything except what never ships (same list the web-prod-01 deploy used).
rsync -a \
  --exclude='.git/' --exclude='.gitignore' --exclude='.DS_Store' --exclude='.gitkeep' \
  --exclude='*.md' --exclude='deploy/' --exclude='docs/' --exclude='scripts/' \
  --exclude='source-assets/' --exclude='_templates/' \
  "${EXPORT}/" "${STAGE}/public/"
cp "${EXPORT}/deploy/form/nb_form.py" "${EXPORT}/deploy/form/blocklist.txt" \
  "${EXPORT}/deploy/web-prod-02/nathanbrenton-form.service" "${EXPORT}/deploy/web-prod-02/monit-nathanbrenton-form" \
  "${STAGE}/form/"
cp "${EXPORT}"/deploy/web-prod-02/nathanbrenton.com*.conf "${EXPORT}/deploy/nginx/nathanbrenton-com-http.conf" "${STAGE}/nginx/"
cp "${EXPORT}"/scripts/production/{deploy_release.sh,rollback_release.sh,verify_release.sh,verify_staged_source.py,install_site.sh} \
  "${STAGE}/scripts/production/"

echo
echo "===== PUBLIC PAYLOAD CHECKS ====="

# Never publish placeholder copy (e.g. a case study still waiting for the client's words).
PLACEHOLDERS="$(grep -rIil --include='*.html' 'lorem ipsum' "${STAGE}/public" || true)"
[ -z "${PLACEHOLDERS}" ] || fail "placeholder text (lorem ipsum) in: ${PLACEHOLDERS//${STAGE}\/public\//}"
echo "PASS: no placeholder text"

# The ASAP case study (branch asap-case-study) adds work/asap-plumbing/index.html here when it ships.
for file in index.html script.js quote-form.js site-data.js styles.css pages.css 404.html \
  robots.txt sitemap.xml services/index.html work/index.html \
  about/index.html contact/index.html privacy/index.html terms/index.html \
  resume/Nathan-Brenton-Resume.pdf; do
  [ -f "${STAGE}/public/${file}" ] || fail "required public file missing: ${file}"
done
echo "PASS: required public files present"

[ -z "$(find "${STAGE}/public" -type l -print -quit)" ] || fail "the public payload contains a symlink"
FORBIDDEN="$(find "${STAGE}/public" \( -name '.*' -o -name '*.py' -o -name '*.sh' -o -name '*.conf' -o -name '*.md' \) -print | head -5)"
[ -z "${FORBIDDEN}" ] || fail "file that must not be public: ${FORBIDDEN//${STAGE}\/public\//}"
echo "PASS: no symlinks, dotfiles, scripts, config or Markdown in the public payload"

python3 "${STAGE}/scripts/production/verify_staged_source.py" write "${STAGE}" "${FULL_REV}"

echo
echo "===== RSYNC TO THE SERVER ====="
if [[ "${SSH_TARGET}" == local:* ]]; then
  REMOTE_STAGE="${SSH_TARGET#local:}/${STAGE_NAME}"
  mkdir -p "${REMOTE_STAGE}"
  rsync -ac --delete --stats "${STAGE}/" "${REMOTE_STAGE}/"
  python3 "${REMOTE_STAGE}/scripts/production/verify_staged_source.py" verify "${REMOTE_STAGE}" "${FULL_REV}"
else
  REMOTE_HOME="$(ssh "${SSH_TARGET}" 'printf "%s" "$HOME"')"
  [[ "${REMOTE_HOME}" == /* ]] || fail "could not read the home folder on ${SSH_TARGET}"
  REMOTE_STAGE="${REMOTE_HOME}/${STAGE_NAME}"
  ssh "${SSH_TARGET}" "mkdir -p '${REMOTE_STAGE}'"
  rsync -acz --delete --itemize-changes --stats "${STAGE}/" "${SSH_TARGET}:${REMOTE_STAGE}/"
  echo
  echo "===== VERIFY ON THE SERVER ====="
  ssh "${SSH_TARGET}" \
    "python3 '${REMOTE_STAGE}/scripts/production/verify_staged_source.py' verify '${REMOTE_STAGE}' '${FULL_REV}'"
fi

echo
echo "PASS: commit ${FULL_REV:0:12} staged"
echo "Stage: ${REMOTE_STAGE} on ${SSH_TARGET%%:*}"
echo
echo "Deploy command (on the server, inside 'ssh ${SSH_TARGET}'):"
echo "  sudo ${REMOTE_STAGE}/scripts/production/deploy_release.sh ${REMOTE_STAGE}"
