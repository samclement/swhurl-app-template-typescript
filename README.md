# swhurl app template (TypeScript)

A TypeScript app template for the [swhurl platform](https://github.com/samclement/swhurl-platform): a web app, an API or a background worker with OpenTelemetry traces and metrics, JSON logs and a checked container image.

## Render and check locally

Point `SWHURL_PLATFORM_DIR` at a local platform checkout containing the approved renderer revision
(`13339625f878ad3ad060bebca22fb185df502c92`). From this repository run:

```bash
pi-durable-subagents hold machine -- bash check-template.sh
```

The check needs Git, Go and the platform module's cached dependencies, uvx, Node 24/npm, jq,
Python 3 and a local Podman engine (`CONTAINER_ENGINE=docker` selects Docker). It renders the three
app types from the working tree, validates platform names and declarations, and compares each to
Copier 9.18.2 at the last pre-migration source commit, `c7f01890f98bbae13f08ebb0a7cac6e279028067`.
It compares files and executable paths, omitting only the baseline's `.copier-answers.yml`, then
installs locked dependencies, checks, builds, tests and smoke-tests each generated app. No GitHub
Actions runs, registry writes or app creation are involved.

For a render without the build checks, use the [platform renderer instructions](https://github.com/samclement/swhurl-platform/blob/main/docs/iteration-2-plan.md#37-local-go-app-template-contract)
with this repository's `template/` directory and `--stack typescript --type web-app|api|worker`
(choose one type). The renderer takes a name and optional description and writes to a fresh path.

## How this repository is laid out

The [platform catalogue](https://github.com/samclement/swhurl-platform/blob/main/v2/contract/stacks.json)
selects the feature answers for `web-app`, `api` and `worker`; scheduled jobs are not a supported
platform type. Under [`template/`](template/), only `.tmpl` bodies are rendered (Go `text/template`
with `[[` and `]]`); other files are literal. All paths are literal. The root
[`template-manifest.json`](template/template-manifest.json) lists exact source files included only
when a catalogue answer matches, such as the files under `web/` when `frontend` is `vite`.

| Answer | What it adds |
| --- | --- |
| `kind` | `web`: an HTTP service on [Hono](https://hono.dev), port 8080, with `GET /healthz` (routes in `src/app.ts`, started by `src/server.ts`). `worker`: a background process with no web address that does one unit of work every `WORK_INTERVAL_MS` (default a minute; `src/worker.ts`). |
| `database` | `api` | `frontend` |
| --- | --- | --- | --- | --- |
| API (the defaults) | `web` | `sqlite` | `openapi` | `none` |
| Web app | `web` | `sqlite` | `openapi` | `vite` |
| Worker | `worker` | `none` | `none` | `none` |
| Scheduled job | `job` | `none` | `none` | `none` |

| Question | What it adds |
| --- | --- |
| `kind` | `web`: an HTTP service on [Hono](https://hono.dev), port 8080, with `GET /healthz` (routes in `src/app.ts`, started by `src/server.ts`). `worker`: a background process with no web address that does one unit of work every `WORK_INTERVAL_MS` (default a minute; `src/worker.ts`); the platform makes it private. `job`: one run on the platform's schedule that does its work and exits (`src/job.ts`) |
| `database` | A SQLite database at `DATABASE_PATH`, on a volume the platform keeps and backs up nightly (`src/db.ts`), with migrations in `migrations/NNN_name.sql` applied once each at startup. Uses Node's built-in `node:sqlite` (no native module; Node still marks it experimental, and the image silences that one warning). The web example counts visits |
| `api` | The example route is written with `@hono/zod-openapi`, and `openapi.json` is generated from the routes (`npm run openapi`), committed, served at `/openapi.json` and named in `swhurl.yaml` (`provides.api`, `provides.apiFile`), so the platform can show other apps what they can call. A test fails while the file and the routes disagree |
| `frontend` | A browser page in `web/`, built with Vite+ and served at `/`; the API moves under `/api/*` and is not offered to other apps |

Every app also has `asyncapi.yaml`, describing the events it publishes ([AsyncAPI 3](https://www.asyncapi.com/docs)) with an example event (`visited` for web, `worked` otherwise), named in `swhurl.yaml` (`provides.eventsFile`): `publish()` refuses an event that is not in the file or a payload that does not fit its schema. An app that publishes nothing keeps the file with no channels. Every app also declares the example feature flag `shout`.

Shared by every app and kept at the top level: [`.github/workflows/app.yml`](.github/workflows/app.yml),
the checks and image build each app's `container.yml` calls, and [`renovate-preset.json`](renovate-preset.json).
The **Template** workflow renders once per app type and runs `app.yml` on each result.

## The contract with the platform

[`swhurl.yaml`](template/swhurl.yaml.tmpl) tells the platform what this app is, what its image needs and what it offers, under one comment per kind: its identity (`version`, `stack`, `kind`); its needs (port, health path, user, telemetry and, when used, a database and secret names); its offers (its API and events documents, feature flags). Keep it true when you change any of these; each field's kind is listed in the platform's [apps guide](https://github.com/samclement/swhurl-platform/blob/main/docs/apps.md#swhurlyaml). What the platform allows the app (its grants: team, who can reach it, the apps it calls, the events it receives, alerts) is never in it: it is set on the platform.

What the image provides (keep these true, and update `swhurl.yaml` with them):

| | Value | Where |
| --- | --- | --- |
| Port (web) | `8080` (`PORT`) | `Dockerfile`, `src/server.ts` |
| Health path (web) | `GET /healthz` returns 200 (with a database, only once it answers) | `src/app.ts` |
| Database (`sqlite`) | the file at `DATABASE_PATH`; one copy runs at a time, so no locking between replicas | `src/db.ts` |
| User | UID 65532, non-root, read-only root filesystem friendly (writes only to `/tmp`) | distroless `nonroot` base image |
| OpenTelemetry SDK | Node auto-instrumentation, loaded before the app by `NODE_OPTIONS=--import /app/dist/instrumentation.js` (it registers the ES-module hook, without which HTTP is not traced); traces and metrics over OTLP, logs not exported (stdout is collected) | `src/instrumentation.ts`, `Dockerfile` |
| Logs | JSON on stdout (`pino`) | `src/app.ts`, `src/worker.ts` |
| Image tags | `<run number>-<short sha>`, never `latest` | the shared [`app.yml`](https://github.com/samclement/swhurl-app-template-typescript/blob/main/.github/workflows/app.yml) |

Every app also gets `src/platform.ts`: `identify()` tells a web app whether a request comes from another app (a platform-issued token for this app alone), a signed-in person or nobody, and `service("name")` calls an app this one has been granted a call to on the platform, with this app's token for it ([calling another app](https://github.com/samclement/swhurl-platform/blob/main/docs/apps.md#calling-another-app)). It uses Node's own `crypto`, so it adds no dependency.

`src/events.ts` does the same for [events](https://github.com/samclement/swhurl-platform/blob/main/docs/apps.md#events): `publish("created", data)` and `subscribe("orders.created", handler)` for the events it publishes (declared in `swhurl.yaml` or `asyncapi.yaml`) and has been granted to receive, over NATS JetStream with the app's own key, as CloudEvents carrying the trace. It is the one runtime dependency this adds (`nats`), loaded only when an app uses events.

What the platform injects (the preset's `--otlp`): `OTEL_EXPORTER_OTLP_ENDPOINT` (the collector on the pod's node), `OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf` and `OTEL_SERVICE_NAME` (the app name). Nothing in this repository names the cluster; the platform owns the Kubernetes manifests.

Sign-in happens before requests reach the app; it can read the user from `X-Auth-Request-Email`, `X-Auth-Request-User` and `X-Auth-Request-Preferred-Username`.

## Local development

Render an app first (`template/` holds Jinja files, so it does not build as it is), then in it:

```bash
uvx copier copy --vcs-ref HEAD --data app_name=try-it . /tmp/try-it && cd /tmp/try-it
npm install
npm run dev                             # the SDK stays off locally (the image turns it on)
curl http://localhost:8080/healthz      # web
npm run check                           # type-check without writing JavaScript
npm run build && npm test               # the tests run against the built app
```

To see telemetry locally, `npm run build`, then `OTEL_TRACES_EXPORTER=console node --import ./dist/instrumentation.js dist/main.js` prints spans (or run an OpenTelemetry collector on `localhost:4318` and drop the variable).

## Checks and dependency updates

The shared workflow checks each PR and requires those checks for every published image: its `.github/workflows/container.yml` calls the template's [`app.yml`](https://github.com/samclement/swhurl-app-template-typescript/blob/main/.github/workflows/app.yml), so Renovate proposes updates to its pinned workflow version. Docker compiles and type-checks once with `npm run build`, then runs `npm test --if-present` against that JavaScript. The `checked-runtime` target copies the tested output into the production image; a compilation or test failure stops the image build. Development dependencies, tests and their fixtures stay in the build stages. Dependency installation remains separately cached ahead of the source files.

CI then smoke-tests the image the way the cluster runs it (read-only root filesystem, only `/tmp` writable, and `/data` with a database), read from the app's `swhurl.yaml`: a web app must answer its health path within 120 s (the platform's start-up allowance) and then `/`, and every app must stay up. SQLite images must apply migrations, write events, then preserve those rows and write again after a container restart using the same data directory. Only `main` pushes the image.

The generated Container workflow sets `checks-in-image: true` and selects `checked-runtime` explicitly. For existing apps, update the Dockerfile and this input together in a reviewed change. Updating only the shared workflow version keeps the older runner checks by default. Enabling the input with an older Dockerfile fails because its required target is absent. `npm run check` remains available for local type-checking without emitting JavaScript.

The run that publishes an image builds, tests and smoke-tests it itself, so the tag and the image's `org.opencontainers.image.revision` label name the same commit; a PR image is never republished, and the generated caller grants only `contents: read` and `packages: write`.

The workflow builds the platform's Go declaration producer from an immutable platform revision, using that module's pinned Go version and dependency checksums. Its source and binary stay outside the app's Docker context. `swhurl-v2 image-declaration --app-dir .` reads `swhurl.yaml` and the documents it names; a refusal stops the build before publication, without a Python fallback. Template CI checks the image's version-2 declaration, minimum memory and exact API/events/flags document bytes. Template CI uses Go to render and the runner's Python standard library for smoke-test assertions. The local parity check uses Copier only to render the historical baseline.

[Renovate](https://docs.renovatebot.com/) opens the update pull requests. `renovate.json` extends the template's shared [`renovate-preset.json`](https://github.com/samclement/swhurl-app-template-typescript/blob/main/renovate-preset.json), so rule changes there reach every app:

| Update | What happens |
| --- | --- |
| Minor, patch, digest | Merges itself once every check passes; the merge publishes an image, which deploys to staging. Promote to production as usual |
| Major | Waits for you to review and merge |
| OpenTelemetry packages | One grouped pull request |

**Keep a test.** `test/healthz.test.mjs` is the minimum; add tests for what the app does. An app without tests should not merge updates unchecked: set `"automerge": false` in its `renovate.json`, so updates wait for you, and check staging before promoting.

Renovate runs here because the Renovate GitHub App is installed for all repositories with a config file required; a new app repository is picked up on its next run, with no onboarding pull request. The Dependency Dashboard issue lists pending updates.

## Seed metadata and publication gate

The renderer does not know where the source came from and writes no `.copier-answers.yml`. At cutover,
the platform creator must verify the acquired source against the pinned full commit SHA, render from
that source, and exclusively create `.copier-answers.yml` before snapshotting or creating the app
repository. Its five unquoted scalars are `_commit`, `kind`, `database`, `api` and `frontend` (default
`none`), with answers from the same validated catalogue selection as the render. A failed render or
metadata write stops creation. This is seed lookup metadata, not a Copier update contract. The local
check tests the file contract in a separate scratch fixture using the verified Copier baseline commit;
it never attributes uncommitted render output to that commit.

The seed job looks for `ghcr.io/samclement/swhurl-app-template-typescript:seed-<template commit>-<kind>-<database>-<api>-<frontend>`
and copies a matching seed to `<app>:0-<sha>` on the app's first push run. The platform waits for the
app's own `<run>-<sha>` build, whose revision label names the app commit rather than the template
commit. Missing seeds do not stop that build. Template main keeps seeds for 30 days.

**Publication and production cutover are pending operator approval.** Publish the exact platform
renderer commit first; Template CI cannot fetch it while it is local only. Then validate and release
the matching reusable workflow at an immutable tag. The generated caller still uses its existing
released `v0.2.26` pin for offline parity; advance it to the verified release in a separate approved
change. Before advancing the platform catalogue, verify the final template SHA, its three matching
seed tags and the creator's first-run metadata handoff. Neither this local check nor the current
caller pin verifies that publication sequence.
