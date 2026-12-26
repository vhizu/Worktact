import { strict as assert } from 'node:assert'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { execFileSync } from 'node:child_process'
import { file, history } from './privacy.mjs'

const marker = 'gh' + 'p_' + 'X'.repeat(36)
for (const bad of ['db.sqlite','old.zip','x.mobileprovision','.env','Tests/photo.jpg','docs/.secret.md','a\n.swift']) {
  assert.throws(()=>file(bad, Buffer.from('synthetic')), /path/)
}
for (const bad of [marker,'/Us'+'ers/Synthetic/Example','dummy'+'@example.invalid','\0','api'+'_key = test1234',
  'PERSONAL_TO'+'KEN=synthetic1234', 'to'+'ken = synthetic1234', '"to'+'ken": "synthetic1234"']) {
  assert.throws(()=>file('README.md', Buffer.from(bad)), /content/)
}
const start = process.cwd()
const dir = mkdtempSync(join(tmpdir(),'synthetic-git-'))
try {
  process.chdir(dir)
  process.env.GIT_CONFIG_COUNT = '1'
  process.env.GIT_CONFIG_KEY_0 = 'safe.directory'
  process.env.GIT_CONFIG_VALUE_0 = process.cwd().replaceAll('\\','/')
  const env = { ...process.env, GIT_DIR:undefined, GIT_WORK_TREE:undefined, GIT_INDEX_FILE:undefined,
    GIT_AUTHOR_NAME:undefined, GIT_AUTHOR_EMAIL:undefined, GIT_COMMITTER_NAME:undefined, GIT_COMMITTER_EMAIL:undefined }
  const git = (...args) => execFileSync('git',args,{env,stdio:'pipe'}).toString().trim()
  git('init','-b','main')
  git('config','core.hooksPath','unused')
  git('config','commit.gpgsign','false')
  git('config','user.name','vhizu')
  const email = '1+vhizu' + '@' + 'users.noreply.github.com'
  git('config','user.email',email)
  git('config','worktact.publicAuthor',email)
  for (const value of ['clean',marker,'removed']) {
    writeFileSync('README.md', value)
    git('add','README.md')
    git('commit','-m','Synthetic history')
    const head = git('rev-parse','HEAD')
    if (value==='clean') history(head)
    else assert.throws(()=>history(head),/content rule/)
  }
} finally {
  process.chdir(start)
  rmSync(dir,{recursive:true,force:true})
}
console.log('Synthetic negatives passed')
