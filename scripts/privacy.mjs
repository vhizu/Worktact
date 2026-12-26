import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const run = (args, input) => execFileSync('git', ['--no-replace-objects', ...args], {
  input, stdio: ['pipe','pipe','pipe'], maxBuffer: 64 * 1024 * 1024
})
const git = (...args) => run(args)
const get = (...args) => git(...args).toString().trim()
const check = (ok, reason) => { if (!ok) throw new Error(reason) }
const text = bytes => new TextDecoder('utf-8', {fatal:true}).decode(bytes)
const known = /^(?:\.gitignore|\.gitattributes|\.githooks\/(?:pre-commit|pre-push|commit-msg)|\.github\/workflows\/[a-z-]+\.yml|project\.yml|README\.md|docs\/[\w-]+\.md|scripts\/[\w-]+\.(?:mjs|sh|py)|(?:Worktact|Tests|UITests)\/(?:[A-Za-z][\w-]*\/)*[A-Za-z][\w-]*\.(?:swift|xcstrings))$/
const dangers = [
  /(?:\/Users\/|\/home\/|[A-Z]:[\\/]|\\\\[a-z0-9.-]+\\)[\w. -]+[\\/]/i,
  /[\w.+-]+@[\w.-]+\.[a-z]{2,}/i,
  /\+\d[\d ()-]{8,}\d/,
  /(?:gh[pousr]_|github_pat_|sk-live-|sk-proj-|xox[baprs]-|AKIA|ASIA|AIza)[\w-]{10,}/,
  /-----BEGIN [A-Z ]*(?:KEY|CERTIFICATE)-----/,
  /(?:password|passwd|api[_-]?key|token|secret|development_team|provisioning_profile\w*)["']?\s*[:=]\s*["']?[\w./+-]{3,}/i,
  /(?:authorization:\s*(?:Basic|Bearer)|https?:\/\/[^/\s]+:[^/\s]+@)/i,
  /(?:^|[^\w])[A-Za-z0-9+/]{90,}={0,2}(?!\w)/,
  /\b(?:latitude|longitude|gpsposition|appleid|udid|serialnumber)\s*[:=]/i,
  /[\x00-\x08\x0b\x0c\x0e-\x1f\u202a-\u202e\u2066-\u2069]/
]

export function scan(bytes) {
  check(bytes.length <= 1024 * 1024, 'size')
  const s = text(bytes)
  dangers.forEach((pattern, index) => check(!pattern.test(s), 'content rule ' + index))
}
export function file(path, bytes) {
  check(known.test(path) && !path.includes('\n'), 'path')
  scan(bytes)
}
function allowedIdentity() {
  return process.env.GITHUB_ACTIONS === 'true' ? null : get('config','--local','worktact.publicAuthor')
}
function author(name, email, expected) {
  check(name === 'vhizu' && /^\d+\+vhizu@users\.noreply\.github\.com$/.test(email), 'identity')
  if (expected !== null) check(email === expected, 'identity mismatch')
}
function local() {
  const expected = allowedIdentity()
  for (const kind of ['AUTHOR', 'COMMITTER']) {
    const m = get('var','GIT_' + kind + '_IDENT').match(/^(.+) <([^>]+)> \d+ [+-]\d+$/)
    check(m, 'metadata')
    author(m[1],m[2],expected)
  }
}
// Batch object reads only. Validate the ID, type, declared length, payload
// and separator of each reply. A truncated or extra record fails closed.
function objects(entries, type, inspect) {
  for (let offset = 0; offset < entries.length; offset += 32) {
    const chunk = entries.slice(offset, offset + 32)
    const input = chunk.map(entry => entry.id + '\n').join('')
    const data = run(['cat-file','--batch'], input)
    let cursor = 0
    for (const entry of chunk) {
      const line = data.indexOf(10,cursor)
      check(line > cursor, 'object header')
      const parts = text(data.subarray(cursor,line)).split(' ')
      check(parts.length === 3 && parts[0] === entry.id && parts[1] === type && /^\d+$/.test(parts[2]), 'object')
      const end = line + 1 + Number(parts[2])
      check(end < data.length && data[end] === 10, 'object length')
      inspect(entry, data.subarray(line + 1, end))
      cursor = end + 1
    }
    check(cursor === data.length, 'extra data')
  }
}
function tree(rows, entries, staged = false) {
  for (const row of text(rows).split('\0').filter(Boolean)) {
    const tab = row.indexOf('\t')
    const [mode, a, b] = row.slice(0,tab).split(' ')
    const path = row.slice(tab+1)
    check(/^100(644|755)$/.test(mode) && (staged ? b === '0' : a === 'blob'), 'mode')
    const id = staged ? a : b
    const key = path + ':' + id
    check(/^[a-f0-9]{40}$/.test(id), 'blob id')
    entries.set(key, {id, path})
  }
}
function inspectFiles(entries) {
  objects([...entries.values()], 'blob', ({path}, data) => file(path,data))
}
export function history(sha) {
  check(/^[a-f0-9]{40}$/.test(sha), 'revision')
  check(get('rev-parse','--is-shallow-repository') === 'false', 'shallow')
  const commits = get('rev-list',sha).split('\n')
  const entries = new Map()
  const expected = allowedIdentity()
  check(commits.every(id=>/^[a-f0-9]{40}$/.test(id)), 'commit id')
  objects(commits.map(id=>({id})), 'commit', ({id},raw) => {
    const split = raw.indexOf('\n\n')
    check(split > 0, 'metadata')
    const headers = text(raw.subarray(0,split)).split('\n')
    for (const role of ['author','committer']) {
      const line = headers.find(x => x.startsWith(role+' '))
      const m = line?.match(/^\w+ (.+) <([^>]+)> \d+ [+-]\d+$/)
      check(m, 'commit metadata')
      author(m[1],m[2],expected)
    }
    check(headers.every(x=>/^(tree|parent) [a-f0-9]{40}$/.test(x) || /^(author|committer) /.test(x))
      && headers.filter(x=>/^(author|committer) /.test(x)).length===2, 'headers')
    scan(raw.subarray(split+2))
    tree(git('ls-tree','-rz',id), entries)
  })
  inspectFiles(entries)
  console.log('Privacy history OK:', commits.length, 'commits,', entries.size, 'file versions')
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const [mode, value] = process.argv.slice(2)
    if (mode === 'staged') {
      local()
      const entries = new Map()
      tree(git('ls-files','--stage','-z'),entries,true)
      inspectFiles(entries)
      console.log('Privacy index OK:', entries.size, 'files')
    } else if (mode === 'message') {
      local()
      scan(readFileSync(value))
    } else if (mode === 'history') {
      history(value)
    } else throw new Error('arguments')
  } catch (error) {
    console.error('Privacy check failed:', /^[a-z0-9 ]{1,30}$/i.test(error.message) ? error.message : 'inspection error')
    process.exitCode = 1
  }
}
