import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import assert from 'node:assert/strict'

// Catch duplicate top-level project types when individual layers were
// compiled separately on Windows. Xcode is authoritative for the module.
function register(source, types) {
  const declaration = /^(?:@\w+(?:\([^)\n]*\))?\s+|(?:indirect|final|public|internal|open|nonisolated)\s+)*(?:enum|class|struct|actor|protocol|typealias)\s+(\w+)\b/gm
  for (const [, name] of source.matchAll(declaration)) {
    if (types.has(name)) throw Error('Duplicate Swift declaration ' + name)
    types.add(name)
  }
}
assert.throws(() => register('struct Sample {}\n@MainActor final class Sample {}', new Set()), /Duplicate/)
register('private struct Sample {}\n  struct Sample {}\nstruct Sample {}', new Set())
for (const folder of ['Worktact', 'Tests', 'UITests']) {
  const types = new Set()
  for (const file of readdirSync(folder, { recursive: true }).filter(name => name.endsWith('.swift'))) {
    register(readFileSync(join(folder, file), 'utf8'), types)
  }
  assert.ok(types.size > 0)
  console.log('Checked Swift declarations', folder, types.size)
}
