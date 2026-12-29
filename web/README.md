# web/ — the session files of interactive apps

The session files for any `app-*` image that serves a browser UI: JupyterLab,
RStudio, noVNC, ParaView layered on VNC. They live here, in the `app-kit`
repository, and reach every app through its image
`ghcr.io/onescienceplace/app-kit`, built from this directory (the repository's
`Dockerfile`):

```dockerfile
FROM ghcr.io/onescienceplace/app-kit:<version>@sha256:<digest> AS kit
FROM ubuntu:26.04@sha256:<digest>
# ...
COPY --from=kit /app/web/ /app/web/
```

They arrive at `/app/web/` with their modes set. Batch apps take none of it.
The same image holds the build tools of OSP's base images, at `/app/osp/`
(`osp/README.md` in the repository).

The files are text, so the kit works with any Linux base image of any
architecture that has what they call:

| Part | Needs |
|---|---|
| `session-env.sh` | POSIX `sh`, `id`, `mkdir`, `chmod`, `mktemp`, `od`, `tr`, `/proc` (BusyBox is enough) |
| `token-gate.sh`, `nginx.conf.template` | nginx built with `http_auth_request_module`; `envsubst`; `sed` (nginx older than 1.19.5 works too, without `-e stderr`) |
| `supervise.sh` | bash ≥ 5.1, `setsid` |
| `private-net.sh`, `osp-netns.py`, `osp-egress.py` (only apps in a private network) | bash ≥ 5.1; Python ≥ 3.8 with a full standard library (`OSP_PYTHON`, default `python3`; Debian's `python3-minimal` lacks `asyncio` and `ctypes`); `/etc/hosts`; on the system, unprivileged user and network namespaces |

By their package versions, Ubuntu 22.04 and later, Debian 11 and later, the
RHEL family from 9 and Alpine (with `bash nginx gettext-envsubst` added) have
all of it (tested: Ubuntu 26.04 and 24.04, and BusyBox for `session-env.sh`);
RHEL 8 and Ubuntu 20.04 have bash older than 5.1. Run `RUN /app/web/check-deps.sh` once the
image's packages are in: it names anything missing as a warning (it does not fail the build).
An app in a private network runs `RUN /app/web/check-deps.sh session gate supervisor private-net`.

| File | Used by | What it is |
|---|---|---|
| `session-env.sh` | every interactive app (sourced) | the variables, their checks, the session directory |
| `token-gate.sh` | every interactive app | renders the nginx config and execs nginx |
| `nginx.conf.template` | every interactive app | the gate's nginx configuration |
| `supervise.sh` | every interactive app (sourced, bash) | starts, watches and stops the session's processes: the app and the gate at least |
| `check-deps.sh` | every interactive image, at build | warns, naming anything these files need that the image lacks; never fails the build |
| `private-net.sh` | apps in a private network (sourced, bash) | `osp_spawn_private`: decides whether there is a private network (`OSP_PRIVATE_NET`) and starts the app in it, with the outbound proxy |
| `osp-netns.py` | `private-net.sh` | makes the private network (user, network and mount namespaces) and runs the app and its helpers in it |
| `osp-egress.py` | `private-net.sh`, `osp-netns.py` | the outbound proxy (node side), its relay (inside), and the forwarder from `app.sock` to an app's TCP port (inside) |

Never copy or edit them in an app's repository. A fix made here is released
as a new kit version, and reaches an app when its `Dockerfile` names that
version.

## How a session is reached

```
browser ──https──▶ Satellite proxy ──ssh tunnel──▶ $OSP_APP_BIND:$OSP_APP_PORT   the gate (nginx)
                                                    │
                                                    ▼
                                    $OSP_APP_SOCK_DIR/app.sock             the app
```

The user opens the session's link,
`https://<session-label>.<sat-id>.sat.<domain>/?<OSP_APP_TOKEN_NAME>=<OSP_APP_TOKEN>`
(the portal's Connect button, or the link a local run prints). The Satellite
proxy holds the certificate and reaches the session as plain HTTP through the
launcher's reverse SSH tunnel, which connects to `$OSP_APP_BIND:$OSP_APP_PORT`
(default `127.0.0.1:8080`). There the gate lets the browser in and passes
every request, websockets included, to the app on
`$OSP_APP_SOCK_DIR/app.sock`. A request without the token gets `403`.

The Satellite proxy routes by **per-session subdomain**, not by path prefix, so
apps do *not* need `--base-url` / prefix support. They do need to be told the
browser's scheme is `https`, which is what the `X-Forwarded-Proto` header is
for. The container runs as the invoking user, so `OSP_APP_PORT` is ≥ 1024 and
the session writes only under `/tmp` and its working directory.

`GET /healthz` answers `ok` (200) once the app answers 2xx for
`OSP_APP_HEALTH_PATH`, and 503 before: readiness only, it does not say a
desktop is usable.

## The variables

| Variable | Default | Set by | Meaning |
|---|---|---|---|
| `OSP_APP_PORT` | `8080` | caller | the gate's TCP port; ≥ 1024 |
| `OSP_APP_BIND` | `127.0.0.1` | caller | the address it binds; `0.0.0.0` only inside a Docker job's own network, or for local `docker run -p` |
| `OSP_APP_TOKEN` | generated | caller | the session's token, `[A-Za-z0-9._~-]`, at most 200 characters |
| `OSP_APP_TOKEN_NAME` | `token` | caller | the query parameter it arrives in, `[A-Za-z0-9_]` |
| `OSP_APP_HEALTH_PATH` | empty (`/`) | the app | what `/healthz` asks the app for (`vnc.html` for noVNC, `api` for JupyterLab) |
| `OSP_APP_SOCK_DIR` | — | `session-env.sh` | the session directory, made fresh under `/tmp` |
| `OSP_APP_BEARER` | `0` | the app | `1`: programs may send the token as `Authorization: Bearer <token>` (below) |
| `OSP_APP_UPSTREAM_TOKEN_FILE` | empty | the app | a file in `$OSP_APP_SOCK_DIR` holding the app's own internal token, which the gate sends upstream (below) |
| `OSP_APP_TOKEN_STORAGE_KEY` | empty | the app | a key of the browser's local storage where the gate also puts the session token, for an app page that reads it from there (below) |
| `OSP_PRIVATE_NET` | `auto` | caller | `auto`, `1` or `0`: whether an app that uses `private-net.sh` gets a private network (below) |
| `OSP_PYTHON` | `python3` | the image | the Python that runs `osp-netns.py` and `osp-egress.py` |

The token is passed in the environment:

```bash
# Docker: -e NAME with no "=value" copies it from your environment.
export OSP_APP_TOKEN="$TOKEN"
docker run --rm --user "$(id -u):$(id -g)" \
  -p 127.0.0.1:6080:6080 \
  -e OSP_APP_PORT=6080 -e OSP_APP_BIND=0.0.0.0 -e OSP_APP_TOKEN \
  ghcr.io/onescienceplace/app-NAME:latest     # production pins <version>@sha256:<digest>

# Apptainer: APPTAINERENV_<NAME> arrives as <NAME>, even with --cleanenv.
export APPTAINERENV_OSP_APP_TOKEN="$TOKEN"
apptainer run \
  --contain --pid --ipc --cleanenv --no-mount bind-paths,cwd \
  --pwd "$PWD" --bind "$PWD:$PWD" \
  --env OSP_APP_PORT=6080 --env TMPDIR="$PWD/tmp" \
  app-NAME-sif_latest.sif
```

`session-env.sh` applies the defaults, checks every value that ends up in a
configuration file, generates a token if none was given (so a bare
`docker run` still works), refuses a port below 1024, creates
`$OSP_APP_SOCK_DIR`, sets `umask 077`, moves `HOME` and `XDG_CACHE_HOME` off
an image's `/tmp` defaults (below), and prints the port. It prints the link
with the token only when it made the token itself.

## Time left and End session

The gate adds a small box to the app's pages: the session's time left,
counted down, and an **End session** button. It works the same for every app
behind the gate: the gate adds one `<script src="/_osp/session-ui.js">` tag
before `</head>` of each HTML page the app serves (`sub_filter`), and the
script draws the box inside its own shadow root.

| Variable | Default | Set by | Meaning |
|---|---|---|---|
| `_tapisMaxMinutes` | none | Tapis, every job | the job's time limit; the end is the session's start plus this |
| `OSP_SESSION_ENDS_AT` | none | caller (local runs) | the end as Unix seconds, instead of the above |
| `OSP_SESSION_RETURN_URL` | none | the portal, at launch, for web and VNC jobs; an app's own value in its environment variables is kept | the portal page the final panel links to; a literal `{uuid}` in it becomes `_tapisJobUUID` (the portal sets `https://<portal>/tapis/job/uuid/{uuid}`, the job's own page) |
| `OSP_SESSION_UI` | `1` | the app, or the caller | `0`: leave the app's pages as they are |

- **End session** asks first, on the page. Confirmed, it sends
  `POST /_osp/end` with the header `X-OSP-End: 1`. The gate passes the
  request to the supervisor (`supervise.sh`, `SIGUSR1`), which ends the
  session as a log-out does (noVNC's **Log out**, JupyterLab's
  **File > Shut Down**): the session ends with status 0, its cleanup runs,
  and the job is *Finished*. This works for every app under the supervisor,
  with or without a `leader` service. The portal's cancel stays the way to
  end a session that no longer answers (the job is then *Cancelled*).
- When the session has ended (End session, the app's log-out, a cancel in
  the portal, the time limit), the page shows a final panel, "Session ended"
  or "Session time is up", with a link back to the portal when
  `OSP_SESSION_RETURN_URL` is set. If the session still answers 30 seconds
  after End session, the page says to end it from the job page in the portal.
- `session-env.sh` works out the end and the link once, when the session
  starts, and writes them to `$OSP_APP_SOCK_DIR/session.json`; the gate
  answers it as `/_osp/session.json`, like the app's pages. A value that
  fails its check is left out, with a warning in the log, and the session
  starts anyway: no time limit, no countdown; no link, no **Back to the
  portal**.
- The countdown uses the server's clock (the response's `Date` header), not
  the browser's. The container starts a few seconds after the scheduler
  starts the job, so the end shown is a few seconds late, never early. At
  the end, the page says the time is up once the session stops answering.
