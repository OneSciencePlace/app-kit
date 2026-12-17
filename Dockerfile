# app-kit - the shared interactive-session files, web/, and the build tools,
# osp/, as an image other app-* images copy from. It holds files only: there
# is nothing to run.
#
# In an app's Dockerfile, before its own FROM:
#
#   FROM ghcr.io/onescienceplace/app-kit:<version>@sha256:<digest> AS kit
#
# and then, in the app's stage:
#
#   COPY --from=kit /app/web/ /app/web/
#
# The files arrive with their modes set (the scripts that are executed 0755,
# the rest 0644), owned by root, so the app's Dockerfile need not chmod them.
# Then, once the app's packages are installed:
#
#   RUN /app/web/check-deps.sh       # warns if the image lacks what web/ needs (never fails the build)
#
# A base image for other images (app-novnc, app-jupyter) also copies the
# build tools, which every image built on it runs (osp/README.md):
#
#   COPY --from=kit /app/osp/ /app/osp/
#
# Built by .github/workflows/kit.yml from this repository's web/: git tag
# v<version> publishes app-kit:<version> (README.md, "Versions"). Build it
# locally from the repository root:
#
#   docker build -t app-kit:dev .
FROM scratch
COPY --chmod=0755 web/session-env.sh web/token-gate.sh web/check-deps.sh \
                  web/osp-netns.py web/osp-egress.py /app/web/
COPY --chmod=0644 web/supervise.sh web/private-net.sh web/nginx.conf.template web/session-ui.js \
                  web/README.md /app/web/
COPY --chmod=0755 osp/install.sh osp/finish-build.sh /app/osp/
COPY --chmod=0644 osp/common.sh osp/README.md /app/osp/
