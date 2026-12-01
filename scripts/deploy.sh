#!/usr/bin/env bash
set -euo pipefail

LOCAL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMOTE="nathan-prod"
REMOTE_ROOT="/var/www/nathanbrenton.com"
AUTO_YES=false

RSYNC_EXCLUDES=(
  --exclude='.git/'
  --exclude='.gitignore'
  --exclude='.DS_Store'
  --exclude='.gitkeep'
  --exclude='README.md'
  --exclude='deploy/'
  --exclude='docs/'
  --exclude='scripts/'
  --exclude='source-assets/'
  --exclude='_templates/'
)

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

local_mode() {
  local path="$1"

  if stat -f '%Lp' "$path" >/dev/null 2>&1; then
    stat -f '%Lp' "$path"
  else
    stat -c '%a' "$path"
  fi
}

confirm() {
  local prompt="$1"
  local reply

  if [[ "$AUTO_YES" == true ]]; then
    printf '%s [auto-yes]\n' "$prompt"
    return 0
  fi

  printf '%s [y/N] ' "$prompt"
  read -r reply

  [[ "$reply" == "y" || "$reply" == "Y" ]]
}

usage() {
  cat <<'EOF_USAGE'
Usage: deploy.sh [-y|--yes]

  -y, --yes   Automatically confirm upload and promotion prompts.
  -h, --help  Show this help.
EOF_USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes)
      AUTO_YES=true
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "unknown argument: $1"
      ;;
  esac
  shift
done

for cmd in ssh rsync curl stat; do
  command -v "$cmd" >/dev/null 2>&1 ||
    fail "required command not found: $cmd"
done

if command -v shasum >/dev/null 2>&1; then
  sha256_local() {
    shasum -a 256
  }
elif command -v sha256sum >/dev/null 2>&1; then
  sha256_local() {
    sha256sum
  }
else
  fail "neither shasum nor sha256sum is available"
fi

cd "$LOCAL_ROOT"

printf '\n===== 0. VERIFY LOCAL PUBLIC SOURCE =====\n'

LOCAL_ROOT_MODE="$(local_mode "$LOCAL_ROOT")"

printf 'local_root=%s\nlocal_root_mode=%s\n' \
  "$LOCAL_ROOT" \
  "$LOCAL_ROOT_MODE"

[[ "$LOCAL_ROOT_MODE" == "755" ]] ||
  fail "local deployment source root must be mode 755; found $LOCAL_ROOT_MODE (run: chmod 755 '$LOCAL_ROOT')"

printf 'local_root_permissions=PASS\n'

# Never publish placeholder copy (e.g. the lorem ipsum quote on a case study waiting for the client's words).
PLACEHOLDERS="$(grep -rIil --include='*.html' \
  --exclude-dir=_templates --exclude-dir=docs --exclude-dir=deploy --exclude-dir=scripts --exclude-dir=source-assets \
  'lorem ipsum' . || true)"
[[ -z "$PLACEHOLDERS" ]] ||
  fail "placeholder text (lorem ipsum) in: $(printf '%s ' $PLACEHOLDERS)"

printf 'placeholder_text=none\n'


printf '\n===== 1. VERIFY SSH CONNECTION =====\n'

SSH_HOST="$(ssh -n "$REMOTE" 'hostname')"
SSH_USER="$(ssh -n "$REMOTE" 'whoami')"

printf 'ssh_verified=yes\nhost=%s\nuser=%s\n' "$SSH_HOST" "$SSH_USER"

[[ "$SSH_HOST" == "web-prod-01" ]] ||
  fail "unexpected remote host: $SSH_HOST"

[[ "$SSH_USER" == "deploy-nathan" ]] ||
  fail "unexpected remote user: $SSH_USER"


printf '\n===== 2. VERIFY CURRENT PRODUCTION RELEASE =====\n'

CURRENT="$(ssh -n "$REMOTE" "readlink '$REMOTE_ROOT/current'")"

