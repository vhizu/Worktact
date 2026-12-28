// Execute the actual GRDB migration and reset SQL in a disposable database.
import { strict as assert } from 'node:assert'
import { readFileSync } from 'node:fs'
import { DatabaseSync } from 'node:sqlite'

const source = readFileSync('Worktact/Core/Persistence/Modules/ModuleSchema.swift', 'utf8')
const [install, clear, balances, factors] = [...source.matchAll(/db\.execute\(sql: """([\s\S]*?)"""/g)].map(row => row[1])
assert.ok(install && clear && balances && factors)
const db = new DatabaseSync(':memory:')
function key(n) {
  const bytes = Buffer.alloc(16)
  bytes.writeUInt32BE(n, 12)
  return bytes
}
const [a,b,calendar,receipt,period,foreign,image,entry] = Array.from({length:8}, (_, i) => key(i+1))
db.exec('PRAGMA foreign_keys=ON; CREATE TABLE profile(id BLOB PRIMARY KEY NOT NULL)')
db.prepare('INSERT INTO profile VALUES (?),(?)').run(a,b)
db.exec(install)
db.exec(balances)
db.exec(factors)
db.prepare('INSERT INTO payRemainder VALUES (?,?,?)').run(a,'EUR','15.25')
assert.throws(() => db.prepare('INSERT INTO payRemainder VALUES (?,?,?)').run(a,'EUR','0'), /UNIQUE/)
const decision = db.prepare('INSERT INTO payDecision VALUES(?,?,?,0,?,NULL,NULL,?)')
decision.run(calendar,a,1,'calendar',key(11))
decision.run(receipt,a,2,'receipt',key(12))
decision.run(foreign,b,1,'receipt',key(13))
assert.throws(() => decision.run(key(14),a,1,'receipt',key(15)), /UNIQUE/)
const bucket = db.prepare("INSERT INTO payWindow VALUES(?,?,?,'EUR',1)")
bucket.run(period,a,calendar)
assert.throws(() => bucket.run(key(16),b,calendar), /FOREIGN KEY/)
const post = db.prepare('INSERT INTO payPosting VALUES(?,?,?,?)')
const exact = '10000000000000001.00000045'
post.run(a,receipt,period,exact)
decision.run(key(21),a,3,'factors',key(22))
post.run(a,key(21),period,null)
const factorHead = db.prepare('INSERT INTO payFactorHead VALUES(?,?,?,?,?)')
factorHead.run(a,period,key(23),key(21),1)
assert.throws(() => factorHead.run(a,period,key(23),receipt,0), /UNIQUE/)
assert.throws(() => factorHead.run(b,period,key(24),receipt,1), /FOREIGN KEY/)
assert.throws(() => post.run(b,foreign,period,exact), /FOREIGN KEY/)
assert.equal(db.prepare('SELECT amount FROM payPosting').get().amount, exact)

const photo = db.prepare('INSERT INTO workspacePhoto VALUES(?,?,?,?,?)')
const digest = Buffer.alloc(32)
photo.run(image,b,key(17),1,digest)
assert.throws(() => photo.run(key(18),a,key(18),0,digest), /CHECK/)
assert.throws(() => photo.run(key(19),a,key(19),4194305,digest), /CHECK/)
assert.throws(() => photo.run(key(19),a,key(19),100,key(20)), /CHECK/)
assert.throws(() => photo.run(key(18),a,key(17),1,digest), /UNIQUE/)
const revision = db.prepare("INSERT INTO workspaceRevision VALUES(?,?,?,0,'record',?,?)")
revision.run(entry,a,1,'note',key(20))
const link = db.prepare('INSERT INTO workspacePhotoLink VALUES(?,?,?)')
assert.throws(() => link.run(a,entry,image), /FOREIGN KEY/)
assert.throws(() => link.run(b,entry,image), /FOREIGN KEY/)
const head = db.prepare("INSERT INTO workspaceHead(profile,kind,target,event,occurred,archived) VALUES(?,'record',?,?,?,?)")
assert.throws(() => head.run(b,'note',entry,0,0), /FOREIGN KEY/)
assert.throws(() => head.run(a,'wrong',entry,0,0), /FOREIGN KEY/)
const n = 60000
db.exec('BEGIN')
for (let i = 1; i <= n; ++i) {
  const id = key(100+i), label = String(i).padStart(6,'0')
  revision.run(id,a,i+1,label,key(21))
  head.run(a,label,id,Math.floor(i / 128),i % 7 === 0 ? 1 : 0)
}
db.exec('COMMIT')
for (const order of ['DESC','ASC']) {
  const op = order === 'DESC' ? '<' : '>'
  const query = "SELECT target,occurred FROM workspaceHead WHERE profile=? AND kind='record' AND archived=0 " +
    'AND (occurred,target)' + op + '(?,?) ORDER BY occurred ' + order + ', target ' + order + ' LIMIT 64'
  const plan = db.prepare('EXPLAIN QUERY PLAN ' + query).all(a,10,'')
  assert.ok(plan.some(row => row.detail.includes('workspace_page')))
  assert.ok(!plan.some(row => row.detail.includes('TEMP B-TREE')))
  let cursor = [order === 'DESC' ? n : -1, '']
  const statement = db.prepare(query)
  const seen = new Set()
  for (;;) {
    const rows = statement.all(a,...cursor)
    if (!rows.length) break
    for (const row of rows) {
      assert.notEqual(Number(row.target)%7,0)
      assert.ok(!seen.has(row.target))
      seen.add(row.target)
    }
    const tail = rows.at(-1)
    cursor = [tail.occurred,tail.target]
  }
  assert.equal(seen.size,n-Math.floor(n/7))
}
const count = db.prepare('SELECT COUNT(*) AS n FROM workspaceHead')
db.exec('BEGIN')
db.exec(clear)
assert.equal(count.get().n,0)
db.exec('ROLLBACK')
assert.equal(count.get().n,n)
db.exec(clear)
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM profile').get().n,2)
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM payDecision').get().n,0)
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM payRemainder').get().n,0)
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM payFactorHead').get().n,0)
assert.equal(db.prepare('PRAGMA foreign_key_check').all().length,0)
db.close()
console.log('Module migration, profile boundaries, rollback and bidirectional journal pages OK:',n)
