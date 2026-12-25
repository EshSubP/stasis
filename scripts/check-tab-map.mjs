// Checks the Stasis Tab Map extension. Static checks always run. With --live it
// also starts a disposable headless Chrome, loads the real extension and helper
// against a private port name, and lets the Swift test confirm that a page
// holding 300 MB is named on the renderer with that footprint, then unload it,
// show it again and receive a site icon, and rest a window and wake it again.
// Your everyday Chrome profile and a running Stasis are not touched.
import assert from 'node:assert/strict'
import {spawn, execFileSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {createServer} from 'node:http'
import {tmpdir} from 'node:os'
import path from 'node:path'
import {close, describe, front, iconKey, open, renew, profile as profileName, report, roused, row, show, sleep as rest, standsFor, unload, wake} from '../Chrome/TabMap/map.mjs'

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..')
const manifest = JSON.parse(readFileSync(path.join(root, 'Chrome/TabMap/manifest.json')))
assert.deepEqual(manifest.permissions, ['tabs', 'tabGroups', 'webNavigation', 'nativeMessaging', 'alarms', 'favicon', 'storage'])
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
// A profile names itself once and keeps the name. Reports carry it, and still no address.
const kept = {}
const private_ = {id: 30, windowId: 256, index: 0, incognito: true, title: 'Private', url: 'https://private.test/secret'}
const second = {...tab, id: 12, index: 0, active: false, pinned: true, title: 'Docs', url: 'https://docs.test/page?token=hidden'}
const made = [], changed = [], removed = [], unloaded = [], sized = [], closed = [], grouped = []
let spare = [], bands = []
let reloads = 0
let open_ = [tab, second, private_]
globalThis.chrome = {
  storage: {local: {get: async () => ({...kept}), set: async values => { Object.assign(kept, values) }}},
  runtime: {getURL: path => 'chrome-extension://x' + path, getManifest: () => manifest, reload: () => { reloads++ }},
  webNavigation: {getAllFrames: async () => []},
  tabs: {
    query: async filter => open_.filter(t => filter.windowId === undefined || t.windowId === filter.windowId),
    get: async id => ({id, active: false, status: 'complete', url: made.find(m => m.id === id)?.url}),
    create: async ask => {
      if (ask.url.startsWith('chrome://refused')) throw new Error('refused')
      const id = 100 + made.length
      made.push({...ask, id})
      return {id}
    },
    update: async (id, change) => { changed.push([id, change]); return {windowId: 500} },
    group: async ask => { grouped.push(['group', ask]); return ask.groupId ?? 900 + grouped.filter(g => g[0] === 'group' && g[1].groupId === undefined).length - 1 },
    discard: async id => { unloaded.push(id) },
    remove: async id => { removed.push(id) }
  },
  tabGroups: {
    query: async filter => bands.filter(g => g.windowId === filter.windowId),
    update: async (id, change) => { grouped.push(['update', id, change]) }
  },
  windows: {
    create: async ask => { made.push(ask); return {id: 500, tabs: [{id: 99}]} },
    get: async id => {
      if (id === 9) throw new Error('gone')
      return {id, state: id === 300 ? 'minimized' : 'maximized', incognito: id === 301, left: 10, top: 20, width: 900, height: 700}
    },
    getAll: async () => spare,
    remove: async id => { closed.push(id) },
    update: async (id, change) => { sized.push([id, change]) }
  }
}
globalThis.fetch = async () => ({ok: false})
const name = await profileName()
assert.match(name, /^[0-9a-f-]{36}$/)
assert.equal(kept.profile, name)
const swept = await report('s')
assert.equal(swept.version, 6)
assert.equal(swept.build, manifest.version)
assert.equal(swept.profile, name)
assert.deepEqual(swept.tabs.map(t => t.id), [11, 12])
assert.deepEqual(swept.resting, [])
for (const hidden of ['secret', 'hidden', 'path', 'section', 'token']) assert(!JSON.stringify(swept).includes(hidden))
// Describing one window is the only place addresses leave: in tab order, and never for a private tab.
assert.deepEqual(await close(256), false)
assert.deepEqual(await describe(256), {window: 256, place: {left: 10, top: 20, width: 900, height: 700, state: 'maximized'}, tabs: [
  {url: second.url, title: 'Docs', pinned: true, active: false}, {url: tab.url, title: 'Inbox', pinned: false, active: true}]})
for (const bad of [999, '256', -1, 2.5, null, undefined]) assert.equal(await describe(bad), null)
// A window closes only after it has been described, so Stasis has always been told what it held, and once for
// each time. Nothing else closes: not a window that was never described, and not anything that is not a window ID.
for (const bad of [300, 301, 9, 999, '256', -1, 2.5, null, undefined, {window: 256}]) assert.equal(await close(bad), false)
assert.deepEqual(closed, [])
assert.equal(await close(256), true)
assert.equal(await close(256), false)
assert.deepEqual(closed, [256])
// A window's tab groups are described with it: each one that holds a tab, with its title, colour and whether it
// is folded, and each tab says which it is in. A window without groups says nothing about them.
bands = [{id: 41, windowId: 256, title: 'Work', color: 'blue', collapsed: true}, {id: 42, windowId: 256, title: 'Empty', color: 'blue'},
         {id: 43, windowId: 999, title: 'Elsewhere', color: 'red'}]
open_ = [{...tab, groupId: 41}, {...second, groupId: -1}, private_]
const banded = await describe(256)
assert.deepEqual(banded.groups, [{id: 41, title: 'Work', color: 'blue', collapsed: true}])
assert.deepEqual(banded.tabs.map(t => [t.title, t.group]), [['Docs', undefined], ['Inbox', 41]])
assert(!('group' in banded.tabs[0]))
bands = []
open_ = [tab, second, private_]
assert(!('groups' in await describe(256)))

// Told that its folder holds another build, the extension loads itself again: once for each build, and never
// for the build it already runs or for anything that is not a version.
for (const bad of [manifest.version, undefined, null, 7, '', 'x', '1.0"', '9'.repeat(30)]) assert.equal(await renew(bad), false)
assert.equal(reloads, 0)
assert.equal(await renew('99.1'), true)
assert.equal(await renew('99.1'), false)
assert.equal(await renew('99.2'), true)
assert.deepEqual([reloads, kept.renewed], [2, '99.2'])

// Front brings one window forward and changes no tab. A minimised one comes out first. Private windows are left alone.
assert.equal(await front(256), true)
assert.equal(await front(300), true)
for (const bad of [9, 301, '256', -1, 1.5, null, undefined]) assert.equal(await front(bad), false)
assert.deepEqual(sized, [[256, {focused: true}], [300, {state: 'normal'}], [300, {focused: true}]])
assert.equal(changed.length + made.length + unloaded.length, 0)
sized.length = 0

// Sleep closes nothing. It puts a mark in front, unloads every tab of the user's and minimises the window.
const shadow = '0A1B2C3D-0000-4000-8000-00000000ABCD'
for (const bad of [null, {window: 256}, {window: '256', id: shadow}, {window: 256, id: 'x'}, {window: 999, id: shadow}]) {
  assert.equal(await rest(bad), false)
}
assert.equal(made.length + unloaded.length + sized.length + removed.length, 0)
assert.equal(await rest({window: 256, id: shadow}), true)
assert.equal(made.length, 1)
const mark = {id: made[0].id, windowId: 256, index: 3, incognito: false, active: true, url: made[0].url, title: 'Resting'}
assert.deepEqual({windowId: made[0].windowId, active: made[0].active}, {windowId: 256, active: true})
assert.deepEqual(standsFor(mark.url), {window: shadow, front: 2, state: 'maximized'})
// The mark is a page of its own: it asks nothing of the extension, so a reload of the extension cannot close it.
assert(mark.url.startsWith('data:text/html') && !mark.url.includes('chrome-extension'))
// What it says about the window is the title of the tab that was showing, and no address.
const said = mark.url.slice(mark.url.indexOf('#'))
assert.equal(new URLSearchParams(said.slice(1)).get('title'), 'Inbox')
for (const hidden of ['secret', 'hidden', 'path', 'section', 'token', 'example.org']) assert(!said.includes(hidden))
assert.deepEqual(unloaded, [11, 12])
assert.deepEqual(sized, [[256, {state: 'minimized'}]])
assert.deepEqual(removed, [])
// While it rests, reports name it, leave the mark out of its tabs, and unload anything Chrome loaded there again.
open_ = [{...tab, active: false, discarded: true}, {...second, discarded: true}, private_, mark]
assert.equal(await rest({window: 256, id: shadow}), false)
const during = await report('s')
assert.deepEqual(during.resting, [{id: shadow, window: 256}])
assert.deepEqual(during.tabs.map(t => [t.id, t.discarded]), [[11, true], [12, true]])
assert.deepEqual(unloaded, [11, 12])
open_ = [{...tab, active: false}, {...second, discarded: true}, private_, mark]
await report('s')
assert.deepEqual(unloaded, [11, 12, 11])
assert.deepEqual((await describe(256)).tabs.map(t => t.title), ['Docs', 'Inbox'])
// Wake brings the same window back the size it was, shows the tab that was in front, and takes the mark away.
assert.equal(await wake('someone-else'), null)
assert.equal(await wake(shadow), shadow)
assert.deepEqual(sized[1], [256, {state: 'maximized', focused: true}])
assert.deepEqual(changed, [[11, {active: true}]])
assert.deepEqual(removed, [mark.id])
// Opening one of its tabs by hand wakes it too. A window that is not resting is left alone, and so is one whose
// mark is still showing: Chrome puts another tab in front for a moment when it restores a window at startup.
await roused(11, 256)
assert.deepEqual(removed, [mark.id])
open_ = [tab, {...second, discarded: true}, private_, {...mark, active: false}]
await roused(11, 256)
assert.deepEqual(removed, [mark.id, mark.id])
await roused(mark.id, 256)
open_ = [tab, second, private_]
await roused(11, 256)
assert.equal(removed.length, 2)

// Open builds a window again: the page that was showing loads, and each other page waits, unloaded, as a tab that
// stands for it. Order and pins are kept, and anything that is not a page address or that Chrome refuses is skipped.
made.length = 0; changed.length = 0; unloaded.length = 0
const again = await open({id: 'W', active: 2, tabs: [
  {url: 'https://a.test/', title: 'A', pinned: true}, {url: 'javascript:alert(1)'}, {url: 'https://b.test/x?y=1', title: 'B'},
  {url: 'chrome://refused/'}, {url: 42}, null, {url: 'file:///tmp/a.html'}, {url: 'https://c.test/c#d', title: 'C & c'}]})
assert.deepEqual(again, {id: 'W', count: 4})
assert.deepEqual(made[0], {url: 'https://b.test/x?y=1', focused: true})
assert.deepEqual(made.slice(1).map(m => [m.windowId, m.index, m.pinned, m.active]),
  [[500, 0, true, false], [500, 2, false, false], [500, 3, false, false]])
assert.deepEqual(made.slice(1).map(m => standsFor(m.url)),
  [{page: 'https://a.test/', title: 'A'}, null, {page: 'https://c.test/c#d', title: 'C & c'}])
assert.equal(made[2].url, 'file:///tmp/a.html')
assert.deepEqual(unloaded.sort(), [made[1].id, made[3].id].sort())
assert.deepEqual(changed, [])
// A tab that stands for a page is reported as that page, unloaded, with its host and title and no address.
const waiting = row({...tab, id: 70, url: made[3].url, title: 'whatever', favIconUrl: undefined, active: false}, null)
assert.deepEqual([waiting.host, waiting.title, waiting.discarded, waiting.procs], ['c.test', 'C & c', true, []])
assert.equal(standsFor('https://evil.test/#page=https://x.test/'), null)
assert.equal(standsFor('data:text/html,<p>#window=' + shadow), null)
for (const bad of [null, undefined, 'W', {id: 5, tabs: []}, {id: 'W'}, {id: 'x'.repeat(65), tabs: []}]) assert.equal(await open(bad), null)
assert.deepEqual(await open({id: 'E', tabs: []}), {id: 'E', count: 0})
assert.equal(made.length, 4)
// A window is always built when asked, whatever is open already: one that holds the same addresses, one that
// rests under a mark, or a larger one with some of the same pages. Nothing that is open is touched.
const standing = made[1].url
const lost = {id: 'H', active: 0, tabs: [{url: 'https://a.test/', title: 'A'}, {url: 'https://b.test/x?y=1', title: 'B'},
  {url: 'https://c.test/c#d', title: 'C'}, {url: 'chrome://newtab/'}]}
const here = [{...tab, id: 81, windowId: 700, index: 0, url: standing}, {...tab, id: 82, windowId: 700, index: 1, url: 'https://b.test/x?y=1'},
  {...tab, id: 83, windowId: 700, index: 2, url: 'https://c.test/c#d'}]
for (const open__ of [here, [...here, {...mark, id: 90, windowId: 700, index: 3}],
  [...here, ...[0, 1, 2, 3, 4].map(i => ({...tab, id: 95 + i, windowId: 700, index: 3 + i, url: 'https://other.test/' + i}))]]) {
  made.length = 0; changed.length = 0; removed.length = 0; sized.length = 0
  open_ = open__
  assert.deepEqual(await open(lost), {id: 'H', count: 4})
  assert.equal(made.length, 4)
  assert.deepEqual([removed, sized], [[], []])
}
// It is built where it sat. One that filled the screen is made and then filled, and a place that is not whole
// numbers is ignored.
const one = [{url: 'https://a.test/'}]
open_ = []; made.length = 0; sized.length = 0
assert.deepEqual(await open({id: 'P', tabs: one, place: {left: 5, top: 6, width: 700, height: 500, state: 'normal'}}), {id: 'P', count: 1})
assert.deepEqual([made, sized], [[{url: 'https://a.test/', focused: true, left: 5, top: 6, width: 700, height: 500}], []])
made.length = 0
await open({id: 'P', tabs: one, place: {left: 5, top: 6, width: 700, height: 500, state: 'fullscreen'}})
assert.deepEqual([made, sized], [[{url: 'https://a.test/', focused: true}], [[500, {state: 'fullscreen'}]]])
made.length = 0; sized.length = 0
await open({id: 'P', tabs: one, place: {left: 'x', top: 6, width: 700, height: 500}})
assert.deepEqual([made, sized], [[{url: 'https://a.test/', focused: true}], []])
// Tab groups are made again with their title and colour, each tab joining its group as it is made, and a group
// that was folded is folded last. A pinned tab stays out of a group, and so does a tab that names no known one.
made.length = 0; grouped.length = 0
assert.deepEqual(await open({id: 'G', active: 1, groups: [{id: 7, title: 'Work', color: 'blue', collapsed: true}, {id: 8, title: 'x', color: 'mauve'}, null, {id: 'bad'}],
  tabs: [{url: 'https://a.test/', group: 7}, {url: 'https://b.test/', group: 7}, {url: 'https://c.test/', group: 8},
         {url: 'https://d.test/', group: 7, pinned: true}, {url: 'https://e.test/', group: 99}]}), {id: 'G', count: 5})
assert.deepEqual(grouped, [['group', {tabIds: [99], createProperties: {windowId: 500}}], ['update', 900, {title: 'Work', color: 'blue'}],
  ['group', {tabIds: [101], groupId: 900}], ['group', {tabIds: [102], createProperties: {windowId: 500}}], ['update', 901, {title: 'x', color: 'grey'}],
  ['update', 900, {collapsed: true}]])
// A window that holds nothing but a new tab is used as it is, so waking into a profile that had no window
// leaves no empty one behind. A private one is not.
spare = [{id: 801, incognito: true, tabs: [{id: 78, url: 'chrome://newtab/'}]}, {id: 802, incognito: false, tabs: [{id: 79, url: 'https://kept.test/'}]},
         {id: 800, incognito: false, tabs: [{id: 77, url: '', pendingUrl: 'chrome://newtab/'}]}]
made.length = 0; changed.length = 0; sized.length = 0
assert.deepEqual(await open({id: 'N', active: 1, tabs: [{url: 'https://a.test/', title: 'A'}, {url: 'https://b.test/'}]}), {id: 'N', count: 2})
assert.deepEqual(changed, [[77, {url: 'https://b.test/'}]])
assert.deepEqual([made.map(m => [m.windowId, m.index]), sized], [[[800, 0]], [[800, {focused: true}]]])
spare = []
delete globalThis.chrome
delete globalThis.fetch
console.log('Tab Map identity, privacy filters, and unload, show, rest and wake requests verified')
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
  const page = pages[request.url.slice(1).split('?')[0]]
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
  // Developer mode is on in any profile where the extension was loaded unpacked. Without it Chrome
  // turns the extension off when it loads itself again.
  const settings = await send('Target.createTarget', {url: 'chrome://extensions'})
  const page = await send('Target.attachToTarget', {targetId: settings.targetId, flatten: true})
  await sleep(1500)
  const mode = await send('Runtime.evaluate', {awaitPromise: true, returnByValue: true, expression:
    `chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode: true})
       .then(() => chrome.developerPrivate.getProfileConfiguration()).then(c => c.inDeveloperMode)`}, page.sessionId)
  assert.equal(mode.result.value, true)
  await send('Target.closeTarget', {targetId: settings.targetId})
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