- The box turns amber with 10 minutes left and red with 2, when it also
  starts counting seconds, and says so to screen readers once at each step.
  Its arrow shrinks the box to the arrow alone (still amber or red near the
  end), for a page where the box is in the way; the choice lasts for the
  browser tab, and the box opens again at each step.
- nginx needs `http_sub_module` (Ubuntu's `nginx-light` and Debian's `nginx`
  have it; `check-deps.sh` says if it is missing). To rewrite a page, the gate
  asks the app for it uncompressed (`Accept-Encoding` cleared); the apps
  behind the gate do not compress anyway.
- Pages in frames get the tag too and do nothing: the box is drawn in the top
  window only.
- The supervisor writes its own pid to `$OSP_APP_SOCK_DIR/supervisor.pid`
  and the leader's to `leader.pid`, for an app's own log-out command.

## Two kinds of scratch

| What | Where | Why |
|---|---|---|
| sockets, rendered config, pid files, the X cookie, `XDG_RUNTIME_DIR`, kernel connection files | `$OSP_APP_SOCK_DIR` (under `/tmp`) | the session's own; small (a ~64 MB tmpfs under the run profile) |
| caches, large temporary data | `$TMPDIR` (the job directory under the run profile) | room to grow |

Images set `HOME=/tmp` and `XDG_CACHE_HOME=/tmp/.cache` so something is
writable under a read-only `.sif`. On a node-shared `/tmp` (a run without the
profile) those paths belong to whichever user came first. Where they are still
in effect, `session-env.sh` gives the session its own: `HOME` becomes
`$OSP_APP_SOCK_DIR/home`, `XDG_CACHE_HOME` becomes
`$TMPDIR/<session directory name>/cache` (`$OSP_APP_SOCK_DIR/cache` when
`TMPDIR` is unset or `/tmp`). Values the job set itself, including the real
`HOME` Apptainer provides, are kept. A cache folder chosen this way is new
every session, so nothing would use it again: the supervisor removes it when
the session ends, and the session's folder under `$TMPDIR` too if nothing else
is in it (an app's own files there are kept).

## A persistent home

The run profile gives every session an empty home (`--contain`). To give a
user a home that lasts between sessions, such as a folder per student on a
class's machine, pass it to Apptainer as the home, not as a bind:

```bash
export APPTAINERENV_OSP_APP_TOKEN="$TOKEN"
apptainer run \
  --contain --pid --ipc --cleanenv --no-mount bind-paths,cwd \
  --home /srv/students/alice:/home/ospuser --pwd /home/ospuser \
  --env OSP_APP_PORT=6080 \
  --env TMPDIR=/home/ospuser/.osp_tmp \
  --env XDG_CACHE_HOME=/home/ospuser/.osp_tmp/cache \
  app-NAME-sif_latest.sif
```

- **`--home <folder>:<path>`, not `--bind`.** Under `--contain` Apptainer puts
  an empty in-memory directory at the home's path, and its documentation
  warns that a `--bind` there ends up empty. `--home` binds the folder and
  sets `HOME`, and the passwd entry's home, to `<path>`, even with
  `--cleanenv`. `session-env.sh` keeps a `HOME` the run set; it replaces only
  the image's `/tmp` default.
- **One path inside for everyone.** The path inside the container can be the
  same for every user (`/home/ospuser` here); each session binds its own
  user's folder. Keep the same path from then on: some files record their
  absolute path (a Python environment, for one).
- **`--pwd` at the home, and no `--bind "$PWD:$PWD"`.** The app opens on its
  working directory, so work is saved in the home, and the directory the
  session was started from stays out of the container (`--no-mount cwd`).
  Keep `--pwd "$PWD" --bind "$PWD:$PWD"` only if you also want a working
  directory per session; the home is then under `~`.
- **`TMPDIR` and `XDG_CACHE_HOME` in the home.** Without the job directory,
  `TMPDIR` would fall back to the private `/tmp` (~64 MB). The entrypoint
  creates `TMPDIR` if it is missing, so the folder need not exist beforehand.
  Set `XDG_CACHE_HOME` too, so the cache lasts from one session to the next:
  its default, `$TMPDIR/<session directory name>/cache`, is new every session
  and removed when the session ends. A name starting with a dot keeps the
  folder out of the app's file browser.
- **Docker:** `-v /srv/students/alice:/home/ospuser -e HOME=/home/ospuser
  --workdir /home/ospuser`, with `TMPDIR` and `XDG_CACHE_HOME` as above; the
  folder must be writable by the `--user` uid.
- **Through the portal,** the flags go in the app form's **Parameters** ->
  **Container launch arguments**, and `TMPDIR` and `XDG_CACHE_HOME` in
  **Parameters** -> **Environment variables** (as `NAME=value`, not `--env`).

What lasts besides the user's files depends on the app; app-jupyter's
`docs/how-it-works.md` says what does in a Jupyter session.

## Starting an app

Every interactive app — noVNC, JupyterLab, RStudio, ParaView — starts the app
listening on `$OSP_APP_SOCK_DIR/app.sock`, waits for the socket, then starts
`token-gate.sh`, which renders `nginx.conf.template` and runs nginx on
`$OSP_APP_BIND:$OSP_APP_PORT`; both run under `supervise.sh`. The examples
start the app with `env -u OSP_APP_TOKEN`.

An app with a login of its own turns it off behind the gate. JupyterLab is the
case: `--ServerApp.sock="$OSP_APP_SOCK_DIR/app.sock"`,
`--IdentityProvider.token=`, `allow_remote_access`, `trust_xheaders`; the gate
asks it for `/api` (`OSP_APP_HEALTH_PATH=api`). See `app-jupyter`; a desktop is
`app-novnc`.

nginx runs as the session's user: no `user` directive, a port ≥ 1024, its
error log on stderr, and pid, access log and every temp path under
`$OSP_APP_SOCK_DIR/nginx`, because the `.sif` is read-only.

`session-env.sh` also adds an `/etc/passwd` entry for the runtime uid when it
can, so `whoami` works — see *Why `--user`* in each app's `docs/local-testing.md` for
when that applies.

### Programs: a bearer token (opt-in)

An app whose clients include programs, not only browsers (an API that a
script or an SDK calls), sets `OSP_APP_BEARER=1` in its entrypoint. The gate
then also accepts a request that carries `Authorization: Bearer <token>` (the
session token) on every request, with no cookie and no redirect. Browsers are
unaffected. Programs use the session's address through the Satellite proxy,
like a browser:

```bash
curl -H "Authorization: Bearer $TOKEN" https://<session-label>.<sat-id>.sat.<domain>/v1/models
```

### An app whose own login cannot be turned off

Where an app's login cannot be turned off, the entrypoint gives it an internal
token, and the gate sends it:

```bash
OSP_APP_UPSTREAM_TOKEN_FILE=$(osp_secret_file app-token)    # session-env.sh; 0600, never printed
export OSP_APP_UPSTREAM_TOKEN_FILE
# the app gets the same value through its environment:
osp_spawn_private app --secret-env APP_TOKEN_VAR="$OSP_APP_UPSTREAM_TOKEN_FILE" -- ...
```

The gate then sends `Authorization: Bearer <internal token>` on every request
it passes (and on its `/healthz` check).

### An app page that reads the token from the browser's storage

Some apps' pages show ready-made API examples (curl commands, code snippets)
built from a token the page keeps in the browser's local storage. With
`OSP_APP_TOKEN_STORAGE_KEY=<that key>`, the link the user follows is answered
by a small page that also stores the session token under that key, then shows
the same path without the token. The app's page then finds the session token
there, and its examples work as shown, for programs too (with
`OSP_APP_BEARER=1`). Nothing in the app changes. Worked example:
`app-web-flexserv` (FlexServ's page, `flexserv_smoke_token`).

The three settings are off by default.

## A private network, for apps that cannot use Unix sockets

Some apps cannot listen on a Unix socket: several servers on TCP (some on
fixed ports), or one server that cannot even choose its address. Such an app
runs in a **private network** the image makes itself: its own loopback and its
own port table, so its servers keep their usual ports and two sessions on one
node do not collide. `private-net.sh` does it in one call:

```bash
. /app/web/session-env.sh
. /app/web/supervise.sh
. /app/web/private-net.sh
osp_spawn_private app --forward 8000 -- /opt/app/bin/server --port 8000
# ...then, as every app: wait for $OSP_APP_SOCK_DIR/app.sock, start the gate, osp_supervise
```

```
node's network                                 the app's private network
  gate  $OSP_APP_BIND:$OSP_APP_PORT ─▶ app.sock ─▶ forward ─▶ 127.0.0.1:8000  the app
  proxy egress.sock ◀───────────────────────────── relay 127.0.0.1:3128 ◀── HTTPS_PROXY
    └─▶ the internet
```

- **`--forward PORT`**: a forwarder from `$OSP_APP_SOCK_DIR/app.sock` (a file,
  which works across network namespaces) to the app's port on the private
  loopback. Leave it out for an app that listens on `app.sock` itself.
- **Outbound**, by default: the session's proxy on the node's side (a Unix
  socket in the session directory) and a relay inside on `127.0.0.1:3128`
  (`--egress-port`), given to the app as `HTTP_PROXY` / `HTTPS_PROXY`.
  `--no-egress`: no outbound connections at all.
- **`--secret-env VAR=FILE`**: the app gets `VAR` from the file (an internal
  token, say).
- **Names**: inside, `localhost` and the host's name resolve from the app's
  own `/etc/hosts`; nothing else resolves. Outbound names are resolved by the
  proxy.
- **Lifecycle**: the app and its helpers are children of `osp-netns.py`, which
  the supervisor watches as the service named `app`; any of them ending ends
  the session.

**Whether there is one: `OSP_PRIVATE_NET`**, settable by the caller (an app
definition, a user, `docker run -e`):

| Value | Meaning |
|---|---|
| `auto` (default) | Make one if the system allows it. If it cannot be made: under Apptainer / Singularity, do not start, with the reason and the kernel settings in the log; elsewhere (Docker, where each job has a network of its own), start without it and say so. |
| `1` | Make one, or do not start. |
| `0` | Never. The app's ports are on the container's network (under Apptainer / Singularity, the node's), and two sessions on one node collide on fixed ports. Logged. |

The system must allow unprivileged user and network namespaces
(`user.max_user_namespaces` and `user.max_net_namespaces` > 0,
`kernel.unprivileged_userns_clone` = 1 where it exists, no AppArmor or
seccomp rule against them). Worked example: `app-web-flexserv`. (`app-texera`,
the first app built this way, still carries its own copies of these files
until it moves to this kit.)

## Multi-process apps: `supervise.sh`

A desktop is an X server, a window manager, websockify and the gate. There is
no single program to `exec`, and `exec`ing one of them throws away the shell
that owns the rest, along with its cleanup trap. So the entrypoint (bash,
≥ 5.1) sources `supervise.sh` and stays:

```bash
. /app/web/session-env.sh
. /app/web/supervise.sh              # installs the cleanup trap first

osp_spawn critical Xvnc       Xvnc       -- Xvnc ...       # first registered = stopped last
osp_spawn leader   fluxbox    fluxbox    -- fluxbox        # clean exit = normal log-out
osp_spawn helper   xterm      xterm      -- xterm
osp_spawn critical websockify websockify -- websockify ...
osp_spawn critical gate       nginx      -- /app/web/token-gate.sh
osp_supervise                                              # never returns
```

The third argument is the name of the program the service runs once the
launch has settled: the name the kernel reports (`/proc/<pid>/comm`, at most
15 characters), the program's file name, or, for a script, the script's file
name (`/proc/<pid>/cmdline`). So a wrapper script needs no closing `exec` to
pass, a name longer than 15 characters works, and so does an amd64 image under
emulation on Apple Silicon, where the kernel reports a script as its
interpreter (`python3`).

- Each service runs in **its own process group** (`setsid`), so stopping it
  stops everything it started.
- Each launch is **checked**: the pid must lead its own group and run the
  expected program, not a wrapper that has already handed off.
- **critical** and **leader** services end the session when they exit
  (`wait -n`, no polling), even one that died while the rest of the session
  was still starting: each round first checks that every watched service is
  alive. A **leader** exiting 0 is a normal log-out (status 0), anything else
  is status 1, SIGTERM is 143. **helpers** are only stopped at the end.
- Cleanup sends TERM in reverse start order, the first-registered service
  last, then KILL to whatever ignored it, then removes `$OSP_APP_SOCK_DIR`
  and the session's cache folder (above). A service started but not yet
  registered (a cancel during its launch check) is stopped too. All of this
  needs the entrypoint to get the cancel as a signal it can catch (TERM, INT);
  a SIGKILL ends the container at once, and only the private `/tmp` goes with
  it: whatever the session wrote under `$TMPDIR` stays. Under Slurm a job's
  cancel reaches only the batch script unless the launcher passes it on.
- Output is relayed to stderr with a `[name] ` prefix, so Tapis captures it.

`osp_start` and `osp_register` are the two halves of `osp_spawn`, for a launch
that must be checked before it is registered (the X display walk in
`app-novnc`). `osp_alive PID` tells a running process from a zombie, which
`kill -0` cannot.

## Things that bite

- **Websockets.** `proxy_http_version 1.1` plus the `Upgrade`/`Connection`
  pair is what makes noVNC, Jupyter terminals and RStudio work. Without it the
  page loads and then silently does nothing.
- **Timeouts.** An idle interactive session must not be cut at nginx's default
  60s; the gate sets 86400s and disables buffering.
- **Token name.** nginx maps it to `$arg_<name>` and `$cookie_<name>`, so keep
  it to `[A-Za-z0-9_]`; `session-env.sh` enforces this.
- **Links with parameters.** `/page?a=1&token=<token>` opens `/page?a=1`. The
  token is a parameter of the link itself, not part of another parameter's
  value.
- **Never `ENV OSP_APP_TOKEN_NAME`.** BuildKit's `SecretsUsedInArgOrEnv` check
  matches on the word TOKEN and warns, even though the value is a parameter
  name and not a secret. `session-env.sh` defaults it already.
- **Docker starts you as root; Apptainer does not.** Anything that refuses to
  run as uid 0 (JupyterLab does) needs an escape hatch for local `docker run`,
  or pass `--user "$(id -u):$(id -g)"` to match production more closely.
- **`umask 077` is on.** Anything the session must share with *other* users —
  `/tmp/.X11-unix` on a node-shared `/tmp`, say — needs an explicit mode
  (`mkdir -m 1777`).