[[ "$CURRENT" == releases/* ]] ||
  fail "unexpected current symlink target: $CURRENT"

LINK_DEST="$REMOTE_ROOT/$CURRENT"

printf 'current=%s\n' "$CURRENT"

ssh -n "$REMOTE" "test -d '$LINK_DEST'" ||
  fail "current release target does not exist: $LINK_DEST"

printf 'current_target_exists=yes\n'


printf '\n===== 3. PREPARE DEPLOYMENT VARIABLES =====\n'

RELEASE="$(date -u +%Y%m%dT%H%M%SZ)"

printf 'current=%s\n' "$CURRENT"
printf 'link_dest=%s\n' "$LINK_DEST"
printf 'new_release=%s\n' "$RELEASE"

ssh -n "$REMOTE" "test -d '$LINK_DEST'" ||
  fail "link-dest does not exist"

printf 'link_dest_exists=yes\n'


printf '\n===== 4. DRY-RUN PUBLIC PAYLOAD =====\n'

rsync -a \
  --no-owner \
  --no-group \
  --delete \
  --itemize-changes \
  --dry-run \
  "${RSYNC_EXCLUDES[@]}" \
  --link-dest="$LINK_DEST" \
  ./ \
  "$REMOTE:$REMOTE_ROOT/releases/$RELEASE/"

printf '\nReview the dry-run above carefully.\n'

confirm "Upload this staged release?" || {
  ssh -n "$REMOTE" "\
    R='$REMOTE_ROOT/releases/$RELEASE'; \
    if [ -d \"\$R\" ] && \
       ! find \"\$R\" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then \
      rmdir \"\$R\"; \
    fi" || fail "could not clean empty dry-run release"

  printf 'empty_dry_run_release_cleanup=done\n'
  printf 'Deployment cancelled before upload.\n'
  exit 0
}


printf '\n===== 5. UPLOAD NEW RELEASE =====\n'

rsync -a \
  --no-owner \
  --no-group \
  --delete \
  --itemize-changes \
  --stats \
  "${RSYNC_EXCLUDES[@]}" \
  --link-dest="$LINK_DEST" \
  ./ \
  "$REMOTE:$REMOTE_ROOT/releases/$RELEASE/"

printf 'uploaded_release=%s\n' "$RELEASE"

AFTER_UPLOAD_CURRENT="$(ssh -n "$REMOTE" "readlink '$REMOTE_ROOT/current'")"

printf 'current=%s\n' "$AFTER_UPLOAD_CURRENT"

[[ "$AFTER_UPLOAD_CURRENT" == "$CURRENT" ]] ||
  fail "production changed before promotion"


printf '\n===== 6. VALIDATE STAGED RELEASE =====\n'

ssh -n "$REMOTE" "test -d '$REMOTE_ROOT/releases/$RELEASE'" ||
  fail "staged release missing"

printf 'release_exists=yes\n'


printf '\n----- Remote file inventory -----\n'

ssh -n "$REMOTE" \
  "find '$REMOTE_ROOT/releases/$RELEASE' -type f -printf '%P\n' | sort"


printf '\n----- Forbidden files -----\n'

ssh -n "$REMOTE" "\
  R='$REMOTE_ROOT/releases/$RELEASE'; \
  test ! -e \"\$R/README.md\" && \
  test ! -e \"\$R/deploy\" && \
  test ! -e \"\$R/docs\" && \
  test ! -e \"\$R/scripts\" && \
  test ! -e \"\$R/source-assets\" && \
  test ! -e \"\$R/_templates\" && \
  test ! -e \"\$R/.git\" && \
  test ! -e \"\$R/.gitignore\" && \
  ! find \"\$R\" \\( -name '.DS_Store' -o -name '.gitkeep' \\) -print -quit | grep -q ." ||
  fail "forbidden file or directory found in staged release"

printf 'forbidden_files=absent\n'


printf '\n----- Required public files -----\n'

for file in \
  index.html \
  script.js \
  quote-form.js \
  site-data.js \
  styles.css \
  pages.css \
  404.html \
  robots.txt \
  sitemap.xml \
  services/index.html \
  work/index.html \
  work/asap-plumbing/index.html \
  about/index.html \
  contact/index.html \
  privacy/index.html \
  terms/index.html \
  resume/Nathan-Brenton-Resume.pdf
do
  ssh -n "$REMOTE" \
    "test -f '$REMOTE_ROOT/releases/$RELEASE/$file'" ||
    fail "required public file missing: $file"
done

printf 'required_files=present\n'


printf '\n----- Release symlinks -----\n'

if ssh -n "$REMOTE" \
  "find '$REMOTE_ROOT/releases/$RELEASE' -type l -print -quit | grep -q ."
then
  fail "release_symlinks=FOUND"
fi

printf 'release_symlinks=none\n'


printf '\n----- Public permissions -----\n'

STAGED_ROOT_MODE="$(
  ssh -n "$REMOTE" \
    "stat -c '%a' '$REMOTE_ROOT/releases/$RELEASE'"
)"

printf 'staged_root_mode=%s\n' "$STAGED_ROOT_MODE"

[[ "$STAGED_ROOT_MODE" == "755" ]] ||
  fail "staged release root must be mode 755; found $STAGED_ROOT_MODE"

PERMISSION_VIOLATIONS="$(
  ssh -n "$REMOTE" "\
    R='$REMOTE_ROOT/releases/$RELEASE'; \
    find \"\$R\" \\( \
      -type d ! -perm 0755 -o \
      -type f ! -perm 0644 \
    \\) -printf '%m %y %P\\n' | sort"
)"

if [[ -n "$PERMISSION_VIOLATIONS" ]]; then
  printf '%s\n' "$PERMISSION_VIOLATIONS"
  fail "staged release contains unsafe public permissions"
fi

printf 'public_permissions=PASS\n'


printf '\n----- Byte-for-byte comparison -----\n'

CHECKSUM_DIFF="$(
  rsync -a \
    --checksum \
    --delete \
    --itemize-changes \
    --dry-run \
    --no-owner \
    --no-group \
    "${RSYNC_EXCLUDES[@]}" \
    ./ \
    "$REMOTE:$REMOTE_ROOT/releases/$RELEASE/"
)"

if [[ -n "$CHECKSUM_DIFF" ]]; then
  printf '%s\n' "$CHECKSUM_DIFF"
  fail "staged release differs from local public source"
fi

printf 'checksum_comparison=clean\n'


STILL_CURRENT="$(ssh -n "$REMOTE" "readlink '$REMOTE_ROOT/current'")"

printf 'current=%s\n' "$STILL_CURRENT"

[[ "$STILL_CURRENT" == "$CURRENT" ]] ||
  fail "production changed during staged validation"


printf '\nStaged release %s passed validation.\n' "$RELEASE"

confirm "Atomically promote this release to production?" || {
  printf 'Release remains staged but was not promoted: %s\n' "$RELEASE"
  exit 0
}


printf '\n===== 7. ATOMIC PROMOTION =====\n'

ssh -n "$REMOTE" "\
  ROOT='$REMOTE_ROOT'; \
  RELEASE='$RELEASE'; \
  OLD=\$(readlink \"\$ROOT/current\") || exit 1; \
  rm -f \"\$ROOT/.current-\$RELEASE\"; \
  ln -s \"releases/\$RELEASE\" \"\$ROOT/.current-\$RELEASE\" && \
  mv -Tf \"\$ROOT/.current-\$RELEASE\" \"\$ROOT/current\" && \
  printf 'previous=%s\ncurrent=%s\n' \
    \"\$OLD\" \
    \"\$(readlink \"\$ROOT/current\")\""

PROMOTED_CURRENT="$(ssh -n "$REMOTE" "readlink '$REMOTE_ROOT/current'")"

[[ "$PROMOTED_CURRENT" == "releases/$RELEASE" ]] ||
  fail "promotion did not point current at releases/$RELEASE"


printf '\n===== 8. LIVE PRODUCTION VALIDATION =====\n'

for url in \
  https://nathanbrenton.com/ \
  https://www.nathanbrenton.com/ \
  https://nathanbrenton.com/resume/Nathan-Brenton-Resume.pdf \
  https://nathanbrenton.com/assets/banner-desktop.webp
do
  printf '%s -> ' "$url"

  curl -fsS \
    -o /dev/null \
    -w 'http=%{http_code}\n' \
    "$url" ||
    fail "live endpoint failed: $url"
done


LOCAL_INDEX_HASH="$(
  sha256_local < index.html |
    awk '{print $1}'
)"

LIVE_INDEX_HASH="$(
  curl -fsS https://nathanbrenton.com/index.html |
    sha256_local |
    awk '{print $1}'
)"

printf 'local_index=%s\n' "$LOCAL_INDEX_HASH"
printf 'live_index=%s\n' "$LIVE_INDEX_HASH"

[[ "$LOCAL_INDEX_HASH" == "$LIVE_INDEX_HASH" ]] ||
  fail "live index.html does not match local source"


FINAL_CURRENT="$(ssh -n "$REMOTE" "readlink '$REMOTE_ROOT/current'")"

printf 'current=%s\n' "$FINAL_CURRENT"

[[ "$FINAL_CURRENT" == "releases/$RELEASE" ]] ||
  fail "production symlink does not match promoted release"


printf '\nDEPLOYMENT COMPLETE\n'
printf 'release=%s\n' "$RELEASE"
