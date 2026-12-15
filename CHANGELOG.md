# Changelog

Each version is a git tag `v<version>` and the image
`ghcr.io/onescienceplace/app-kit:<version>`. A version changes nothing in an
app until the app's `Dockerfile` names it.

## 1.5.1 (2026-12-14)

`app-kit:1.5.1@sha256:c8f58fe41317384813900c408fbd618c2f531c4e1a983405a61f223a226a255a`

The session files work as in 1.5.0; their comments and `web/README.md` are
rewritten.

- **`finish-build.sh`** strips setuid and setgid bits and says so
  (`stripped`, or `kept` with `OSP_KEEP_SETUID=1`), without listing files. It
  no longer compares an image with the base's `/app/osp/manifest.sha256`; a
  base's `--record-base` still writes that file.
- `private-net.sh`'s log lines reworded.
- `osp/README.md` and `web/README.md` rewritten.

## Earlier versions

- **1.5.0** (2026-12-14): the build tools of OSP's base images, at
  `/app/osp/`: `install.sh <folder>` (an image's `apt.txt`, its hooks in the
  folders its base lists in `/app/osp/hook-dirs`, then the base's own steps;
  a configuration file the base already holds is kept when a package installs
  it) and `finish-build.sh` (the base's own checks, `check-deps.sh`, the
  hooks, every file under `/app` readable, setuid and setgid bits stripped;
  `--record-base` for a base's last line). The session files unchanged.
- **1.4.0** (2026-12-14): the first release from this repository. The launch
  check accepts a program's file name, and for a script the script's file
  name, as well as the kernel's name for it (a wrapper script needs no closing
  `exec`, names longer than 15 characters work, an amd64 image runs under
  emulation on Apple Silicon). A cancel during start-up also stops a service
  that was started but not yet registered. The session's cache folder chosen by
  `session-env.sh` is removed when the session ends, and then the session's
  folder under `$TMPDIR` if nothing else is in it. The gate is used as before.
- **1.3.0** (2026-12-11): the gate's opt-in settings `OSP_APP_BEARER`,
  `OSP_APP_UPSTREAM_TOKEN_FILE` (with `osp_secret_file`) and
  `OSP_APP_TOKEN_STORAGE_KEY`; a private network for an app whose servers
  cannot use Unix sockets (`private-net.sh`, `osp-netns.py`, `osp-egress.py`,
  `OSP_PRIVATE_NET`, `OSP_PYTHON`); a persistent home in `web/README.md`.
- **1.2.0** (2026-11-27): `check-deps.sh` reports what is missing as warnings
  and exits `0`.
- **1.1.0** (2026-11-12): the first kit image: `web/` as a files-only image
  that apps copy from; the app on `$OSP_APP_SOCK_DIR/app.sock` behind the
  gate; `check-deps.sh`.

Versions up to 1.3.0 were built in app-template, where the kit lived until
December 2026.
