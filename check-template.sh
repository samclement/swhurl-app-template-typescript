#!/usr/bin/env bash
# Local acceptance only: no workflow execution, registry publication or app creation.
set -Eeuo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
platform=${SWHURL_PLATFORM_DIR:-/home/sam/ghq/github.com/samclement/swhurl-platform}
engine=${CONTAINER_ENGINE:-podman}
renderer=13339625f878ad3ad060bebca22fb185df502c92
# Upstream Copier source merged into the Go template, including its dependency updates.
baseline=42fa00845f89382bc0f603228ed2e502385a9456
app=contract-check
description='App "example" & <docs>'
work=$(mktemp -d)
container=
image=
cleanup() {
  local result=$?
  if [[ -n $container ]]; then
    if (( result != 0 )); then "$engine" logs "$container" >&2 || true; fi
    "$engine" rm -f "$container" >/dev/null || true
  fi
  if [[ -n $image ]]; then "$engine" image rm "$image" >/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

# Read the exact approved revision without writing to the platform checkout.
mkdir "$work/platform"
git -C "$platform" archive "$renderer" v2 | tar -x -C "$work/platform"
v2="$work/platform/v2"
contract="$v2/contract/stacks.json"
cli="$work/swhurl-v2"
GOTOOLCHAIN=local GOPROXY=off GOSUMDB=off CGO_ENABLED=0 go build -C "$v2" -o "$cli" ./cmd/swhurl-v2
copier=$(jq -er .copier "$contract")
git clone --quiet --revision="$baseline" -- "$root" "$work/baseline"
acquired=$(git -C "$work/baseline" rev-parse --verify 'HEAD^{commit}')
test "$acquired" = "$baseline"
test "$(jq -r '[.types | to_entries[] | select(.value.stacks | index("typescript")) | .key] | sort | join(" ")' "$contract")" = 'api web-app worker'

# Exercise the creator's file contract only in scratch; the worktree render has no commit SHA.
write_provenance() {
  local out=$1 revision=$2
  [[ $revision =~ ^[0-9a-f]{40}$ && $revision == "$acquired" ]] || {
    echo 'Provenance requires the verified acquired-source commit' >&2
    return 1
  }
  python3 - "$out/.copier-answers.yml" "$revision" "$kind" "$database" "$api" "$frontend" <<'PY'
import sys
from pathlib import Path

with Path(sys.argv[1]).open('x', encoding='utf-8') as metadata:
    for key, value in zip(('_commit', 'kind', 'database', 'api', 'frontend'), sys.argv[2:], strict=True):
        print(f'{key}: {value}', file=metadata)
PY
}

reject() {
  if "$@"; then printf 'Unexpected success: %s\n' "$*" >&2; return 1; fi
}

render() {
  "$cli" app-template render --template "$root/template" --contract "$contract" \
    --stack typescript --app "$app" --description "$description" "$@"
}
reject render --type scheduled-job --out "$work/rejected"
test ! -e "$work/rejected"

sqlite_snapshot() {
  python3 - "$1" "$2" "${3:-}" <<'PY'
import json, shutil, sqlite3, sys, tempfile
from pathlib import Path

path = Path(sys.argv[1])
# Even a read-only SQLite connection can create WAL sidecars owned by the host user.
with tempfile.TemporaryDirectory() as scratch:
    copy = Path(scratch) / 'data'
    shutil.copytree(path.parent, copy)
    with sqlite3.connect((copy / path.name).as_uri() + '?mode=ro', uri=True) as db:
        migrations = db.execute('SELECT name FROM schema_migrations ORDER BY name').fetchall()
        events = db.execute('SELECT * FROM events ORDER BY rowid').fetchall()
assert migrations and events, 'startup did not migrate or the app did not write data'
if sys.argv[3] == 'verify':
    before_migrations, before_events = json.loads(Path(sys.argv[2]).read_text())
    assert before_migrations == [list(row) for row in migrations], 'migrations changed after restart'
    assert before_events == [list(row) for row in events[:len(before_events)]], 'data did not survive restart'
    assert len(events) > len(before_events), 'the app did not write after restart'
else:
    Path(sys.argv[2]).write_text(json.dumps([migrations, events]))
PY
}

stays_running() {
  for _ in 1 2 3 4; do
    sleep 1
    test "$("$engine" inspect --format '{{.State.Running}}' "$container")" = true
  done
}

visit_web() {
  local url path example=/
  url="http://$("$engine" port "$container" 8080/tcp)"
  if [[ $frontend == vite ]]; then example=/api/hello; fi
  for ((i=0; i<120; i++)); do
    if curl -fsS --max-time 2 "$url/healthz" >/dev/null 2>&1; then break; fi
    test "$("$engine" inspect --format '{{.State.Running}}' "$container")" = true
    sleep 1
  done
  for path in /healthz / "$example" /openapi.json; do
    curl -fsS --max-time 2 "$url$path" >/dev/null
  done
}

for type in web-app api worker; do
  echo "=== $type: render, parity, provenance fixture and platform declaration ==="
  out="$work/$type"
  old="$work/copier-$type"
  fixture="$work/provenance-$type"
  render --type "$type" --out "$out"
  selection=$(jq -er --arg type "$type" '.types[$type] | .answers + {exposure} |
    [.kind, .database, .api, (.frontend // "none"), .exposure] | @tsv' "$contract")
  IFS=$'\t' read -r kind database api frontend exposure <<< "$selection"
  uvx "$copier" copy --quiet --defaults --vcs-ref "$acquired" \
    --data "app_name=$app" --data "description=$description" --data "kind=$kind" \
    --data "database=$database" --data "api=$api" --data "frontend=$frontend" "$work/baseline" "$old"
  mkdir "$fixture"
  reject write_provenance "$fixture" "${acquired:0:7}"
  test ! -e "$fixture/.copier-answers.yml"
  reject write_provenance "$fixture/missing-parent" "$acquired"
  write_provenance "$fixture" "$acquired"
  # Read the keys in the order and scalar format of the existing seed job.
  sed -n 's/^_commit: *//p' "$fixture/.copier-answers.yml" | grep -Fx "$acquired"
  for key in kind database api frontend; do
    expected=$(sed -n "s/^$key: *//p" "$old/.copier-answers.yml")
    test -n "$expected"
    test "$(sed -n "s/^$key: *//p" "$fixture/.copier-answers.yml")" = "$expected"
  done
  test "$(wc -l < "$fixture/.copier-answers.yml")" -eq 5
  cp "$fixture/.copier-answers.yml" "$fixture/expected"
  reject write_provenance "$fixture" "$acquired"
  cmp "$fixture/expected" "$fixture/.copier-answers.yml"
  rm "$old/.copier-answers.yml"
  # Normalize only the deliberately changed caller line in the historical output.
  python3 - "$old/.github/workflows/container.yml" "$out/.github/workflows/container.yml" <<'PYTHON'
import sys
from pathlib import Path

old, out = map(Path, sys.argv[1:])
old_line = b'    uses: samclement/swhurl-app-template-typescript/.github/workflows/app.yml@v0.2.26\n'
new_line = b'    uses: samclement/swhurl-app-template-typescript/.github/workflows/app.yml@f19ea8533fecdfc7f38ffe1497a754a57fcb7f7e # v0.2.27\n'
historical = old.read_bytes().splitlines(keepends=True)
if historical.count(old_line) != 1 or out.read_bytes().splitlines(keepends=True).count(new_line) != 1:
    sys.exit('Expected exactly one historical v0.2.26 caller line and one pinned v0.2.27 caller line')
historical[historical.index(old_line)] = new_line
old.write_bytes(b''.join(historical))
PYTHON
  diff -r --no-dereference "$old" "$out"
  diff -u <(cd "$old" && find . -type f -perm /111 | LC_ALL=C sort) \
    <(cd "$out" && find . -type f -perm /111 | LC_ALL=C sort)
  "$cli" names --catalogue "$v2/contract/names.json" --app-dir "$out"
  "$cli" image-declaration --app-dir "$out" > "$work/$type.label"
  "$cli" declaration --label "$work/$type.label" --app "$app" --team demo --exposure "$exposure" > "$work/$type.json"

  echo "=== $type: install, type-check, build and test ==="
  (cd "$out" && npm ci && npm run check && npm run build && npm test)
  if [[ $frontend == vite ]]; then
    (cd "$out/web" && npm ci && npm run check && npm run build)
  fi

  echo "=== $type: checked-runtime image and smoke ==="
  label=$(<"$work/$type.label")
  image="localhost/$(basename "$work" | tr '[:upper:]' '[:lower:]')-$type:smoke"
  "$engine" build --platform linux/amd64 --target checked-runtime --label "$label" -t "$image" "$out"
  actual=$("$engine" image inspect --format '{{index .Config.Labels "platform.swhurl.com/declaration"}}' "$image")
  test "platform.swhurl.com/declaration=$actual" = "$label"
  args=(--read-only --tmpfs /tmp)
  if [[ $kind == web ]]; then args+=(-p 127.0.0.1::8080); fi
  if [[ $database == sqlite ]]; then
    data="$work/data-$type"
    mkdir -m 1777 "$data"
    args+=(-v "$data:/data" -e DATABASE_PATH=/data/app.db)
  fi
  container="${image#*/}"
  container="${container%:*}"
  "$engine" run -d --name "$container" "${args[@]}" "$image"
  if [[ $kind == web ]]; then visit_web; fi
  stays_running
  if [[ $kind == worker ]]; then
    "$engine" logs "$container" > "$work/worker.log"
    grep -F '"msg":"work done"' "$work/worker.log"
  fi
  if [[ $database == sqlite ]]; then
    "$engine" stop "$container"
    sqlite_snapshot "$data/app.db" "$work/$type.sqlite.json"
    "$engine" start "$container"
    visit_web
    stays_running
    "$engine" stop "$container"
    sqlite_snapshot "$data/app.db" "$work/$type.sqlite.json" verify
  fi
  "$engine" rm -f "$container" >/dev/null
  container=
  "$engine" image rm "$image" >/dev/null
  image=
  echo "=== $type: passed ==="
done
