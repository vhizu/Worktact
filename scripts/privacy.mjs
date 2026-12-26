import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const git = (...args) => execFileSync('git', args, {
  stdio: ['ignore','pipe','pipe'], maxBuffer: 64 * 1024 * 1024
})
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
  /(?:password|passwd|api[_-]?key|access[_-]?token|secret|development_team|provisioning_profile\w*)["']?\s*[:=]\s*["']?[\w./+-]{3,}/i,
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
function author(name, email) {
  check(name === 'vhizu' && /^\d+\+vhizu@users\.noreply\.github\.com$/.test(email), 'identity')
  if (process.env.GITHUB_ACTIONS !== 'true') {
    check(email === get('config','--local','worktact.publicAuthor'), 'identity mismatch')
  }
}
function local() {
  for (const kind of ['AUTHOR', 'COMMITTER']) {
    const m = get('var','GIT_' + kind + '_IDENT').match(/^(.+) <([^>]+)> \d+ [+-]\d+$/)
    check(m, 'metadata')
    author(m[1],m[2])
  }
}
const visited = new Set()
function tree(rows, staged = false) {
  for (const row of rows.toString().split('\0').filter(Boolean)) {
    const tab = row.indexOf('\t')
    const [mode, a, b] = row.slice(0,tab).split(' ')
    const path = row.slice(tab+1)
    check(/^100(644|755)$/.test(mode) && (staged ? b === '0' : a === 'blob'), 'mode')
    const id = staged ? a : b
    const key = path + ':' + id
    if (!visited.has(key)) {
      file(path,git('cat-file','blob',id))
      visited.add(key)
    }
  }
}
export function history(sha) {
  check(/^[a-f0-9]{40}$/.test(sha), 'revision')
  check(get('rev-parse','--is-shallow-repository') === 'false', 'shallow')
  const commits = get('rev-list',sha).split('\n')
  for (const id of commits) {
    const raw = git('cat-file','commit',id)
    const split = raw.indexOf('\n\n')
    const headers = text(raw.subarray(0,split)).split('\n')
    for (const role of ['author','committer']) {
      const line = headers.find(x => x.startsWith(role+' '))
      const m = line?.match(/^\w+ (.+) <([^>]+)> \d+ [+-]\d+$/)
      check(m, 'commit metadata')
      author(m[1],m[2])
    }
    check(headers.every(x=>/^(tree|parent) [a-f0-9]{40}$/.test(x) || /^(author|committer) /.test(x))
      && headers.filter(x=>/^(author|committer) /.test(x)).length===2, 'headers')
    scan(raw.subarray(split+2))
    tree(git('ls-tree','-rz',id))
  }
  console.log('Privacy history OK:', commits.length, 'commits,', visited.size, 'file versions')
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const [mode, value] = process.argv.slice(2)
    if (mode === 'staged') {
      local()
      tree(git('ls-files','--stage','-z'),true)
      console.log('Privacy index OK:', visited.size, 'files')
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
