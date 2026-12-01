// Converts a Telegram API schema in TL text form (TDLib's
// `td/generate/scheme/telegram_api.tl`) into the `{ constructors, methods }`
// layout that mtproto-gen-swift consumes — the same layout
// Scripts/convert-tl-schema.ts produces from mtcute's packed schema. It pins a
// layer TDLib publishes before mtcute does.
//
// Only needed for `Scripts/generate-schema.sh --from-tdlib`. Its output must
// stay byte-identical to the Teleblah server's own TL-text converter: the
// server commits the same api.json and generates its schema on top of this
// package's TelegramSchema.
//
// Usage: deno run --allow-read --allow-write convert-tdlib-schema.ts <in.tl> <out.json>
// What mtcute leaves out of a TDLib schema, so a layer converted from either
// source carries the same entries: the TL builtins the generator treats as
// primitives, and the TDLib-internal declarations mtcute's fetch-api.ts filters.
const EXCLUDED = new Set([
  "true",
  "boolFalse",
  "boolTrue",
  "vector",
  "null",
  "ipPort",
  "ipPortSecret",
  "accessPointRule",
  "help.configSimple",
  "test.useConfigSimple",
  "test.parseInputAppEvent",
  "invokeWithBusinessConnectionPrefix",
  "invokeWithGooglePlayIntegrityPrefix",
  "invokeWithApnsSecretPrefix",
  "invokeWithReCaptchaPrefix",
])

// The generator parses `id` as a signed 32-bit decimal.
function signedId(hex: string): string {
  const id = parseInt(hex, 16)
  return (id > 0x7fffffff ? id - 0x100000000 : id).toString()
}

const [inPath, outPath] = Deno.args
const constructors: unknown[] = []
const methods: unknown[] = []
let section: "types" | "functions" = "types"
for (const raw of (await Deno.readTextFile(inPath)).split("\n")) {
  const line = raw.replace(/\/\/.*$/, "").trim()
  if (line === "---types---") section = "types"
  else if (line === "---functions---") section = "functions"
  const m = line.match(/^([\w.]+)#([0-9a-f]{1,8})\s+(.*?)\s*=\s*([^;]+);$/)
  if (!m || EXCLUDED.has(m[1])) continue
  const [, name, hex, body, type] = m
  // `{X:Type}` declares a generic; its uses (`!X`) stay as written.
  const params = body.split(/\s+/).filter((t) => t && !t.startsWith("{"))
    .map((t) => {
      const colon = t.indexOf(":")
      if (colon < 0) throw new Error(`${name}: unexpected token ${t}`)
      return { name: t.slice(0, colon), type: t.slice(colon + 1) }
    })
  if (section === "types") {
    constructors.push({ id: signedId(hex), predicate: name, params, type: type.trim() })
  } else {
    methods.push({ id: signedId(hex), method: name, params, type: type.trim() })
  }
}
await Deno.writeTextFile(outPath, JSON.stringify({ constructors, methods }, null, 1) + "\n")
console.log(`${constructors.length} constructors, ${methods.length} methods`)
