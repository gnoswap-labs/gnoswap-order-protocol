#!/usr/bin/env bash
#
# Prepare the local toolchain at pinned versions:
#   1. check out gno at GNO_VERSION       -> tmp/gno
#   2. check out GnoSwap at GNOSWAP_VERSION -> tmp/gnoswap
#   3. build the gno CLI from tmp/gno      -> tmp/bin/gno
#
#   misc/bootstrap/bootstrap.sh
#
# Environment (defaults are pinned in the Makefile):
#   GNO_REPO         gno repository URL
#   GNO_VERSION      gno commit, tag, or branch
#   GNOSWAP_REPO     GnoSwap repository URL
#   GNOSWAP_VERSION  GnoSwap commit, tag, or branch
#   TMP_DIR          working directory (<repo>/tmp)
#   KEEPER_REPO      gnoswap-order-service repository URL (E2E only)
#   KEEPER_VERSION   its commit, tag, or branch; empty skips the checkout
#   FORCE=1          re-fetch and rebuild even if versions already match
#
# Each checkout's git data lives outside its work tree, in
# tmp/.bootstrap/<name>.git. Work trees have no .git, so editors do not treat
# them as nested repositories, while misc/setup can still restore them to the
# exact pinned state (reset --hard + clean -fdx) before relinking.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP_DIR="${TMP_DIR:-$ROOT/tmp}"
STATE_DIR="$TMP_DIR/.bootstrap"
GNO_REPO="${GNO_REPO:?GNO_REPO is required}"
GNO_VERSION="${GNO_VERSION:?GNO_VERSION is required}"
GNOSWAP_REPO="${GNOSWAP_REPO:?GNOSWAP_REPO is required}"
GNOSWAP_VERSION="${GNOSWAP_VERSION:?GNOSWAP_VERSION is required}"
FORCE="${FORCE:-0}"

log() { echo "==> $*"; }
die() { echo "error: $*" >&2; exit 1; }

# git_in runs git against a checkout whose git dir is kept in STATE_DIR.
git_in() {
  local name="$1"
  shift
  git --git-dir="$STATE_DIR/$name.git" --work-tree="$TMP_DIR/$name" "$@"
}

recorded() {
  local file="$STATE_DIR/$1.version" key="$2"
  [[ -f "$file" ]] && sed -n "s/^$key=//p" "$file"
}

# checkout fetches repo@version into tmp/<name> and pins the work tree to it.
checkout() {
  local name="$1" repo="$2" version="$3"
  local dest="$TMP_DIR/$name" gitdir="$STATE_DIR/$name.git"

  if [[ "$FORCE" != "1" && -d "$gitdir" && "$(recorded "$name" repo)" == "$repo" && "$(recorded "$name" version)" == "$version" ]]; then
    log "$name: $version already checked out ($(recorded "$name" commit | cut -c1-9))"
    return
  fi

  # Checkouts made by older bootstraps keep .git or a marker in the work tree.
  rm -rf "$dest/.git" "$dest/.bootstrap-version"
  mkdir -p "$dest"

  if [[ ! -d "$gitdir" ]]; then
    git init --quiet --bare "$gitdir"
    git --git-dir="$gitdir" config core.bare false
  fi
  git --git-dir="$gitdir" remote remove origin 2>/dev/null || true
  git --git-dir="$gitdir" remote add origin "$repo"

  log "$name: fetching $repo@$version"
  git_in "$name" fetch --quiet --depth 1 origin "$version" ||
    die "cannot fetch $version from $repo (commit SHAs need a server that allows fetching by SHA, e.g. GitHub)"
  git_in "$name" checkout --quiet --force --detach FETCH_HEAD
  git_in "$name" clean --quiet -fdx

  {
    echo "repo=$repo"
    echo "version=$version"
    echo "commit=$(git_in "$name" rev-parse HEAD)"
    echo "subject=$(git_in "$name" log -1 --format=%s)"
  } >"$STATE_DIR/$name.version"

  log "$name: $(recorded "$name" commit | cut -c1-9) $(recorded "$name" subject)"
}

build_gno() {
  local commit bin="$TMP_DIR/bin/gno"
  commit="$(recorded gno commit)"

  if [[ "$FORCE" != "1" && -x "$bin" && "$(cat "$STATE_DIR/gno-bin.commit" 2>/dev/null)" == "$commit" ]]; then
    log "gno CLI: already built from ${commit:0:9}"
    return
  fi

  log "gno CLI: building from ${commit:0:9} -> $bin"
  mkdir -p "$TMP_DIR/bin"
  (cd "$TMP_DIR/gno" && go build -o "$bin" ./gnovm/cmd/gno)
  echo "$commit" >"$STATE_DIR/gno-bin.commit"
}

command -v git >/dev/null || die "git not found"
command -v go >/dev/null || die "go not found"

mkdir -p "$STATE_DIR"

checkout gno "$GNO_REPO" "$GNO_VERSION"
checkout gnoswap "$GNOSWAP_REPO" "$GNOSWAP_VERSION"
# The DCA keeper is checked out only for the Docker E2E, which builds it.
if [[ -n "${KEEPER_VERSION:-}" ]]; then
  checkout order-service "${KEEPER_REPO:?KEEPER_REPO is required with KEEPER_VERSION}" "$KEEPER_VERSION"
fi
build_gno

log "bootstrap done"
