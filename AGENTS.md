# AGENTS.md

Packaging repo for Lemonade (Arch Linux). It holds `PKGBUILD`, two patches,
`release.sh` and metadata only. `makepkg` clones the Lemonade source into `./lemonade` (ignored
by git). `PKGBUILD` is the source of truth for version, tag and dependencies.

Derived from the Arch packaging
(`https://gitlab.archlinux.org/archlinux/packaging/packages/lemonade`) with
local changes. This repo has its own history: compare with `arch/main`, never
rebase onto it. Follow the
[Arch Package Guidelines](https://wiki.archlinux.org/title/Arch_package_guidelines).

## Local changes to keep

Re-check these after every merge from the Arch packaging:

- **Version and tag.** `pkgver` is the calendar version (`YYYY.WW.N`); `_tag`
  is `v${pkgver}` (stable) or `candidate-v${pkgver}` (candidate). Candidate
  refs go in `_tag`; `pkgver` cannot contain hyphens.
- **`.version` file** (written in `prepare()`). Upstream `tools/version.py`
  recognizes `vYYYY.WW.N` tags but not `candidate-v…`, so without the file it
  can generate a development version. `.version` has the highest priority and
  makes the binaries report exactly `${pkgver}`. It follows `pkgver`; leave it.
- **`nodejs`** (current release) instead of Arch's `nodejs-lts-*` in `makedepends`.
- **`options=(!debug)`** disables the separate debug package.
- **`BUILD_TESTING=OFF`** skips upstream test binaries the package neither runs
  nor installs. CMake needs Python for version detection.
- **Dependencies.** `libdrm` is also a server runtime dependency. The web
  launcher needs `jq` (port discovery); `xdg-utils` is optional (browser fallback).
- **`lemonade-sysusers.patch`** locks the service account.
- **`lemonade-web-app.patch`** renames the web launcher's icon to
  `lemonade-web-app`, so both packages can be installed together (otherwise
  both ship `/usr/share/pixmaps/lemonade-app.svg`). Keep it while that conflict exists.
- Both menu entries stay enabled.
- **Upstream license.** Both `package_lemonade-server()` and
  `package_lemonade-desktop()` install upstream `lemonade/LICENSE` to
  `/usr/share/licenses/${pkgname}/LICENSE` so redistributed binary packages
  include Apache-2.0 and all bundled third-party notices.
- `makepkg` (7.1) has no per-split-package build; `build()` always compiles the Tauri app.

## Update to a new release

Run from the repository root, as a regular user. Needs `base-devel`, `git`,
`pacman-contrib`, and `curl` + `jq` for the release query.

1. **Compare with Arch.**
   ```bash
   git remote add --no-tags arch https://gitlab.archlinux.org/archlinux/packaging/packages/lemonade.git  # once
   git fetch arch
   git diff HEAD arch/main -- PKGBUILD lemonade-sysusers.patch lemonade-web-app.patch
   ```
   `--no-tags` avoids importing Arch's unprefixed `YYYY.WW.N-1` tags into local
   refs. Integrate relevant Arch changes (`makedepends`, patches, `package_*()`)
   and keep the local changes above.

2. **Pick the ref.**
   ```bash
   curl -s 'https://api.github.com/repos/lemonade-sdk/lemonade/releases?per_page=10' \
     | jq -r '.[] | "\(.tag_name)\tprerelease=\(.prerelease)"'
   ```
   Prefer a stable tag. Use a candidate only when it holds a fix the stable
   release lacks. Check upstream `CMakeLists.txt` for dependency changes
   (from `v2026.51.5`, upstream uses OpenSSL 3.0+ instead of mbedTLS).
   To pin a commit instead, drop `_tag` and use `git+${url}.git#commit=<sha>` in `source`.

3. **Edit PKGBUILD.** Set `pkgver`, `pkgrel=1` and `_tag`. Increment `pkgrel`
   for packaging-only changes, or a different ref with the same `pkgver`, so
   pacman can tell the builds apart.

4. **Regenerate checksums and metadata.**
   ```bash
   updpkgsums
   makepkg --printsrcinfo > .SRCINFO
   ```
   Review the checksum changes. Repeat both commands after any patch edit.

5. **Check the patches** against the selected ref before the long build.
   `./lemonade` is the git cache from `updpkgsums`/`makepkg` (default `SRCDEST`;
   adjust if overridden).
   ```bash
   (
     set -e -o pipefail
     REPO=$PWD
     ref=v2026.45.3                  # the selected tag or commit
     checkdir=$(mktemp -d)
     trap 'rm -rf -- "$checkdir"' EXIT
     git --git-dir="$REPO/lemonade" archive --format=tar "$ref" | tar -x -C "$checkdir"
     cd "$checkdir"
     patch -Np1 --fuzz=0 --dry-run -i "$REPO/lemonade-sysusers.patch"
     patch -Np1 --fuzz=0 --dry-run -i "$REPO/lemonade-web-app.patch"
   )
   ```
   An offset or fuzz means: inspect where the hunk landed. Fix failed or
   misplaced hunks, then repeat step 4.

6. **Check Node.** The PKGBUILD declares `nodejs` (current, not the LTS Arch uses) and `npm`; it
   needs neither vite-plus nor an exact Node version. A custom Node on `PATH`
   does not satisfy makepkg's dependency check: install the declared packages.

7. **Build, install, verify.**
   ```bash
   makepkg --syncdeps --log
   makepkg --packagelist                  # archive paths (honors PKGDEST)
   sudo pacman -U <lemonade-server archive> <lemonade-desktop archive>
   lemond --version && lemonade --version    # both → pkgver
   sudo systemctl daemon-reload
   sudo systemctl restart lemond             # enable --now does not restart a running daemon
   systemctl status lemond
   ```
   Published archives must carry a `PACKAGER` value (not `Unknown Packager`):
   set `PACKAGER="Walter Souto <357932+wsouto@users.noreply.github.com>"` in
   `~/.config/pacman/makepkg.conf` or pass it inline to `makepkg`.
   Use `makepkg --force` only to replace archives of the same version.
   An old `lemonade-debug` archive may remain from an earlier build.

**Packaging-only change** (packaging functions or runtime dependencies), with
the build directories still present: `makepkg -R -f --noconfirm`, then
reinstall. It skips `prepare()` and `build()`; changes to patches, source,
build-time dependencies or build flags need the full build.

## Before committing

```bash
bash -n PKGBUILD
makepkg --printsrcinfo | diff -u .SRCINFO -
git diff --check
reuse lint
```

`.gitignore` ignores everything by default. Add `!<file>` for each new tracked
file, and list it in `REUSE.toml`. Package archives and `src/`, `pkg/` stay out of git.

## Cut a release

Packages are built and published locally to GitHub Releases via
[release.sh](release.sh) (no GitHub Actions CI build).

- **Prerequisites:** `gh` authenticated to `wsouto/lemonade-pkgbuild`, a clean
  working tree on `main` pushed to `origin/main`, and locally built
  `.pkg.tar.zst` archives matching `PKGBUILD` with `PACKAGER` set.
- **Commands:**
  ```bash
  ./release.sh --dry-run    # preview tag, assets, checksums and release notes
  ./release.sh              # tag v<pkgver>-<pkgrel>, push tag, publish GitHub Release
  ./release.sh --draft      # create a draft release without pushing a git tag yet
  ```
- `_tag=candidate-v...` automatically marks the GitHub Release as `--prerelease`.
- If an upload fails after tagging, re-running `./release.sh` safely reuses an
  existing local or remote `v<pkgver>-<pkgrel>` tag as long as it points to `HEAD`.

User-facing text belongs in [README.md](README.md); keep this file for maintenance.
