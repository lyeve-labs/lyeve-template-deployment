#!/usr/bin/env bash
# Checks the host files: each one against its host's schema or linter, and the
# LyEve releases they name against each other. Needs pipx or uvx, curl and jq.
set -uo pipefail
cd "$(dirname "$0")/.." || exit

if command -v uvx >/dev/null; then tool() { uvx -q --from "$1" "${@:2}"; }; else tool() { pipx run --spec "$1" "${@:2}"; }; fi
fails=0
check() { if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fails=$((fails + 1)); fi; }
same_releases() {
  local name
  for name in lyeve-core lyeve-console caddy; do
    [ "$(grep -hoE "$name:[0-9][0-9a-z.-]*" container/Dockerfile vm/compose.yaml | sort -u | wc -l)" = 1 ] || return 1
  done
}

json_reads() { jq -e . "$@" >/dev/null; }

check "container/ and vm/ run the same releases" same_releases
check "render.yaml" tool check-jsonschema check-jsonschema --schemafile https://render.com/schema/render.yaml.json render.yaml
check "aws/vm.yaml" tool cfn-lint cfn-lint aws/vm.yaml
check "the site workflows" tool actionlint-py actionlint site/github-actions/*.yml .github/workflows/*.yml
check "the scripts" tool shellcheck-py shellcheck vm/*.sh test/*.sh
check "the JSON files" json_reads azure/vm.json container/app.json site/vercel.json site/wrangler.jsonc

[ "$fails" -eq 0 ] || exit 1
