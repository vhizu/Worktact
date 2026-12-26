// Exercise the production DDL and seed SQL in a separate in-memory SQLite.
import { DatabaseSync } from 'node:sqlite'
import { readFileSync } from 'node:fs'
import { strict as assert } from 'node:assert'

const source = readFileSync('Worktact/Core/Persistence/FoundationDatabase.swift','utf8')
const scripts = [...source.matchAll(/db\.execute\(sql: """([\s\S]+?)"""/g)].map(m => m[1])
const migration = scripts.find(x=>x.includes('CREATE TABLE profile'))
const configuration = scripts.find(x=>x.includes('INSERT INTO configuration'))
assert.ok(migration && configuration)
const db = new DatabaseSync(':memory:')
db.exec('PRAGMA foreign_keys=ON')
db.exec(migration)
const id = Buffer.alloc(16,1)
const save = db.prepare(configuration)
assert.throws(()=>save.run(id,id,'dark','mono',1,0), /FOREIGN KEY/)
db.prepare('INSERT INTO profile VALUES (?,?,?,?,?,?,?,?,?)').run(
  id, 'Synthetic', '', 'briefcase','mono','UTC',null,0,1)
save.run(id,id,'dark','mono',1,1)
assert.throws(()=>db.exec('DELETE FROM profile'), /FOREIGN KEY/)
db.exec('BEGIN')
save.run(null,null,'light','mono',0,2)
db.exec('DELETE FROM profile')
assert.throws(()=>save.run(id,id,'dark','mono',1,3), /FOREIGN KEY/)
db.exec('ROLLBACK')
assert.equal(db.prepare('SELECT theme FROM configuration').get().theme,'dark')
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM profile').get().n,1)
assert.deepEqual(db.prepare('PRAGMA foreign_key_check').all(),[])
assert.equal(db.prepare('PRAGMA quick_check').get().quick_check,'ok')
db.close()
console.log('Synthetic SQLite schema, foreign keys and rollback passed')
