// Checks the Stasis Tab Map extension. Static checks always run. With --live it
// also starts a disposable headless Chrome, loads the real extension and helper
// against a private port name, and lets the Swift test confirm that a page
// holding 300 MB is named on the renderer with that footprint, then unload it,
// show it again and receive a site icon.
// Your everyday Chrome profile and a running Stasis are not touched.
import assert from 'node:assert/strict'
import {spawn, execFileSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {createServer} from 'node:http'
import {tmpdir} from 'node:os'
import path from 'node:path'
import {iconKey, row, show, unload} from '../Chrome/TabMap/map.mjs'

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..')
const manifest = JSON.parse(readFileSync(path.join(root, 'Chrome/TabMap/manifest.json')))
assert.deepEqual(manifest.permissions, ['tabs', 'webNavigation', 'nativeMessaging', 'alarms', 'favicon'])
assert.equal(manifest.incognito, 'not_allowed')
const id = createHash('sha256').update(Buffer.from(manifest.key, 'base64')).digest('hex')
  .slice(0, 32).replace(/./g, n => 'abcdefghijklmnop'[parseInt(n, 16)])
const origin = 'chrome-extension://' + id + '/'
for (const file of ['Sources/StasisTabMap/main.swift', 'Sources/Stasis/TabMapSetup.swift']) {
  assert(readFileSync(path.join(root, file), 'utf8').includes(origin), file + ' names another extension')
}

const tab = {id: 11, windowId: 256, index: 2, incognito: false, active: true, title: 'Inbox',
             favIconUrl: 'https://example.org/private/icon.png?user=hidden',
             url: 'https://user:secret@example.org/path?key=hidden#section', lastAccessed: 1700000000000.5}
const frames = [
  {frameId: 0, processId: 9, url: tab.url, documentLifecycle: 'active'},
  {frameId: 4, processId: 12, url: 'https://ads.test/slot?id=hidden', documentLifecycle: 'active'},
  {frameId: 5, processId: 12, url: 'https://ads.test/other', documentLifecycle: 'active'},
  {frameId: 6, processId: 9, url: 'about:blank', documentLifecycle: 'active'},
  {frameId: 7, processId: 15, url: 'https://next.test/', documentLifecycle: 'prerender'},
  {frameId: 8, processId: -1, url: 'https://gone.test/', documentLifecycle: 'active'}
]
const sample = row(tab, frames)
assert.deepEqual(sample.procs, [{id: 9, kind: 'main', hosts: ['about:']}, {id: 12, kind: 'frame', hosts: ['ads.test']},
                                {id: 15, kind: 'prerender', hosts: ['next.test']}])
assert.equal(sample.host, 'example.org')
assert.equal(sample.window, 256)
// The icon key is a stable hash that does not reveal the icon's address.
assert.match(sample.icon, /^[0-9a-f]{16}$/)
assert.equal(sample.icon, iconKey(tab.favIconUrl))
assert.notEqual(sample.icon, iconKey(tab.favIconUrl + '2'))
assert.equal(row({...tab, favIconUrl: undefined}, null).icon, '')
for (const hidden of ['secret', 'hidden', 'path', 'section']) assert(!JSON.stringify(sample).includes(hidden))
assert.deepEqual(row({...tab, url: 'chrome://settings/passwords', discarded: true}, null).procs, [])
assert.equal(row({...tab, url: 'chrome://settings/passwords'}, null).host, 'chrome:')
assert.equal(row({...tab, status: 'unloaded'}, null).discarded, true)
assert.equal(Array.from(row({...tab, title: '😀'.repeat(300)}, null).title).length, 200)
// Unload passes only whole tab IDs to Chrome and survives a refusal.
const discarded = []
globalThis.chrome = {tabs: {discard: async id => { discarded.push(id); if (id === 7) throw new Error('kept') }}}
assert.deepEqual(await unload([7, 8, '9', -1, 2.5, null, {id: 3}]), [7, 8])
assert.deepEqual(discarded, [7, 8])
assert.deepEqual(await unload('8'), [])
assert.deepEqual(await unload(undefined), [])
// Show activates one tab and focuses its window. Anything but a whole tab ID is ignored.
const shown = []
globalThis.chrome = {
  tabs: {update: async (id, change) => { if (id === 5) throw new Error('gone'); shown.push([id, change]); return {windowId: 40} }},
  windows: {update: async (id, change) => { shown.push([id, change]) }}
}
assert.equal(await show(12), true)
assert.deepEqual(shown, [[12, {active: true}], [40, {focused: true}]])
for (const bad of [5, '12', -1, 1.5, null, undefined, [12]]) assert.equal(await show(bad), false)
assert.equal(shown.length, 2)
delete globalThis.chrome
console.log('Tab Map identity, privacy filters, unload and show requests verified')
if (!process.argv.includes('--live')) process.exit(0)

const chromePath = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
execFileSync('swift', ['build', '--product', 'StasisTabMap'], {cwd: root, stdio: 'inherit'})
const helper = path.join(execFileSync('swift', ['build', '--show-bin-path'], {cwd: root}).toString().trim(), 'StasisTabMap')
const work = mkdtempSync(path.join(tmpdir(), 'stasis-tabmap-'))
const profile = path.join(work, 'profile')
mkdirSync(path.join(profile, 'NativeMessagingHosts'), {recursive: true})
writeFileSync(path.join(profile, 'NativeMessagingHosts', 'local.stasis.tabmap.json'), JSON.stringify({
  name: 'local.stasis.tabmap', description: 'Stasis Tab Map check', type: 'stdio', path: helper, allowed_origins: [origin]}))

const pages = {
  light: '<title>light</title><link rel=icon href="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==">light',
  asleep: '<title>asleep</title>asleep',
  heavy: `<title>heavy</title>heavy<script>window.keep=[];for(let i=0;i<300;i++){const a=new Uint8Array(1<<20);
    for(let j=0;j<a.length;j+=4096)a[j]=1;window.keep.push(a)}</script>`,
  framed: `<title>framed</title>framed<iframe id=f></iframe><script>
    document.getElementById('f').src='http://127.0.0.1:'+location.port+'/light'</script>`
}
const server = createServer((request, response) => {
  const page = pages[request.url.slice(1)]
  response.statusCode = page ? 200 : 404
  response.setHeader('content-type', 'text/html')
  response.end('<!doctype html>' + (page || ''))
})
await new Promise(done => server.listen(0, '127.0.0.1', done))
const port = server.address().port
const sleep = ms => new Promise(done => setTimeout(done, ms))
const env = {...process.env, STASIS_TABMAP_PORT: 'local.stasis.tabmap.check.' + process.pid,
             STASIS_TABMAP_READY: path.join(work, 'ready')}
let chrome
const test = spawn('swift', ['test', '--filter', 'disposableChromeNamesItsRenderers'], {cwd: root, env, stdio: 'inherit'})
const finished = new Promise(done => test.on('exit', done))
let status = 1
try {
  for (let i = 0; i < 1200 && !existsSync(env.STASIS_TABMAP_READY) && test.exitCode === null; i++) await sleep(250)
  assert(existsSync(env.STASIS_TABMAP_READY), 'The Swift listener did not start')
  chrome = spawn(chromePath, ['--headless=new', '--remote-debugging-pipe', '--enable-unsafe-extension-debugging',
    '--no-first-run', '--no-default-browser-check', '--disable-sync', '--disable-background-networking',
    '--user-data-dir=' + profile, 'about:blank'], {env, stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe']})
  let next = 0, buffer = Buffer.alloc(0)
  const pending = new Map()
  chrome.stdio[4].on('data', data => {
    buffer = Buffer.concat([buffer, data])
    for (let end; (end = buffer.indexOf(0)) >= 0; buffer = buffer.subarray(end + 1)) {
      const message = JSON.parse(buffer.subarray(0, end))
      const waiting = pending.get(message.id)
      if (!waiting) continue
      pending.delete(message.id)
      message.error ? waiting[1](new Error(JSON.stringify(message.error))) : waiting[0](message.result)
    }
  })
  const send = (method, params = {}, sessionId) => new Promise((resolve, reject) => {
    pending.set(++next, [resolve, reject])
    chrome.stdio[3].write(JSON.stringify({id: next, method, params, sessionId}) + '\0')
  })
  for (const [host, page] of [['127.0.0.1', 'light'], ['localhost', 'heavy'], ['localhost', 'framed'], ['localhost', 'asleep']]) {
    await send('Target.createTarget', {url: `http://${host}:${port}/${page}`})
  }
  await sleep(1500)
  const loaded = await send('Extensions.loadUnpacked', {path: path.join(root, 'Chrome/TabMap')})
  assert.equal(loaded.id, id)
  let worker
  for (let i = 0; i < 40 && !worker; i++) {
    await sleep(250)
    worker = (await send('Target.getTargets')).targetInfos.find(t => t.type === 'service_worker' && t.url.startsWith(origin))
  }
  assert(worker, 'The extension worker did not start')
  const {sessionId} = await send('Target.attachToTarget', {targetId: worker.targetId, flatten: true})
  await send('Runtime.evaluate', {awaitPromise: true, expression:
    `chrome.tabs.query({title: 'asleep'}).then(tabs => Promise.all(tabs.map(t => chrome.tabs.discard(t.id))))`}, sessionId)
  status = await finished
} finally {
  if (test.exitCode === null) test.kill('SIGTERM')
  if (chrome) chrome.kill('SIGTERM')
  server.close()
  await sleep(1500)
  rmSync(work, {recursive: true, force: true})
}
console.log(status === 0 ? 'Tab Map named live Chrome renderers' : 'Tab Map live check failed')
process.exit(status === 0 ? 0 : 1)
