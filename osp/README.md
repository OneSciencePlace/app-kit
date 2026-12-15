# osp/ — the build tools

Two scripts that every image built on an OSP base image runs at build time:
`install.sh` installs the image's own packages and hooks, and
`finish-build.sh` looks the finished image over. They come from the kit, at
`/app/osp/` in its image, and a base image (app-novnc, app-jupyter) copies
them in. This file is also in the base, at `/app/osp/README.md`.

The first part is for anyone building an image on a base; the second, from
"Making a base image", for whoever maintains a base.

## Building an image on a base

The whole `Dockerfile`:

```dockerfile
FROM ghcr.io/onescienceplace/<the base>:<version>@sha256:<digest>
COPY . /tmp/osp/
RUN /app/osp/install.sh /tmp/osp
# your own build steps, if any (a download by checksum, a tutorial file)
RUN /app/osp/finish-build.sh          # always the last line
```

Pin the base by its version and the Docker image's digest (not the `.sif`'s).
Your own steps go between the two scripts, and `finish-build.sh` stays the
last line, run as root: no `USER` line before it.

### Your folder

`install.sh` reads the folder it is given (the repository, copied to
`/tmp/osp`):

| What | Holds |
|---|---|
| `apt.txt` | system packages, by their names in the base's distribution (Ubuntu or Debian), one or more per line; `#` starts a comment. A package's configuration file the base already has is kept, not replaced by the package's |
| hook folders | the folders the base lists in `/app/osp/hook-dirs`: `session.d/` in every base, `desktop.d/` and `menu.d/` in a desktop base |
| the base's own files | whatever the base's own install steps read: app-jupyter's `requirements.txt`, app-novnc's `start.txt` (the base's README) |

Everything is optional. Files in a hook folder whose name starts with
`README` are left out, and so are hidden files (`.gitkeep`). To see a base's
hook folders: `docker run --rm --entrypoint cat <the base> /app/osp/hook-dirs`.

### Hooks

A hook is a small bash file that the base's entrypoint sources at the start of
every session, in name order: `session.d/` before anything else starts, a
desktop's `desktop.d/` once the display is there. Use one to set an
environment variable a program needs, to copy a file into the working
directory, or to start a program of your own. Some folders hold other files
than hooks: a desktop's `menu.d/` holds entries for its menu.

- **Name it `NN-name.sh`.** `NN`, two digits, sets the order; the base's
  README says which numbers are its own and which are yours.
- **What a hook may rely on is the base's**: its README lists the functions
  and variables (`osp_spawn` and `OSP_WORK_DIR`, say) and says, by its
  version, when the list grows. Rely on nothing else.
- **It is sourced by bash with `set -eu` and `umask 077`**: an unset variable
  or a failing command stops the session from starting. Names starting with `_` are free for its own use.

A hook should:

- **be quick and quiet**: one line on stdout saying what it did;
- **keep what the job set**: `"${NAME:-default}"`, so an app definition can
  still choose otherwise.

### What the scripts check

They print a `WARNING` for each problem and carry on. Read the warnings: they
mean sessions that will not start.

`install.sh` warns about a name in `apt.txt` that is not a package name, a
hook folder the base does not have, a hook whose name is not `NN-name.sh`,
one that is not valid bash or has Windows line ends, and one that replaces a
file the base already has. It fails the build only when `apt-get`, or one of
the base's own install steps, cannot install what was asked for.

`finish-build.sh` runs the base's own checks, then:

- what the kit's session files need (`/app/web/check-deps.sh`);
- every hook is valid bash;
- every file under `/app` can be read by an ordinary user (a `COPY` keeps the
  modes of your checkout: add `RUN chmod -R a+rX /app` if it warns);
- **setuid and setgid bits stripped**; `RUN OSP_KEEP_SETUID=1
  /app/osp/finish-build.sh` keeps them.

## Making a base image

A base copies the build tools from the kit, adds its own steps in the folders
the tools run, and ends with `finish-build.sh --record-base`:

```dockerfile
FROM ghcr.io/onescienceplace/app-kit:<version>@sha256:<digest> AS kit
FROM ubuntu:26.04@sha256:<digest>
# ... the base's packages ...
COPY --from=kit /app/web/ /app/web/
COPY --from=kit /app/osp/ /app/osp/
COPY osp/ /app/osp/            # hook-dirs, install.d/, finish.d/, its hooks
# ... its entrypoint at /app/entrypoint.sh, modes ...
RUN /app/osp/finish-build.sh --record-base
```

| File in `/app/osp/` | What the base puts there |
|---|---|
| `hook-dirs` | its hook folders, one per line: `<folder> <kind> [<directory>]`. `<folder>` is the name in an image's repository (`session.d`); `<kind>` is `hooks` (bash files, `NN-name.sh`, checked with `bash -n`) or `files` (anything else, `NN-name`); `<directory>` is where they go in the image, by default `/app/osp/<folder>`. `#` starts a comment |
| `install.d/*.sh` | its own install steps, run by `install.sh` with bash, in name order, after the hooks, each given the image's folder as `$1` (app-jupyter: `requirements.txt` under its constraints). A step prints `WARNING` lines for problems and exits non-zero only when it cannot install what was asked: that fails the build |
| `finish.d/*.sh` | its own checks, run by `finish-build.sh` with bash, in name order. A check prints what it found and exits non-zero when that is a problem: `finish-build.sh` then counts a warning and goes on |
| its hooks | in the directories `hook-dirs` names, where its entrypoint sources them |

The entrypoint sources the hooks; the tools only install and check them. What
a hook may rely on is part of the base's interface, in its README and its
versions: a MINOR release when it grows, MAJOR when anything is taken away.

`--record-base` writes `/app/osp/manifest.sha256`, the checksums of the
base's entrypoint (`/app/entrypoint.sh`), `/app/web/`, `/app/osp/` and the
files in its hook directories. A base built on another base (both with
`--record-base`) records its own.

## Versions

The build tools are part of the kit (since `1.5.0`), and reach a base when
its `Dockerfile` names a new kit; an image built on the base gets them with
the base. What each version changed is in the kit's `CHANGELOG.md`.
