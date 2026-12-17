# Maintaining the kit

For whoever changes the shared session files (`web/`) or the build tools
(`osp/`). Check every change on a branch build before a release.

## The image

`web/` reaches every interactive app through a files-only image,
`ghcr.io/onescienceplace/app-kit`, built by `Dockerfile` and
`.github/workflows/kit.yml`. Apps copy from it with `COPY --from=kit`, pinned
by tag and digest, and keep no copy of `web/`.

- **Version.** Semantic versions: the git tag `v1.4.0` publishes
  `app-kit:1.4.0` (and `latest`); a new setting or a fix is MINOR or PATCH, a
  setting removed or changed in meaning is MAJOR. A manual run on a branch
  (`gh workflow run kit.yml --ref <branch>`) publishes `app-kit:sha-<short>`.
  A push to a branch publishes nothing. The run's summary shows the digest to
  pin. Add the version to `CHANGELOG.md`, with its digest, once it is
  published.
- **Build it locally**, from the repository root:
  `docker build -t app-kit:dev .`
- **What it holds:** `web/`'s files and `web/README.md`, at `/app/web/`, with
  their modes set: the session, the gate, the supervisor and the pages'
  time-left box (`session-ui.js`), which every interactive app uses, and
  `private-net.sh`, `osp-netns.py` and `osp-egress.py`, which only apps in a
  private network use. And `osp/`'s, at
  `/app/osp/`: the build tools, which base images copy (`osp/README.md`). A
  change to either README is a change to the kit. A new file in `web/` or
  `osp/` must also be named in `Dockerfile`.
- **How a fix reaches an app:** each app's `Dockerfile` names the new kit
  version and digest, and the app is rebuilt and tested. Nothing reaches an
  app until then.

## Keeping the workflow current

`kit.yml`'s actions are pinned to major tags (`@v6`, `@v4`, `@v7`), like
those of `build-and-push.yml` in the app repositories: a major bump is made
in both at once.
