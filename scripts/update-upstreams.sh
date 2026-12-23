#!/usr/bin/env bash
# Resolve the latest upstream versions of the three programs baked into the
# image — the pi coding agent, herdr, and the Ovis web UI plugin — and rewrite
# the pins in Dockerfile, docker-compose.yml and .env.example when they moved.
#
# Writes to $GITHUB_OUTPUT when set: changed=true|false and summary="...".
# Fails closed: an unreachable upstream, a malformed version or a missing pin
# line exits non-zero and leaves every file untouched (all resolutions happen
# before the first write).
set -euo pipefail

cd "$(dirname "$0")/.."

fail() { echo "ERROR: $*" >&2; exit 1; }

# Resolve everything before touching a file.
fetch() { curl -fsSL --retry 3 --retry-delay 2 --max-time 30 "$@"; }
# jq is in the image but not guaranteed on a developer's host; python3 is.
json_field() { python3 -c 'import json,sys; v=json.load(sys.stdin).get(sys.argv[1]); print(v if isinstance(v,str) else "")' "$1"; }

PI=$(fetch https://registry.npmjs.org/@earendil-works/pi-coding-agent/latest | json_field version)
[[ "$PI" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "could not resolve pi version (got '${PI}')"

HERDR_RAW=$(fetch https://herdr.dev/latest.json | json_field version)
HERDR=${HERDR_RAW#v}
[[ "$HERDR" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "could not resolve herdr version (got '${HERDR_RAW}')"

auth=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
  auth=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi
# Releases, not tags: the plugin pins a release tag (the UI's update check and
# the release notes both key off GitHub Releases), so a pushed tag does not ship.
OVIS=$(fetch ${auth[@]+"${auth[@]}"} -H "Accept: application/vnd.github+json" \
  https://api.github.com/repos/devswha/ovis/releases/latest | json_field tag_name)
[[ -n "$OVIS" ]] || fail "could not resolve Ovis release tag"
OVIS="v${OVIS#v}"
[[ "$OVIS" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "could not resolve Ovis release tag (got '${OVIS}')"

dockerfile_arg() {
  local v
  v=$(sed -n "s/^ARG $1=//p" Dockerfile | head -n1)
  [ -n "$v" ] || fail "Dockerfile has no 'ARG $1=' line"
  printf '%s' "$v"
}
compose_default() {
  local v
  v=$(sed -n "s/.*\${$1:-\([^}]*\)}.*/\1/p" docker-compose.yml | head -n1)
  [ -n "$v" ] || fail "docker-compose.yml has no \${$1:-...} default"
  printf '%s' "$v"
}
env_example_pin() {
  grep -q "^# $1=" .env.example || fail ".env.example has no '# $1=' documented pin"
}

OLD_PI=$(dockerfile_arg PI_CODING_AGENT_VERSION)
OLD_HERDR=$(dockerfile_arg HERDR_VERSION)
OLD_OVIS=$(dockerfile_arg HERDR_WEB_UI_VERSION)
compose_default PI_CODING_AGENT_VERSION >/dev/null
compose_default HERDR_VERSION >/dev/null
compose_default HERDR_WEB_UI_VERSION >/dev/null
env_example_pin PI_CODING_AGENT_VERSION
env_example_pin HERDR_VERSION
env_example_pin HERDR_WEB_UI_VERSION

before=$(cat Dockerfile docker-compose.yml .env.example | sha256sum)

set_dockerfile_arg() { sed -i -E "s|^ARG $1=.*|ARG $1=$2|" Dockerfile; }
set_compose_default() { sed -i -E "s|(\\\$\{$1:-)[^}]*|\1$2|" docker-compose.yml; }
set_env_example_pin() { sed -i -E "s|^# $1=.*|# $1=$2|" .env.example; }

set_dockerfile_arg PI_CODING_AGENT_VERSION "$PI"
set_dockerfile_arg HERDR_VERSION "$HERDR"
set_dockerfile_arg HERDR_WEB_UI_VERSION "$OVIS"

set_compose_default PI_CODING_AGENT_VERSION "$PI"
set_compose_default HERDR_VERSION "$HERDR"
set_compose_default HERDR_WEB_UI_VERSION "$OVIS"

set_env_example_pin PI_CODING_AGENT_VERSION "$PI"
set_env_example_pin HERDR_VERSION "$HERDR"
set_env_example_pin HERDR_WEB_UI_VERSION "$OVIS"

# Compare against the pre-rewrite bytes, not git status: an unrelated local
# edit must not look like a version update.
after=$(cat Dockerfile docker-compose.yml .env.example | sha256sum)
if [ "$before" = "$after" ]; then
  changed=false
else
  changed=true
fi

summary="pi ${OLD_PI} -> ${PI}, herdr ${OLD_HERDR} -> ${HERDR}, Ovis ${OLD_OVIS} -> ${OVIS}"
echo "$summary"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "changed=${changed}"
    echo "summary=${summary}"
  } >> "$GITHUB_OUTPUT"
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Upstream versions"
    echo ""
    echo "| Component | Was | Now |"
    echo "| --- | --- | --- |"
    echo "| pi | \`${OLD_PI}\` | \`${PI}\` |"
    echo "| herdr | \`${OLD_HERDR}\` | \`${HERDR}\` |"
    echo "| Ovis | \`${OLD_OVIS}\` | \`${OVIS}\` |"
  } >> "$GITHUB_STEP_SUMMARY"
fi
