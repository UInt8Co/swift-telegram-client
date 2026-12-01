#!/usr/bin/env bash
# Regenerates Sources/TelegramSchema from a TL schema.
#
# The committed Schemas/api.json is the pinned source of truth: it is what the
# checked-in Swift was generated from, so a plain run reproduces the tree
# byte-for-byte and a diff means someone edited generated code by hand.
#
# Usage:
#   Scripts/generate-schema.sh                      # regenerate from Schemas/api.json
#   Scripts/generate-schema.sh --fetch --layer 229  # re-pin from Telegram's published schema
#   Scripts/generate-schema.sh --from-mtcute <dir>  # re-pin from an mtcute checkout
#   Scripts/generate-schema.sh --from-tdlib <telegram_api.tl> --layer 234
#                                                   # re-pin from TDLib's TL text
#
# SWIFT_MTPROTO=<dir> builds the generator from that swift-mtproto checkout
# instead of the resolved dependency in .build/checkouts — for regenerating
# against a generator change before it is released, or when the package was
# resolved by another build system that keeps its checkouts elsewhere.
#
# Telegram publishes the current layer as JSON in the same `{constructors,
# methods}` shape the generator consumes, so --fetch needs no conversion and no
# extra tooling. --from-mtcute reads mtcute's packed `{l, e}` layout instead
# (Scripts/convert-tl-schema.ts, which needs Deno) and takes the layer number
# from the schema itself — useful when pinning the exact layer another client
# speaks. --from-tdlib reads TDLib's `td/generate/scheme/telegram_api.tl`
# (Scripts/convert-tdlib-schema.ts, also Deno) for a layer TDLib publishes
# before mtcute does; the TL text carries no layer number, so --layer is
# required.
set -euo pipefail
cd "$(dirname "$0")/.."

SCHEMA_JSON="https://corefork.telegram.org/schema/json"
FETCH=0
MTCUTE=""
TDLIB=""
LAYER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --fetch) FETCH=1; shift ;;
    --from-mtcute) MTCUTE="${2:?--from-mtcute needs a directory}"; shift 2 ;;
    --from-tdlib) TDLIB="${2:?--from-tdlib needs a telegram_api.tl file}"; shift 2 ;;
    --layer) LAYER="${2:?--layer needs a number}"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [ -n "$MTCUTE" ]; then
  DENO="${DENO:-$(command -v deno || echo "$HOME/.deno/bin/deno")}"
  PACKED="$MTCUTE/packages/core/src/tl/api-schema.json"
  [ -f "$PACKED" ] || { echo "error: $PACKED not found" >&2; exit 1; }
  GOT="$("$DENO" eval "console.log(JSON.parse(await Deno.readTextFile('$PACKED')).l)")"
  if [ -n "$LAYER" ] && [ "$GOT" != "$LAYER" ]; then
    echo "error: $PACKED is layer $GOT but --layer says $LAYER." >&2
    exit 1
  fi
  "$DENO" run --allow-read --allow-write Scripts/convert-tl-schema.ts "$PACKED" Schemas/api.json
  echo "$GOT" > Schemas/latest-layer.txt
elif [ -n "$TDLIB" ]; then
  [ -n "$LAYER" ] || { echo "error: --from-tdlib needs --layer <n>" >&2; exit 1; }
  [ -f "$TDLIB" ] || { echo "error: $TDLIB not found" >&2; exit 1; }
  DENO="${DENO:-$(command -v deno || echo "$HOME/.deno/bin/deno")}"
  "$DENO" run --allow-read --allow-write Scripts/convert-tdlib-schema.ts "$TDLIB" Schemas/api.json
  echo "$LAYER" > Schemas/latest-layer.txt
elif [ "$FETCH" = 1 ]; then
  # Telegram's published JSON carries no layer number, so pinning one is the
  # caller's statement about what was downloaded.
  [ -n "$LAYER" ] || { echo "error: --fetch needs --layer <n>" >&2; exit 1; }
  curl -fsSL "$SCHEMA_JSON" -o Schemas/api.json
  echo "$LAYER" > Schemas/latest-layer.txt
fi

LATEST_LAYER="$(cat Schemas/latest-layer.txt)"
echo "==> Generating layer $LATEST_LAYER from Schemas/api.json"

# The generator ships with swift-mtproto; build it from this package's own
# resolved dependencies so the emitted code matches the TLCoding runtime that
# will compile it. SWIFT_MTPROTO overrides the checkout (see the header).
SWIFT_MTPROTO="${SWIFT_MTPROTO:-.build/checkouts/swift-mtproto}"
swift build -j "${SWIFT_BUILD_JOBS:-4}" --package-path "$SWIFT_MTPROTO" --product mtproto-gen-swift
TOOL="$(swift build --package-path "$SWIFT_MTPROTO" --product mtproto-gen-swift --show-bin-path)/mtproto-gen-swift"

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

# --mode client emits the `TLClient` async facade over every method as well as
# the types. The root `TL` namespace is declared by MTProtoBaseSchema (the
# low-level MTProto schema), so this run extends it rather than redeclaring it.
# --exclude-namespace mtcute drops the vendor entries that checkout splices into
# its own schema; they are client-internal and must never reach generated code.
# --split-modules emits ~56 modules re-exported by a TelegramSchema umbrella, so
# one namespace's RPCs recompile on their own and the rest come from cache.
"$TOOL" --schema-url Schemas/api.json --output "$SCRATCH/out" \
  --mode client --visibility public \
  --root-namespace-module MTProtoBaseSchema \
  --exclude-namespace mtcute \
  --split-modules TelegramSchema

# Everything under the directory is generated, so it is replaced wholesale — no
# module survives its removal from the manifest.
rm -rf Sources/TelegramSchema
cp -r "$SCRATCH/out" Sources/TelegramSchema

# The layer is a property of the schema, so it is recorded with it rather than
# restated by hand somewhere a regeneration would not reach.
cat > Sources/TelegramSchema/Support/TelegramSchemaLayer.swift <<EOF
// Generated by Scripts/generate-schema.sh. DO NOT EDIT.

/// The API layer \`TelegramSchema\` was generated from.
public enum TelegramSchemaLayer {
  public static let current: Int32 = $LATEST_LAYER
}
EOF

# The module set follows the schema, so the manifest follows the module set.
DENO="${DENO:-$(command -v deno || echo "$HOME/.deno/bin/deno")}"
"$DENO" run --allow-read --allow-write Scripts/generate-package-targets.ts

# Where a received value can hold a User or a Chat follows the schema too, and
# TelegramClient's observer of received peers reads exactly those positions.
"$DENO" run --allow-read --allow-write Scripts/generate-received-peers.ts

echo "Regenerated layer $LATEST_LAYER into Sources/TelegramSchema."
