# app-kit

The shared session files of OSP's interactive apps, and the build tools of
its base images, published as a files-only image,
`ghcr.io/onescienceplace/app-kit`. Every web and desktop app in the
`app-*` family (JupyterLab, the VNC desktops, FlexServ, Texera) copies them
from this image instead of keeping its own copy, so there is one gate, one
session directory and one supervisor, written once and pinned by every app.

What they do:

- **the gate**: an nginx in front of the app, which lets the browser in with
  the session's link;
- **the session directory**: a fresh folder for the session's sockets and
  settings, and the session's variables, checked;
- **the supervisor**: starts the session's programs, watches them, and stops
  all of them when the session ends;
- **a private network**, for an app whose servers cannot use Unix sockets.

How an app uses them and what each variable means:
[web/README.md](web/README.md) (also in the image, at `/app/web/README.md`).

Batch apps take nothing from the kit.

The image also holds **the build tools** (since `1.5.0`), at `/app/osp/`: a
base image (app-novnc, app-jupyter) copies them in, and every image built on
that base runs them, so a child's `Dockerfile` is three lines:
`install.sh` installs its packages and hooks, `finish-build.sh` looks the
finished image over and strips setuid bits. Both warn rather than fail.
[osp/README.md](osp/README.md) is their contract, for image authors and for
whoever maintains a base.

## Using it

In an app's `Dockerfile`, pinned by tag and digest:

```dockerfile
FROM ghcr.io/onescienceplace/app-kit:<version>@sha256:<digest> AS kit
FROM ubuntu:26.04@sha256:<digest>
# ... the app's packages, nginx and bash among them ...
COPY --from=kit /app/web/ /app/web/
RUN /app/web/check-deps.sh
```

The files arrive at `/app/web/` with their modes set. `check-deps.sh` warns,
in the build log, of anything the image lacks that the files need (it never
fails the build). An app in a private network runs
`RUN /app/web/check-deps.sh session gate supervisor private-net`.

The kit is text, so it works on any Linux base image of any architecture that
has the tools it calls: a POSIX shell, nginx with `auth_request`, `envsubst`,
bash 5.1 or later and `setsid` (the table at the top of
[web/README.md](web/README.md)).

## Versions

Releases are git tags `v<version>` here, published as `app-kit:<version>`;
[CHANGELOG.md](CHANGELOG.md) says what each changed. The digest to pin is in
the release run's summary (the **Actions** tab).

- **Pin a version and its digest**, never `latest`.
- **A fix reaches an app only when the app moves to it**: its `FROM` line
  names the new version and digest, and the app is rebuilt and tested.
  Nothing changes in an app until then.

## Files

| File | What it is |
|---|---|
| `web/` | the kit: the files copied into every interactive app, and their contract (`web/README.md`) |
| `osp/` | the build tools, copied into base images, and their contract (`osp/README.md`) |
| `Dockerfile` | the image: `web/`'s files at `/app/web/`, `osp/`'s at `/app/osp/`, nothing else |
| `.github/workflows/kit.yml` | builds and publishes the image on a `v*` tag, or `sha-<short>` on a manual run |
| `CHANGELOG.md` | what each version changed |
| `docs/maintaining.md` | changing the kit and releasing it |
