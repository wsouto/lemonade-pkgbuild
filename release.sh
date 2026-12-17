#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$SCRIPT_DIR"

usage() {
  cat <<'EOF'
Usage: ./release.sh [--dry-run] [--draft] [--prerelease]

Validate the repository and locally built packages, tag v<pkgver>-<pkgrel>,
and publish a GitHub Release with the package archives and SHA256SUMS.

Options:
  --dry-run     Run all checks and print what would be published without tagging or uploading
  --draft       Create a draft GitHub Release targeting HEAD (does not push a git tag)
  --prerelease  Mark the release as a prerelease (automatic for candidate-* upstream tags)
  -h, --help    Show this help message
EOF
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

dry_run=0
draft=0
prerelease=0

while (($# > 0)); do
  case "$1" in
    --dry-run)    dry_run=1 ;;
    --draft)      draft=1 ;;
    --prerelease) prerelease=1 ;;
    -h|--help)    usage; exit 0 ;;
    *)            printf 'error: unknown option: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

for cmd in git makepkg gh sha256sum pacman bsdtar reuse; do
  command -v "$cmd" >/dev/null 2>&1 || die "missing required command: $cmd"
done

# 1. Packaging & repository lint checks (mirrors AGENTS.md "Before committing")
bash -n PKGBUILD
bash -n release.sh
makepkg --printsrcinfo | diff -u .SRCINFO - >/dev/null \
  || die ".SRCINFO is out of date; run: makepkg --printsrcinfo > .SRCINFO"
git diff --check
if ! reuse_out=$(reuse lint 2>&1); then
  printf '%s\n' "$reuse_out" >&2
  die "reuse lint failed"
fi

# 2. Git state & remote verification
[[ -z "$(git status --porcelain)" ]] \
  || die "working tree is not clean; commit or discard changes before releasing"

branch=$(git symbolic-ref --short HEAD 2>/dev/null || true)
[[ "$branch" == "main" ]] \
  || die "releases must be cut from branch 'main' (current: ${branch:-detached HEAD})"

origin_url=$(git remote get-url origin)
gh_repo=$(printf '%s\n' "$origin_url" \
  | sed -E 's#^(https?://|ssh://git@)github\.com/##; s#^git@github\.com:##; s#\.git$##; s#/$##')
