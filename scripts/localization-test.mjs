// Check the two shipped languages and simple Russian literals before Xcode.
// Device packaging separately checks the actual compiled string tables.
import { strict as assert } from 'node:assert'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

const raw = readFileSync('Worktact/Resources/Localizable.xcstrings', 'utf8')
const { strings, sourceLanguage } = JSON.parse(raw)
const keys = Object.keys(strings)
assert.equal(sourceLanguage, 'ru')
assert.ok(keys.length)
assert.equal(keys.length, (raw.match(/^    ".+": \{$/gm) || []).length, 'duplicate or malformed keys')
const formats = text => [...text.matchAll(/%(?:[1-9]\d*\$)?(lld|llu|d|f|@|%)/g)].map(m => m[1])
for (const [key, value] of Object.entries(strings)) {
  const local = value.localizations
  for (const language of ['ru','en']) {
    const unit = local[language]?.stringUnit
    assert.ok(unit?.state === 'translated' && unit.value.trim(), 'missing translation')
    assert.deepEqual(formats(unit.value), formats(key), 'incompatible format fields')
  }
  assert.equal(local.ru.stringUnit.value, key)
  assert.ok(!/[а-яё]/i.test(local.en.stringUnit.value), 'untranslated English value')
}

for (const file of readdirSync('Worktact', { recursive: true })) {
  if (!file.endsWith('.swift') || file.endsWith('Previews.swift')) continue
  const lines = readFileSync(join('Worktact', file), 'utf8').split(/\r?\n/)
  for (const [index, line] of lines.entries()) {
    if (line.trim().startsWith('//')) continue
    for (const match of line.matchAll(/"([^"\\\n]*)"/g)) {
      if (!/[а-яё]/i.test(match[1])) continue
      assert.ok(Object.hasOwn(strings, match[1]), 'missing catalog key in ' + file + ':' + (index + 1))
    }
  }
}
console.log('Validated RU and EN string units:', keys.length * 2)
