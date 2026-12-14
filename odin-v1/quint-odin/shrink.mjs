import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs'
import { spawnSync } from 'node:child_process'

// Stop at the first divergence. Prefixes preserve the model's transitions.
const trace = JSON.parse(readFileSync(process.argv[2], 'utf8'))
if (!Array.isArray(trace.states) || !trace.states.length) throw Error('Missing states')
const dir = mkdtempSync('.raven/shrink.')
const file = dir + '/case.json'
const prefix = n => JSON.stringify({...trace, states: trace.states.slice(0, n)})
function fails(n) {
  writeFileSync(file, prefix(n))
  const result = spawnSync('.raven/replay', [file], { encoding: 'utf8' })
  if (result.status === 0) return false
  if (result.status !== 1 || !result.stderr.includes(file + ' step ')) {
    throw Error(result.stderr || 'Runner failed without a step diagnostic')
  }
  return true
}
try {
  let lo = 1, hi = trace.states.length
  if (!fails(hi)) throw Error('Trace passes replay')
  while (lo < hi) {
    const mid = Math.floor((lo + hi) / 2)
    if (fails(mid)) hi = mid
    else lo = mid + 1
  }
  writeFileSync(process.argv[3], prefix(hi), {flag: 'wx'})
  console.log('First failing step', hi - 1)
} finally {
  rmSync(dir, {recursive: true})
}
