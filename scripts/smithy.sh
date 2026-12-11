#!/usr/bin/env bash
#
# Smithy CLI を OS ごとの zip で落として直接走らせる。**JVM を入れる必要は無い** —— zip に JRE が
# 同梱されている。手元 (darwin-aarch64) でも CI (linux-x86_64) でも同じ script で、コンテナも
# brew も要らない。
#
#   bash scripts/smithy.sh          # format --check → build → generated/ に写す (pnpm run smithy)
#   bash scripts/smithy.sh format   # model/ を整形する (list は 1 行 1 要素になる)
#   bash scripts/smithy.sh lock     # Maven の依存を smithy-lock.json に固定する
#
# 生成物 (generated/ssdk・generated/client・generated/openapi.json) は commit する。読む人が JVM 無しで
# 読めるため、そして runtime の image に codegen を持ち込まないため。CI は同じ script を走らせて
# `git diff --exit-code -- generated` を見る (pnpm run smithy:check) —— model と生成物がずれていれば赤。
#
# server は source の projection (smithy-build.json の plugins)、client は projections.client。同じ model
# から出るので、client で server を叩く契約試験 (test/client.test.ts) が「手で書いた service.ts が model
# どおりか」を言える。client は npm には出さず image にも入れない —— 消費者は当面その試験だけ。
#
# `generated/ssdk` と `generated/client` は毎回消して作り直す。model から消えた operation の生成物が
# 残らないように。`generated/package.json` (type: commonjs と、生成 client が読む version) は外に在るので残る。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION=1.73.0

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) DIST=darwin-aarch64 ;;
  Darwin-x86_64) DIST=darwin-x86_64 ;;
  Linux-x86_64) DIST=linux-x86_64 ;;
  Linux-aarch64) DIST=linux-aarch64 ;;
  *)
    echo "知らない OS/arch: $(uname -s)-$(uname -m)" >&2
    exit 1
    ;;
esac

ng() {
  echo "NG: $*" >&2
  exit 1
}

# つなぎの一時の失敗 (時間切れ・429・5xx・つなぐ前の断り) は、少し待って送り直す。404 などの書き違いは早く落とす
# (--retry-all-errors は使わない)。-f で、HTTP の誤り (429 の頁など) を zip として書かずに落とす。
CURL_RETRY=(--retry 5 --retry-connrefused --retry-delay 5 --connect-timeout 20)

# zip を取る。CI で GITHUB_TOKEN が在れば、認証を付けて releases API から取る (t-24ys。台帳 #1322)。
# 認証の無い github.com への要求は出どころの IP で数えられ、runner は IP を分け合うので、混むと 429 で断られる (roster・pagetray
# の CI で見た。台帳 #1306。断った host は確かめていない。次に落ちたら、curl_zip が出す host で見分ける。転送先の置き場が
# 断っていたなら、token では直らない)。
# token は CI (GITHUB_ACTIONS が true) でだけ GITHUB_TOKEN から読む (手元の shell にほかの用の token があっても、api.github.com へ
# 送らない)。命令の行に書かず、$work (終わりに消す) の中の file から -H @ で渡す (ps にも log にも出さない)。API が返す
# asset の転送先 (置き場の host) へは、host が替わるので curl が Authorization を送らない (--location-trusted は使わない)。
# token が無い時 (手元) は、認証なしで取る。API が断った時は、認証なしへ戻さずに落とす (黙って戻すと、CI の token の
# 道が壊れても気づかない)。API の答えは jq で読む (CI の runner には在る。手元の道は jq が要らない)。
# zip を取り損ねた時は、最後に答えた host と状態の code を出す (429 を返したのが github.com・api.github.com か、転送先の
# 置き場か、を次に見分けるため。転送先の URL は署名の query を持つので、全体は出さない。%{urle.host} は curl 8.1 から)。
curl_zip() {
  local where
  where=$(curl -fsSL "${CURL_RETRY[@]}" -w '%{urle.host} %{http_code}' "$@") ||
    ng "Smithy CLI の zip を取れない (最後に答えた host と code: ${where:-無し})"
}
fetch_smithy_cli() {
  local out=$1 token="" auth release code hint="" asset
  [ "${GITHUB_ACTIONS:-}" != true ] || token=${GITHUB_TOKEN:-}
  if [ -z "$token" ]; then
    curl_zip -o "$out" "https://github.com/smithy-lang/smithy/releases/download/$VERSION/smithy-cli-$DIST.zip"
    return
  fi
  auth="$work/github-auth"
  release="$work/github-release.json"
  (umask 077 && printf 'Authorization: Bearer %s\n' "$token" >"$auth")
  if ! code=$(curl -fsSL "${CURL_RETRY[@]}" -H "@$auth" -H 'Accept: application/vnd.github+json' -w '%{http_code}' -o "$release" \
    "https://api.github.com/repos/smithy-lang/smithy/releases/tags/$VERSION"); then
    [ "$code" != 401 ] || hint="。token が断られた。step の GITHUB_TOKEN を見る"
    ng "Smithy の $VERSION の release を GitHub の API で読めない (api.github.com が答えた code: ${code:-無し}${hint})"
  fi
  asset=$(jq -r --arg name "smithy-cli-$DIST.zip" '[.assets[] | select(.name == $name) | .url] | if length == 1 then .[0] else "" end' "$release")
  # token を渡すのは GitHub の API の asset だけ (API の答えが思わぬ URL を返しても、そこへは送らない)。
  case "$asset" in
    https://api.github.com/repos/smithy-lang/smithy/releases/assets/*) ;;
    *) ng "Smithy の $VERSION の release に smithy-cli-$DIST.zip の asset が無い" ;;
  esac
  curl_zip -H "@$auth" -H 'Accept: application/octet-stream' -o "$out" "$asset"
  rm -f "$auth"
}

CLI="$ROOT/.smithy-cli/$VERSION/smithy-cli-$DIST/bin/smithy"
if [ ! -x "$CLI" ]; then
  echo "Smithy CLI $VERSION ($DIST) を落とす → .smithy-cli/" >&2
  mkdir -p "$ROOT/.smithy-cli/$VERSION"
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  fetch_smithy_cli "$work/smithy-cli.zip"
  unzip -q "$work/smithy-cli.zip" -d "$ROOT/.smithy-cli/$VERSION"
fi

cd "$ROOT"
case "${1:-build}" in
  format)
    "$CLI" format model/
    ;;
  lock)
    "$CLI" lock
    ;;
  build)
    "$CLI" format --check model/
    "$CLI" build --quiet
    rm -rf generated/ssdk generated/client
    mkdir -p generated/ssdk generated/client
    cp -R build/smithy/source/typescript-codegen/src/. generated/ssdk/
    cp -R build/smithy/client/typescript-codegen/src/. generated/client/
    cp build/smithy/source/openapi/TsCompile.openapi.json generated/openapi.json
    echo "generated/ssdk と generated/client と generated/openapi.json を書き直した" >&2
    ;;
  *)
    echo "usage: scripts/smithy.sh [build|format|lock]" >&2
    exit 1
    ;;
esac
