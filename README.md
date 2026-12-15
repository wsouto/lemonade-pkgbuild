# lemonade-pkgbuild

Arch Linux PKGBUILD for [Lemonade](https://github.com/lemonade-sdk/lemonade),
a local AI server and app that runs LLMs on your own GPUs and NPUs.

> **Unofficial.** This packaging is not affiliated with or endorsed by the
> Lemonade project or Arch Linux. It is not published to the AUR.

## Quick Start

### Prebuilt packages (GitHub Releases)

Prebuilt `x86_64` packages are published on
[GitHub Releases](https://github.com/wsouto/lemonade-pkgbuild/releases/latest);
each release attaches `lemonade-server`, `lemonade-desktop`, `SHA256SUMS`, and
copy-pasteable commands for that version.

```bash
# Download lemonade-server-*.pkg.tar.zst, lemonade-desktop-*.pkg.tar.zst and
# SHA256SUMS from the latest release, then verify and install:
sha256sum -c SHA256SUMS
sudo pacman -U ./lemonade-server-*.pkg.tar.zst ./lemonade-desktop-*.pkg.tar.zst
sudo systemctl enable --now lemond    # on upgrade: sudo systemctl daemon-reload && sudo systemctl restart lemond
lemonade --version
```

- Packages are unsigned and verified via `SHA256SUMS`. Download them locally
  first rather than passing a URL to `pacman -U` (Arch and Omarchy require
  signatures for remote `pacman -U <url>` installs by default via
  `RemoteFileSigLevel`, while allowing local files via
  `LocalFileSigLevel = Optional`).
- To install only one package, download only that archive and verify with
  `sha256sum --ignore-missing -c SHA256SUMS`.
- Prebuilt archives are built locally on Omarchy (`x86_64`). If `pacman` or
  `lemond` reports a shared library mismatch on a different Arch snapshot,
  build from source below instead.

### Build from source

```bash
sudo pacman -S --needed base-devel git
git clone https://github.com/wsouto/lemonade-pkgbuild.git
cd lemonade-pkgbuild
makepkg -si                       # download, build and install both packages
sudo systemctl enable --now lemond
lemonade --version
```

This repository holds only the packaging files. `makepkg` downloads the
Lemonade source itself, at the release tag set in [PKGBUILD](PKGBUILD)
(`_tag`), into `./lemonade`.

- Run `makepkg` as a regular user, not root.
- The first build needs network access (npm, Rust crates, CMake downloads) and
  takes a while.
- To install only one package, run `makepkg`, then
  `sudo pacman -U <archive>` with a path from `makepkg --packagelist`.
- To upgrade: `git pull && makepkg -si`, then `sudo systemctl restart lemond`.

## What you get

Two packages, built together:

| Package | Contents |
| --- | --- |
| `lemonade-server` | `lemond` (daemon), `lemonade` (CLI), `lemonade-web-app` (browser launcher), `lemond.service` |
| `lemonade-desktop` | `lemonade-app` (native Tauri app) |

Both packages add a menu entry: "Lemonade App" (native) and "Lemonade Web App"
(browser). The old `lemonade-server` binary name no longer exists.

## Why this exists

Lemonade releases often. Some Arch-based distributions, Omarchy among them,
deliberately hold new releases for a while as a stability policy, so their
repositories can lag upstream by several versions. Arch's official
repositories usually pick up new releases quickly.

This PKGBUILD follows upstream release tags directly, for people who want a
current Lemonade on a distribution that is behind. If your repositories already
ship a recent `lemonade`, prefer that package.

## Configuration

For the system service, persistent server settings such as `port`, `host` and
`models_dir` live in `/var/lib/lemonade/config.json` by default. The service
sets `StateDirectory=lemonade`, which takes precedence over the service user's
home directory. For a manually launched daemon, the default is
`${XDG_CONFIG_HOME:-$HOME/.config}/lemonade/config.json`; `lemond --help`
documents the positional `config_dir` override.

A user service is also installed. For a daemon running as your own user, use
`systemctl --user enable --now lemond`; its optional environment file is
`~/.config/lemonade/lemond.conf` (or under `$XDG_CONFIG_HOME`). Choose either the
system service or the user service for the default port to avoid a port conflict.

Use `lemonade config` to inspect the running server's settings and
`lemonade config set --help` for the update syntax.

`/etc/default/lemond` is for supported environment variables such as `HF_TOKEN`,
`LEMONADE_API_KEY` and `LEMONADE_ADMIN_API_KEY`, not port/model settings.
`backup=(etc/default/lemond)` tells pacman to preserve changes to that file on
upgrade. Restart the service after changing its environment.

## Menu entries

Both apps connect to a running server; opening a menu entry does not enable the
systemd service. The native app can also connect to a remote server and does not
require the local server package. For local use, install `lemonade-server` and
start one of the services described above.

The web launcher requires `jq` to discover the server port. It prefers
available Chromium-based browsers with `--app`; if none is available, it uses
`xdg-open`, provided by the optional `xdg-utils` package.

To keep only one entry:

- **Native app only:** add
  `rm -f "${pkgdir}/usr/share/applications/lemonade-web-app.desktop"` to
  `package_lemonade-server()` in the PKGBUILD, after the `cmake --install` line.
- **Web app only:** `sudo pacman -Rns lemonade-desktop`.
- **Hide the web entry, keep it working:** add
  `printf '\nNoDisplay=true\n' >> "${pkgdir}/usr/share/applications/lemonade-web-app.desktop"`
  to `package_lemonade-server()`, after `cmake --install`.

After a PKGBUILD edit, run `makepkg -R -f --noconfirm` and reinstall
`lemonade-server`.

## Troubleshooting

- **The build fails with mbedTLS errors.** If `pacman -Q mbedtls` shows v4 and
  the Lemonade release predates mbedTLS 4 support, the build fails. Use a newer
  release tag (see [AGENTS.md](AGENTS.md)).
- **The build cannot download anything.** The first build fetches Rust crates,
  npm packages and some CMake dependencies; allow network access.

## Maintaining

Updating to a new Lemonade release, and the reasons behind the local changes:
see [AGENTS.md](AGENTS.md).

## License

The packaging files in this repository (PKGBUILD, patches, `release.sh`,
README and metadata) are licensed under [0BSD](LICENSE). Lemonade itself
keeps its own license (Apache-2.0, with third-party notices installed to
`/usr/share/licenses/<pkgname>/LICENSE` by both packages); see the upstream
repository.