[[ "$gh_repo" == */* && "$gh_repo" != *:* ]] \
  || die "could not derive GitHub owner/repo from origin URL: $origin_url"

head_sha=$(git rev-parse HEAD)
remote_main_sha=$(git ls-remote origin refs/heads/main | awk '{print $1}')
[[ -n "$remote_main_sha" && "$head_sha" == "$remote_main_sha" ]] \
  || die "HEAD ($head_sha) does not match origin/main (${remote_main_sha:-missing}); push main first"

# 3. Extract metadata from PKGBUILD
pkgbase="" pkgver="" pkgrel="" epoch="" upstream_tag="" upstream_url="" source0=""
eval "$(bash -c '
  set -euo pipefail
  source ./PKGBUILD
  printf "pkgbase=%q\n" "${pkgbase:-}"
  printf "pkgver=%q\n" "${pkgver:-}"
  printf "pkgrel=%q\n" "${pkgrel:-}"
  printf "epoch=%q\n" "${epoch:-}"
  printf "upstream_tag=%q\n" "${_tag:-}"
  printf "upstream_url=%q\n" "${url:-}"
  printf "source0=%q\n" "${source[0]:-}"
')"

[[ -n "$pkgver" && -n "$pkgrel" ]] || die "failed to read pkgver/pkgrel from PKGBUILD"

fullver="${pkgver}-${pkgrel}"
expected_pkgver="${epoch:+${epoch}:}${fullver}"
release_tag="v${fullver}"
title="${pkgbase:-lemonade} ${fullver}"

if [[ "$upstream_tag" == candidate-* ]]; then
  prerelease=1
fi

if [[ -n "$upstream_tag" ]]; then
  upstream_ref_md="[\`${upstream_tag}\`](${upstream_url}/releases/tag/${upstream_tag})"
elif [[ "$source0" =~ \#commit=([0-9a-fA-F]+) ]]; then
  commit_sha="${BASH_REMATCH[1]}"
  upstream_ref_md="commit [\`${commit_sha:0:12}\`](${upstream_url}/commit/${commit_sha})"
else
  upstream_ref_md="${upstream_url}"
fi

# 4. Verify built package archives
mapfile -t pkg_files < <(makepkg --packagelist)
((${#pkg_files[@]} > 0)) || die "makepkg --packagelist returned no packages"

for pkg in "${pkg_files[@]}"; do
  [[ -f "$pkg" ]] \
    || die "missing package archive: $pkg (build first with: makepkg --syncdeps --log)"

  pkginfo=$(bsdtar -xOf "$pkg" .PKGINFO)
  pkg_ver=$(sed -n 's/^pkgver = //p' <<< "$pkginfo" | head -n1)
  pkg_packager=$(sed -n 's/^packager = //p' <<< "$pkginfo" | head -n1)

  [[ "$pkg_ver" == "$expected_pkgver" ]] \
    || die "$(basename "$pkg") has pkgver '$pkg_ver', expected '$expected_pkgver'"

  if [[ -z "$pkg_packager" || "$pkg_packager" == "Unknown Packager" ]]; then
    die "$(basename "$pkg") has Packager='$pkg_packager'. Set PACKAGER in ~/.config/pacman/makepkg.conf or repackage with: PACKAGER='Walter Souto <357932+wsouto@users.noreply.github.com>' makepkg -R -f --noconfirm"
  fi
done

# 5. Verify GitHub auth, release non-existence, and tag safety
gh auth status >/dev/null 2>&1 || die "gh is not authenticated; run: gh auth login"

if gh release view "$release_tag" --repo "$gh_repo" >/dev/null 2>&1; then
  die "GitHub release $release_tag already exists on $gh_repo (bump pkgrel or pkgver for a new release)"
fi

if ((! draft)); then
  if git rev-parse -q --verify "refs/tags/${release_tag}" >/dev/null; then
    local_tag_sha=$(git rev-list -n 1 "refs/tags/${release_tag}")
    [[ "$local_tag_sha" == "$head_sha" ]] \
      || die "local tag $release_tag points to $local_tag_sha, not HEAD ($head_sha)"
  fi

  remote_tag_refs=$(git ls-remote origin "refs/tags/${release_tag}" "refs/tags/${release_tag}^{}")
  if [[ -n "$remote_tag_refs" ]]; then
    remote_tag_sha=$(awk '$2 ~ /\^\{\}$/ { peeled = $1 } $2 !~ /\^\{\}$/ { direct = $1 } END { print (peeled != "" ? peeled : direct) }' <<< "$remote_tag_refs")
    [[ "$remote_tag_sha" == "$head_sha" ]] \
      || die "remote tag $release_tag on origin points to $remote_tag_sha, not HEAD ($head_sha)"
  fi
fi

# 6. Generate SHA256SUMS (basenames only) and RELEASE_NOTES.md
tmpdir=$(mktemp -d)
trap 'rm -rf -- "$tmpdir"' EXIT

: > "$tmpdir/SHA256SUMS"
pkg_basenames=()
for pkg in "${pkg_files[@]}"; do
  base=$(basename -- "$pkg")
  pkg_basenames+=("$base")
  (cd -- "$(dirname -- "$pkg")" && sha256sum -- "$base") >> "$tmpdir/SHA256SUMS"
done

os_pretty="Arch Linux"
os_ver=""
if [[ -r /etc/os-release ]]; then
  os_pretty=$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-Arch Linux}")
  os_ver=$(. /etc/os-release && printf '%s' "${VERSION_ID:-}")
fi
if [[ -n "$os_ver" && "$os_pretty" != *"$os_ver"* ]]; then
  os_label="${os_pretty} ${os_ver}"
else
  os_label="${os_pretty}"
fi

lib_versions=()
for dep in openssl libwebsockets glibc webkit2gtk-4.1; do
  if ver=$(pacman -Q "$dep" 2>/dev/null); then
    lib_versions+=("\`${ver}\`")
  fi
done
lib_summary=""
if ((${#lib_versions[@]} > 0)); then
  printf -v lib_summary '%s, ' "${lib_versions[@]}"
  lib_summary=${lib_summary%, }
fi

base_url="https://github.com/${gh_repo}/releases/download/${release_tag}"

{
  printf 'Unofficial prebuilt Arch Linux packages for Lemonade %s (packaging release `%s`).\n\n' \
    "$upstream_ref_md" "$release_tag"

  if ((prerelease)); then
    printf '> **Prerelease:** Built from an upstream candidate/prerelease reference.\n\n'
  fi

  printf '## Install or Upgrade\n\n'
  printf 'Packages are unsigned and verified via `SHA256SUMS`. Download them locally first (Arch/Omarchy require signatures for remote `pacman -U <url>` installs by default, while allowing local files):\n\n'
  printf '```bash\n'
  printf 'BASE="%s"\n' "$base_url"
  for base in "${pkg_basenames[@]}"; do
    printf 'curl -fLO "$BASE/%s"\n' "$base"
  done
  printf 'curl -fLO "$BASE/SHA256SUMS"\n'
  printf 'sha256sum -c SHA256SUMS\n\n'
  printf '# Install or upgrade both packages (omit lemonade-desktop for server only)\n'
  printf 'sudo pacman -U'
  for base in "${pkg_basenames[@]}"; do
    printf ' ./%s' "$base"
  done
  printf '\n\n'
  printf '# First install:\n'
  printf 'sudo systemctl enable --now lemond\n'
  printf '# On upgrade:\n'
  printf 'sudo systemctl daemon-reload && sudo systemctl restart lemond\n'
  printf '```\n\n'

  printf '## Build Environment\n\n'
  printf -- '- Built locally on **%s** (`x86_64`) against %s.\n' "$os_label" "${lib_summary:-system libraries}"
  printf -- '- If `pacman` or `lemond` reports a shared library mismatch on a different Arch snapshot, build from source with `makepkg -si` instead.\n\n'

  printf '## Checksums (`SHA256SUMS`)\n\n'
  printf '```text\n'
  cat "$tmpdir/SHA256SUMS"
  printf '```\n'
} > "$tmpdir/RELEASE_NOTES.md"

if ((dry_run)); then
  printf '=== DRY RUN ===\n'
  printf 'Repository : %s\n' "$gh_repo"
  printf 'Tag        : %s\n' "$release_tag"
  printf 'Commit     : %s\n' "$head_sha"
  printf 'Title      : %s\n' "$title"
  printf 'Draft      : %s\n' "$( ((draft)) && echo yes || echo no )"
  printf 'Prerelease : %s\n' "$( ((prerelease)) && echo yes || echo no )"
  printf 'Assets     :\n'
  for pkg in "${pkg_files[@]}"; do
    printf '  - %s\n' "$pkg"
  done
  printf '  - %s (generated)\n\n' "$tmpdir/SHA256SUMS"
  printf '=== RELEASE NOTES ===\n'
  cat "$tmpdir/RELEASE_NOTES.md"
  exit 0
fi

gh_args=(
  release create "$release_tag"
  --repo "$gh_repo"
  --title "$title"
  --notes-file "$tmpdir/RELEASE_NOTES.md"
)
if ((prerelease)); then
  gh_args+=(--prerelease)
fi

if ((draft)); then
  gh_args+=(--draft --target "$head_sha")
else
  if ! git rev-parse -q --verify "refs/tags/${release_tag}" >/dev/null; then
    git tag -a "$release_tag" -m "${title}"
  fi
  git push origin "refs/tags/${release_tag}"
  gh_args+=(--verify-tag)
fi

gh "${gh_args[@]}" "${pkg_files[@]}" "$tmpdir/SHA256SUMS"
