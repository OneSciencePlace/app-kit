#!/bin/sh
# token-gate.sh - start the nginx token gate in the foreground.
#
# Every interactive app sits behind it: noVNC, JupyterLab (its own token off),
# RStudio, ParaView-over-VNC. It lets a browser in with the session's token.
#
# Layout:
#   $OSP_APP_BIND:$OSP_APP_PORT     nginx, the gate
#   $OSP_APP_SOCK_DIR/app.sock      the app, on a Unix socket
#
# Start the app first, listening on $OSP_APP_SOCK_DIR/app.sock, then start this
# as one more supervised service (web/supervise.sh). It ends by exec'ing nginx,
# so its pid IS nginx.
set -eu

: "${OSP_APP_SOCK_DIR:?source web/session-env.sh first}"
: "${OSP_APP_PORT:?source web/session-env.sh first}"
: "${OSP_APP_TOKEN:?source web/session-env.sh first}"
: "${OSP_APP_TOKEN_NAME:?source web/session-env.sh first}"
: "${OSP_APP_BIND:=127.0.0.1}"

# The upstream path /healthz checks, relative to the app's root. Set by the app
# (noVNC: vnc.html). Empty means `/`. Substituted into the config, so it is
# restricted to plain path characters.
: "${OSP_APP_HEALTH_PATH:=}"
case "$OSP_APP_HEALTH_PATH" in
    /*|*[!A-Za-z0-9._/-]*)
        echo "[gate] OSP_APP_HEALTH_PATH must be a relative path of [A-Za-z0-9._/-], got '$OSP_APP_HEALTH_PATH'" >&2
        exit 1 ;;
esac

# Programs (opt-in, set by the app's entrypoint): OSP_APP_BEARER=1 also lets a
# request in that carries "Authorization: Bearer <OSP_APP_TOKEN>", with no
# cookie and no redirect, and drops the client's Authorization header before
# proxying. Default 0: only the
# query parameter and the cookie, as always.
: "${OSP_APP_BEARER:=0}"
case "$OSP_APP_BEARER" in
    0|1) ;;
    *) echo "[gate] OSP_APP_BEARER must be 0 or 1, got '$OSP_APP_BEARER'" >&2; exit 1 ;;
esac

# An app whose own login cannot be turned off (opt-in): OSP_APP_UPSTREAM_TOKEN_FILE
# names a file in the session directory holding that app's internal token. The
# gate then sends "Authorization: Bearer <it>" on every request it lets
# through (the /healthz check included), replacing whatever the client sent.
: "${OSP_APP_UPSTREAM_TOKEN_FILE:=}"

# The token as an anchored regular expression for the gate's maps, compared
# case-sensitively (a map's string keys ignore case). Of the token's
# characters, [A-Za-z0-9._~-], only '.' is special in a regular expression.
OSP_GATE_TOKEN_RE=$(printf '%s' "$OSP_APP_TOKEN" | sed 's/[.]/[.]/g')

OSP_GATE_BEARER_KEY=""
OSP_GATE_UPSTREAM_AUTH=""
if [ "$OSP_APP_BEARER" = 1 ]; then
    # The scheme word ignores case (HTTP), the token does not.
    # shellcheck disable=SC2089  # literal quotes: configuration text, not words
    OSP_GATE_BEARER_KEY="        \"~^(?i:bearer) +${OSP_GATE_TOKEN_RE}\$\" 1;"
    OSP_GATE_UPSTREAM_AUTH='proxy_set_header   Authorization     "";'
fi
if [ -n "$OSP_APP_UPSTREAM_TOKEN_FILE" ]; then
    case "$OSP_APP_UPSTREAM_TOKEN_FILE" in
        "$OSP_APP_SOCK_DIR"/*) ;;
        *) echo "[gate] OSP_APP_UPSTREAM_TOKEN_FILE must be in the session directory (\$OSP_APP_SOCK_DIR)" >&2; exit 1 ;;
    esac
    _up=""
    IFS= read -r _up 2>/dev/null < "$OSP_APP_UPSTREAM_TOKEN_FILE" || [ -n "$_up" ] || {
        echo "[gate] cannot read OSP_APP_UPSTREAM_TOKEN_FILE" >&2; exit 1; }
    # Written into the configuration: the same characters and length as the
    # session token, so it cannot change the configuration's meaning.
    case "$_up" in
        ''|*[!A-Za-z0-9._~-]*) echo "[gate] the upstream token must match [A-Za-z0-9._~-]+" >&2; exit 1 ;;
    esac
    [ "${#_up}" -le 200 ] || { echo "[gate] the upstream token is longer than 200 characters" >&2; exit 1; }
    # shellcheck disable=SC2089  # literal quotes: configuration text, not words
    OSP_GATE_UPSTREAM_AUTH="proxy_set_header   Authorization     \"Bearer ${_up}\";"
    unset _up
fi

# An app whose own page reads its token from the browser's local storage
# (opt-in): OSP_APP_TOKEN_STORAGE_KEY names the key. The token exchange (a
# valid ?token= and no cookie yet: the link the user follows) is then answered
# with a small fixed page instead of the redirect: it sets the cookie as the
# redirect does, stores the session token under that key, and replaces itself
# with the same path, without the token. The page's text is fixed here; only
# the token and the key, both of restricted characters, are put into it,
# nothing from the request. The trade-off: the session token is then readable
# by scripts on the session's own pages (the cookie alone is HttpOnly).
: "${OSP_APP_TOKEN_STORAGE_KEY:=}"
OSP_GATE_EXCHANGE_PAGE=""
OSP_GATE_EXCHANGE_LOCATION=""
if [ -n "$OSP_APP_TOKEN_STORAGE_KEY" ]; then
    case "$OSP_APP_TOKEN_STORAGE_KEY" in
        *[!A-Za-z0-9_.-]*) echo "[gate] OSP_APP_TOKEN_STORAGE_KEY must match [A-Za-z0-9_.-]+, got '$OSP_APP_TOKEN_STORAGE_KEY'" >&2; exit 1 ;;
    esac
    [ "${#OSP_APP_TOKEN_STORAGE_KEY}" -le 100 ] || { echo "[gate] OSP_APP_TOKEN_STORAGE_KEY is longer than 100 characters" >&2; exit 1; }
    OSP_GATE_EXCHANGE_PAGE='rewrite ^ /_osp_exchange last;'
    # A JavaScript string and an HTML attribute can hold both values as they
    # are: neither may contain a quote, a backslash, '<', '$' or a space.
    OSP_GATE_EXCHANGE_LOCATION=$(cat <<EOF
        location = /_osp_exchange {
            internal;
            default_type text/html;
            add_header Set-Cookie "${OSP_APP_TOKEN_NAME}=${OSP_APP_TOKEN}; Path=/; HttpOnly; SameSite=Lax; Secure" always;
            add_header Cache-Control "no-store" always;
            add_header Referrer-Policy "no-referrer" always;
            add_header X-Content-Type-Options "nosniff" always;
            return 200 '<!doctype html><meta charset="utf-8"><title>Opening</title><script>try{localStorage.setItem("${OSP_APP_TOKEN_STORAGE_KEY}","${OSP_APP_TOKEN}")}catch(e){}location.replace(location.pathname)</script><noscript><a href="/">Continue</a></noscript>\n';
        }
EOF
)
fi

# The session's time left and End session on the app's pages
# (web/session-ui.js), on by default. OSP_SESSION_UI=0 (an app, or the
# caller) leaves the app's pages as they are; /_osp/session.json is served
# either way. Needs nginx's sub_filter (http_sub_module); without it the
# pages are left as they are, with a warning.
: "${OSP_SESSION_UI:=1}"
case "$OSP_SESSION_UI" in
    0|1) ;;
    *) echo "[gate] OSP_SESSION_UI must be 0 or 1, got '$OSP_SESSION_UI'" >&2; exit 1 ;;
esac
OSP_GATE_SESSION_UI=""
OSP_GATE_SESSION_UI_HEADER=""
if [ "$OSP_SESSION_UI" = 1 ]; then
    if nginx -V 2>&1 | grep -q http_sub_module; then
        OSP_GATE_SESSION_UI=$(cat <<'EOF'
            sub_filter_once  on;
            sub_filter       '</head>' '<script src="/_osp/session-ui.js" defer></script></head>';
EOF
)
        # shellcheck disable=SC2089  # literal quotes: configuration text, not words
        OSP_GATE_SESSION_UI_HEADER='proxy_set_header   Accept-Encoding   "";'
    else
        echo "[gate] nginx has no http_sub_module: the session's time left is not shown" >&2
    fi
fi

# Everything nginx writes goes inside the session directory: the .sif is
# read-only. One directory per session, so two sessions of one user on a node
# keep theirs apart.
NGINX_DIR="$OSP_APP_SOCK_DIR/nginx"
umask 077
mkdir -p "$NGINX_DIR"
printf 'ok\n' > "$NGINX_DIR/healthz.ok"    # the body /healthz returns when ready

# shellcheck disable=SC2090  # exported as text for envsubst, never expanded as words
export OSP_APP_PORT OSP_APP_BIND OSP_APP_TOKEN OSP_APP_TOKEN_NAME \
       OSP_APP_SOCK_DIR OSP_APP_HEALTH_PATH NGINX_DIR OSP_GATE_TOKEN_RE \
       OSP_GATE_BEARER_KEY OSP_GATE_UPSTREAM_AUTH \
       OSP_GATE_EXCHANGE_PAGE OSP_GATE_EXCHANGE_LOCATION \
       OSP_GATE_SESSION_UI OSP_GATE_SESSION_UI_HEADER
# The restricted form of envsubst substitutes ONLY these names, leaving nginx's
# own $variables in the template untouched.
# shellcheck disable=SC2016  # single quotes on purpose: names, not values
envsubst '${OSP_APP_PORT} ${OSP_APP_BIND} ${OSP_APP_TOKEN} ${OSP_APP_TOKEN_NAME} ${OSP_APP_SOCK_DIR} ${OSP_APP_HEALTH_PATH} ${NGINX_DIR} ${OSP_GATE_TOKEN_RE} ${OSP_GATE_BEARER_KEY} ${OSP_GATE_UPSTREAM_AUTH} ${OSP_GATE_EXCHANGE_PAGE} ${OSP_GATE_EXCHANGE_LOCATION} ${OSP_GATE_SESSION_UI} ${OSP_GATE_SESSION_UI_HEADER}' \
    < /app/web/nginx.conf.template > "$NGINX_DIR/nginx.conf"
unset OSP_GATE_TOKEN_RE OSP_GATE_BEARER_KEY OSP_GATE_UPSTREAM_AUTH OSP_GATE_EXCHANGE_PAGE OSP_GATE_EXCHANGE_LOCATION \
      OSP_GATE_SESSION_UI OSP_GATE_SESSION_UI_HEADER

# End session from the page (/_osp/end in the configuration): wait for an
# accepted request, then send SIGUSR1 to the supervisor (web/supervise.sh),
# which ends the session with status 0, so the job finishes normally. Checked
# once a second, by a small shell of its own started without the session's
# variables; it is in the gate's process group, so the session's cleanup
# stops it with the gate.
# shellcheck disable=SC2016  # single quotes: the inner script's own $1 and $2
env -u OSP_APP_TOKEN sh -c '
    while [ ! -s "$1" ]; do sleep 1; done
    pid=""
    read -r pid 2>/dev/null < "$2" || true
    case "$pid" in
        ""|*[!0-9]*) echo "[gate] End session was asked for, but no supervisor is running" >&2 ;;
        *) echo "[gate] End session asked for on the page" >&2
           kill -USR1 "$pid" 2>/dev/null ;;
    esac
' osp-end-watch "$NGINX_DIR/end-request.log" "$OSP_APP_SOCK_DIR/supervisor.pid" &

# -e stderr: nginx opens its default error log before it reads the config,
# and that default is inside the read-only image. nginx older than 1.19.5 has
# no -e; without it nginx may warn that it cannot open that file, and carries
# on with the config's own `error_log stderr` (tested without -e: works).
_e=""
_v=$(nginx -v 2>&1 | sed -n 's|.*nginx/\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*|\1|p')
_maj=${_v%%.*}; _rest=${_v#*.}; _min=${_rest%%.*}; _pat=${_rest#*.}
if [ -n "$_v" ] && { [ "$_maj" -gt 1 ] || { [ "$_maj" -eq 1 ] && { [ "$_min" -gt 19 ] || { [ "$_min" -eq 19 ] && [ "$_pat" -ge 5 ]; }; }; }; }; then
    _e="-e stderr"
fi
# shellcheck disable=SC2086  # $_e is empty or two words, on purpose
nginx $_e -t -q -c "$NGINX_DIR/nginx.conf"
# shellcheck disable=SC2086
exec nginx $_e -c "$NGINX_DIR/nginx.conf"
