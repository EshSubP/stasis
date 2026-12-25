// Reports carry only titles and hostnames. Paths, queries and page contents
// never travel in one. Other schemes are reduced to their name, e.g. "chrome:".
// Full addresses leave in one case only: `describe`, for a window the user chose to rest.
function site(address) {
  let url
  try { url = new URL(address) } catch { return '' }
  return ['http:', 'https:'].includes(url.protocol) ? url.hostname : url.protocol
}

const rank = {main: 0, frame: 1, prerender: 2}

// A tab can stand for something that is not loaded: the mark of a resting window, which is not one of
// the user's tabs, or a page that has not loaded yet. Either is a whole small page in a data: address, so
// it needs nothing from this extension and outlives a reload of it. What it stands for follows the '#'.
//   #page=<address>&title=<title>   loads the address when the tab is first shown
//   #window=<shadow>&front=<index>&state=<state>   the mark. It does nothing itself.
const moon = 'data:image/svg+xml,' + encodeURIComponent(
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><path fill="#8a8f98" d="M6 1a7 7 0 1 0 9 9A6 6 0 0 1 6 1z"/></svg>')
const stand = 'data:text/html;charset=utf-8,' + encodeURIComponent(`<!doctype html><meta charset="utf-8">
<meta name="color-scheme" content="light dark"><title>Resting</title><link rel="icon" href="${moon}">
<style>body{font:14px -apple-system,system-ui,sans-serif;display:grid;place-content:center;justify-items:center;gap:6px;
height:100vh;margin:0;color:CanvasText;background:Canvas}#moon{font-size:34px;opacity:.55}
#name{font-size:17px;font-weight:600;max-width:70vw;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}#note{opacity:.6}</style>
<div id="moon">☾</div><div id="name"></div><div id="note"></div><script>
const p=new URLSearchParams(location.hash.slice(1)),page=p.get('page'),title=p.get('title')||'';
const put=(id,text)=>{document.getElementById(id).textContent=text};
if(page){let host='';try{host=new URL(page).hostname}catch{}
document.title=title||host||'Not loaded yet';put('name',title||host);put('note','Loads when you open this tab.');
const load=()=>{if(document.visibilityState==='visible'&&/^https?:/i.test(page))location.replace(page)};
document.addEventListener('visibilitychange',load);load()}
else if(p.has('window')){document.title=title?'Resting · '+title:'Resting';put('name','This window is resting');
put('note','Wake it from the Stasis shelf, or open any of its tabs. This tab then closes.')}
</script>`) + '#'

export function standsFor(address) {
  if (typeof address !== 'string' || !address.startsWith(stand)) return null
  const params = new URLSearchParams(address.slice(stand.length))
  if (params.has('window')) return {window: params.get('window'), front: Number(params.get('front')) || 0, state: params.get('state') || 'normal'}
  if (params.has('page')) return {page: params.get('page'), title: params.get('title') || ''}
  return null
}

function asleep(values) {
  return stand + new URLSearchParams(values)
}

// Tabs showing the same icon share one key. The key is a hash, so the icon's
// address stays in Chrome.
const keys = new Map()
export function iconKey(address) {
  if (typeof address !== 'string' || !address) return ''
  let key = keys.get(address)
  if (key) return key
  let a = 0xdeadbeef, b = 0x41c6ce57
  for (let i = 0; i < address.length; i++) {
    const c = address.charCodeAt(i)
    a = Math.imul(a ^ c, 2654435761)
    b = Math.imul(b ^ c, 1597334677)
  }
  a = Math.imul(a ^ (a >>> 16), 2246822507) ^ Math.imul(b ^ (b >>> 13), 3266489909)
  b = Math.imul(b ^ (b >>> 16), 2246822507) ^ Math.imul(a ^ (a >>> 13), 3266489909)
  key = (b >>> 0).toString(16).padStart(8, '0') + (a >>> 0).toString(16).padStart(8, '0')
  if (keys.size > 5000) keys.clear()
  keys.set(address, key)
  return key
}

// processId is Chrome's renderer ID, the same number each renderer receives
// as --renderer-client-id. A tab lists every renderer that serves its frames.
export function row(tab, frames) {
  // A page that has not loaded yet is listed as the tab it will be, unloaded.
  const waiting = standsFor(tab.url)
  if (waiting && waiting.page !== undefined) {
    tab = {...tab, url: waiting.page, title: waiting.title, favIconUrl: undefined, discarded: true}
    frames = null
  }
  const procs = new Map()
  for (const frame of frames || []) {
    if (!Number.isInteger(frame.processId) || frame.processId < 0) continue
    const kind = frame.frameId === 0 ? 'main' : frame.documentLifecycle === 'prerender' ? 'prerender' : 'frame'
    const proc = procs.get(frame.processId) || {id: frame.processId, kind, hosts: []}
    if (rank[kind] < rank[proc.kind]) proc.kind = kind
    const host = site(frame.url)
    if (kind !== 'main' && host && !proc.hosts.includes(host) && proc.hosts.length < 8) proc.hosts.push(host)
    procs.set(frame.processId, proc)
  }
  return {
    id: tab.id, window: tab.windowId, index: tab.index,
    title: Array.from(tab.title || '').slice(0, 200).join(''), host: site(tab.url || ''),
    active: tab.active === true, pinned: tab.pinned === true, audible: tab.audible === true,
    discarded: tab.discarded === true || tab.status === 'unloaded', frozen: tab.frozen === true,
    lastAccessed: Math.trunc(tab.lastAccessed || 0), icon: iconKey(tab.favIconUrl), procs: [...procs.values()]
  }
}

// A 32 pixel PNG from Chrome's own icon store for that page. Nothing is fetched from the site.
async function picture(page) {
  try {
    const response = await fetch(chrome.runtime.getURL('/_favicon/?pageUrl=' + encodeURIComponent(page) + '&size=32'))
    if (!response.ok) return ''
    const bytes = new Uint8Array(await response.arrayBuffer())
    if (bytes.length < 8 || bytes.length > 24000) return ''
    let text = ''
    for (const byte of bytes) text += String.fromCharCode(byte)
    return btoa(text)
  } catch { return '' }
}

// `sent` holds the icon keys already delivered on this connection, so each
// picture travels once. A sweep adds at most 60 new ones.
export async function report(session, sent = new Set()) {
  const all = (await chrome.tabs.query({})).filter(t => t.incognito === false && Number.isInteger(t.id) && t.id >= 0)
  // The mark of a resting window is not a tab of the user's. It says which windows are resting.
  const marks = all.filter(t => standsFor(t.url || t.pendingUrl)?.window !== undefined)
  const resting = marks.map(t => ({id: standsFor(t.url || t.pendingUrl).window, window: t.windowId}))
  // A resting window stays unloaded while its mark is showing, even after Chrome restores it at startup.
  await Promise.all(marks.filter(m => m.active).flatMap(m => all
    .filter(t => t.windowId === m.windowId && t.id !== m.id && !t.discarded && t.status !== 'unloaded')
    .map(t => chrome.tabs.discard(t.id).catch(() => undefined))))
  const tabs = all.filter(t => !marks.includes(t))
  const frames = await Promise.all(tabs.map(t =>
    t.discarded || standsFor(t.url) ? null : chrome.webNavigation.getAllFrames({tabId: t.id}).catch(() => null)))
  const rows = tabs.map((t, i) => row(t, frames[i]))
  const wanted = new Map()
  rows.forEach((r, i) => {
    if (r.icon && tabs[i].url && !sent.has(r.icon) && wanted.size < 60) wanted.set(r.icon, tabs[i].url)
  })
  const icons = {}
  await Promise.all([...wanted].map(async ([key, page]) => {
    sent.add(key)
    const image = await picture(page)
    if (image) icons[key] = image
  }))
  return {session, version: 6, build: chrome.runtime.getManifest().version, profile: await profile(), tabs: rows, icons, resting}
}

// One name per profile, made once and kept in the extension's own storage. A window
// that rested is opened again by the profile it came from, even after Chrome restarts.
let named
export async function profile() {
  if (named) return named
  const kept = (await chrome.storage.local.get('profile').catch(() => ({}))).profile
  if (typeof kept === 'string' && /^[0-9a-f-]{36}$/.test(kept)) return named = kept
  const made = crypto.randomUUID()
  await chrome.storage.local.set({profile: made}).catch(() => undefined)
  return named = made
}

// Stasis can ask for a few things, all on tabs and windows the user picked there. Unloading
// keeps the tab in its window and lets Chrome end its renderer. The page loads again when the tab is opened.
// Chrome decides: it keeps the tab showing in a window, and IDs from another
// profile fail here without effect.
export async function unload(ids) {
  const wanted = Array.isArray(ids) ? ids.filter(id => Number.isInteger(id) && id >= 0).slice(0, 500) : []
  await Promise.all(wanted.map(id => chrome.tabs.discard(id).catch(() => undefined)))
  return wanted
}

// Brings one tab to the front of its window, and that window forward.
export async function show(id) {
  if (!Number.isInteger(id) || id < 0) return false
  const tab = await chrome.tabs.update(id, {active: true}).catch(() => undefined)
  if (!tab) return false
  await chrome.windows.update(tab.windowId, {focused: true}).catch(() => undefined)
  return true
}

// Stasis says which build of this extension is in the folder Chrome loads it from. When that is not the
// one running, the extension loads itself again from that folder, so a new version needs no visit to
// chrome://extensions. It tries once for each build: if the folder turns out to hold something else, it stops.
export async function renew(build) {
  if (typeof build !== 'string' || !/^[0-9][0-9.]{0,19}$/.test(build) || build === chrome.runtime.getManifest().version) return false
  const tried = (await chrome.storage.local.get('renewed').catch(() => ({}))).renewed
  if (tried === build) return false
  await chrome.storage.local.set({renewed: build})
  chrome.runtime.reload()
  return true
}

// Brings one window forward as it is, whichever tab is showing in it. A minimised one comes back out.
export async function front(id) {
  if (!Number.isInteger(id) || id < 0) return false
  const window = await chrome.windows.get(id).catch(() => undefined)
  if (!window || window.incognito) return false
  if (window.state === 'minimized') await chrome.windows.update(id, {state: 'normal'}).catch(() => undefined)
  return chrome.windows.update(id, {focused: true}).then(() => true, () => false)
}

// The windows described on this connection. Only one of these can be closed, so nothing closes
// before Stasis has been told what it held.
const described = new Set()

// Where a window sits on screen and how it is shown, so it can be built again in the same place.
function place(window) {
  const whole = ['left', 'top', 'width', 'height'].every(side => Number.isInteger(window?.[side]))
  if (!whole) return undefined
  return {left: window.left, top: window.top, width: window.width, height: window.height,
          state: ['maximized', 'fullscreen'].includes(window.state) ? window.state : 'normal'}
}

// Resting a window: Stasis first asks what is in it and keeps that, as a way back if the
// window is ever lost. This is the one place a tab's full address leaves the extension,
// and only for the window the user chose. Private windows are never described.
export async function describe(id) {
  if (!Number.isInteger(id) || id < 0) return null
  const tabs = (await chrome.tabs.query({windowId: id}).catch(() => []))
    .filter(t => t.incognito === false && standsFor(t.url)?.window === undefined).sort((a, b) => a.index - b.index).slice(0, 500)
  if (!tabs.length) return null
  described.add(id)
  const groups = (await banded(id)).filter(g => tabs.some(t => t.groupId === g.id))
  const held = {window: id, place: place(await chrome.windows.get(id).catch(() => undefined)), tabs: tabs.map(t => {
    const waiting = standsFor(t.url)
    const tab = {url: String(waiting?.page ?? t.pendingUrl ?? t.url ?? '').slice(0, 4000),
                 title: Array.from(waiting?.title ?? t.title ?? '').slice(0, 200).join(''),
                 pinned: t.pinned === true, active: t.active === true}
    if (groups.some(g => g.id === t.groupId)) tab.group = t.groupId
    return tab
  })}
  if (groups.length) held.groups = groups
  return held
}

// The tab groups of a window: Chrome's ID for each, which its tabs name, and its title, colour and whether it is
// folded. Empty when the window has none, or in a Chrome that does not tell an extension about groups.
const colours = ['grey', 'blue', 'red', 'yellow', 'green', 'pink', 'purple', 'cyan', 'orange']
async function banded(window) {
  let found = []
  try { found = await chrome.tabGroups.query({windowId: window}) } catch { /* Left empty. */ }
  return found.filter(g => Number.isInteger(g.id) && g.id >= 0).slice(0, 200).map(g => ({
    id: g.id, title: Array.from(g.title || '').slice(0, 200).join(''),
    color: colours.includes(g.color) ? g.color : 'grey', collapsed: g.collapsed === true}))
}

// Closes a window that is going to rest, once Stasis has written down what it held. Chrome can ask whether
// to leave a page with unsaved changes. That answer is the user's, so this does not wait for it: Stasis
// sees in the reports that follow whether the window went. A private window is never closed.
export async function close(id) {
  if (!Number.isInteger(id) || id < 0 || !described.has(id)) return false
  const window = await chrome.windows.get(id).catch(() => undefined)
  if (!window || window.incognito) return false
  described.delete(id)
  await Promise.race([chrome.windows.remove(id).catch(() => undefined), new Promise(done => setTimeout(done, 1500))])
  return true
}

// Puts a window to sleep where it is. A mark tab comes to the front, so every tab of the
// user's can be unloaded, and the window is minimised. Nothing is closed: each tab keeps
// its place, its history, its pin and its group, and loads again when it is opened.
export async function sleep(ask) {
  if (!ask || !Number.isInteger(ask.window) || ask.window < 0 || typeof ask.id !== 'string'
      || !/^[0-9A-Fa-f-]{36}$/.test(ask.id)) return false
  const tabs = (await chrome.tabs.query({windowId: ask.window}).catch(() => [])).filter(t => t.incognito === false)
  if (!tabs.length || tabs.some(t => standsFor(t.url || t.pendingUrl)?.window !== undefined)) return false
  const front = tabs.find(t => t.active)
  const state = (await chrome.windows.get(ask.window).catch(() => undefined))?.state || 'normal'
  const mark = await chrome.tabs.create({windowId: ask.window, active: true, url: asleep({
    window: ask.id, front: String(front ? front.index : 0), state, title: Array.from(front?.title || '').slice(0, 80).join('')})
  }).catch(() => undefined)
  if (!mark) return false
  await Promise.all(tabs.map(t => chrome.tabs.discard(t.id).catch(() => undefined)))
  await chrome.windows.update(ask.window, {state: 'minimized'}).catch(() => undefined)
  return true
}

// Wakes a resting window: it comes back the size it was, with the tab that was showing
// in front. That tab loads. The others stay unloaded until they are opened.
export async function wake(id) {
  if (typeof id !== 'string') return null
  const all = await chrome.tabs.query({}).catch(() => [])
  const mark = all.find(t => standsFor(t.url || t.pendingUrl)?.window === id)
  if (!mark) return null
  const was = standsFor(mark.url || mark.pendingUrl)
  const mine = all.filter(t => t.windowId === mark.windowId && t.id !== mark.id)
  const front = mine.find(t => t.index === was.front) || mine[0]
  const state = ['maximized', 'fullscreen'].includes(was.state) ? was.state : 'normal'
  await chrome.windows.update(mark.windowId, {state, focused: true}).catch(() => undefined)
  if (front) await chrome.tabs.update(front.id, {active: true}).catch(() => undefined)
  await chrome.tabs.remove(mark.id).catch(() => undefined)
  return id
}

// A resting window whose owner opened one of its tabs is awake. Its mark goes.
// Only while another tab is the one showing: when Chrome restores a window at startup it puts each tab back
// in turn, and the first is in front for a moment before the mark is. That window is still resting.
export async function roused(tab, window) {
  const tabs = await chrome.tabs.query({windowId: window}).catch(() => [])
  const mark = tabs.find(t => standsFor(t.url || t.pendingUrl)?.window !== undefined)
  if (mark && mark.id !== tab && !mark.active) await chrome.tabs.remove(mark.id).catch(() => undefined)
}

// Builds a window again from what Stasis kept, for one that is no longer in Chrome. Its pages
// come back in order, pinned ones pinned. Only the one that was showing loads. Each of the
// others is a tab that stands for its page, unloaded, and loads the page when it is first opened.
// An address Chrome refuses is skipped. Answers with how many pages opened.
// It always builds. Whether a window like it is already open is not looked into: that was a guess, and a wrong
// guess left a closed window unbuilt. A second copy of a window is the smaller mistake.
export async function open(ask) {
  if (!ask || typeof ask.id !== 'string' || ask.id.length > 64 || !Array.isArray(ask.tabs)) return null
  const pages = ask.tabs.map((t, index) => ({...t, index})).filter(t => typeof t.url === 'string' && t.url.length <= 4000
    && /^(https?|file|chrome|about):/i.test(t.url)).slice(0, 500)
  if (!pages.length) return {id: ask.id, count: 0}
  const first = pages.find(t => t.index === ask.active) || pages[0]
  const made = await home(first.url, ask.place)
  if (!made) return {id: ask.id, count: 0}
  let count = 1
  const shown = (made.tabs && made.tabs[0]) || (await chrome.tabs.query({windowId: made.id}).catch(() => []))[0]
  const waiting = []
  // Tab groups come back with their title and colour. Each tab joins its group as soon as it is made, in the
  // order the tabs were in, and a group that was folded is folded once all of its tabs are there.
  const groups = new Map()
  for (const g of Array.isArray(ask.groups) ? ask.groups.slice(0, 200) : []) {
    if (g && Number.isInteger(g.id)) groups.set(g.id, {title: typeof g.title === 'string' ? Array.from(g.title).slice(0, 200).join('') : '',
      color: colours.includes(g.color) ? g.color : 'grey', collapsed: g.collapsed === true})
  }
  const join = async (tab, page) => {
    const group = page.pinned === true ? undefined : groups.get(page.group)
    if (!group) return
    try {
      if (group.made === undefined) {
        group.made = await chrome.tabs.group({tabIds: [tab], createProperties: {windowId: made.id}})
        await chrome.tabGroups.update(group.made, {title: group.title, color: group.color})
      } else await chrome.tabs.group({tabIds: [tab], groupId: group.made})
    } catch { /* The tab stays where it is, outside a group. */ }
  }
  if (shown) await join(shown.id, first)
  // A tab that stands for a page holds no process either, once it has finished loading itself. Each is
  // unloaded as soon as it has, so a window of hundreds of tabs never has them all running at once.
  const settle = async id => {
    for (let i = 0; i < 40; i++) {
      const tab = await chrome.tabs.get(id).catch(() => undefined)
      if (!tab || tab.active) return
      if (tab.status === 'complete' && standsFor(tab.url)) break
      await new Promise(done => setTimeout(done, 50))
    }
    await chrome.tabs.discard(id).catch(() => undefined)
  }
  for (const page of pages) {
    if (page === first) continue
    const lazy = /^https?:/i.test(page.url)
    const title = typeof page.title === 'string' ? Array.from(page.title).slice(0, 200).join('') : ''
    try {
      // Its place among the tabs made so far: before the first page when it came before it.
      const tab = await chrome.tabs.create({windowId: made.id, url: lazy ? asleep({page: page.url, title}) : page.url,
                                            index: page.index < first.index ? count - 1 : count, pinned: page.pinned === true, active: false})
      count++
      if (tab) await join(tab.id, page)
      if (lazy && tab) waiting.push(settle(tab.id))
    } catch { /* Chrome refused this address. */ }
  }
  if (shown && first.pinned === true) await chrome.tabs.update(shown.id, {pinned: true}).catch(() => undefined)
  await Promise.all(waiting)
  for (const group of groups.values()) {
    if (group.collapsed && group.made !== undefined) await chrome.tabGroups.update(group.made, {collapsed: true}).catch(() => undefined)
  }
  return {id: ask.id, count}
}

// The window a rested one is built in, showing its first page. A window that holds nothing but one new tab is
// used as it is: that is what Chrome opens for a profile that had no window, and it would be left behind
// otherwise. Any other time a new window is made, where the old one sat when Chrome still allows that place.
async function home(address, where) {
  const sat = place(where)
  const bounds = sat && sat.state === 'normal' ? {left: sat.left, top: sat.top, width: sat.width, height: sat.height} : {}
  let windows = []
  try { windows = await chrome.windows.getAll({populate: true, windowTypes: ['normal']}) } catch { /* Left empty. */ }
  const blank = windows.find(w => w.incognito === false && w.tabs?.length === 1
    && /^chrome:\/\/(newtab|new-tab-page)\/?$/.test(w.tabs[0].pendingUrl || w.tabs[0].url || ''))
  let made
  if (blank && await chrome.tabs.update(blank.tabs[0].id, {url: address}).catch(() => undefined)) {
    made = {id: blank.id, tabs: blank.tabs}
    await chrome.windows.update(blank.id, {focused: true, ...bounds}).catch(() => chrome.windows.update(blank.id, {focused: true}).catch(() => undefined))
  } else {
    // Chrome refuses a place that is mostly off every screen, as when a display has gone.
    made = await chrome.windows.create({url: address, focused: true, ...bounds})
      .catch(() => chrome.windows.create({url: address, focused: true}).catch(() => undefined))
  }
  if (made && sat && sat.state !== 'normal') await chrome.windows.update(made.id, {state: sat.state}).catch(() => undefined)
  return made
}
