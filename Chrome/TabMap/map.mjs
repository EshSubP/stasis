// Only titles and hostnames leave the extension. Paths, queries and page
// contents never do. Other schemes are reduced to their name, e.g. "chrome:".
function site(address) {
  let url
  try { url = new URL(address) } catch { return '' }
  return ['http:', 'https:'].includes(url.protocol) ? url.hostname : url.protocol
}

const rank = {main: 0, frame: 1, prerender: 2}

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
  const tabs = (await chrome.tabs.query({})).filter(t => t.incognito === false && Number.isInteger(t.id) && t.id >= 0)
  const frames = await Promise.all(tabs.map(t =>
    t.discarded ? null : chrome.webNavigation.getAllFrames({tabId: t.id}).catch(() => null)))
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
  return {session, version: 2, tabs: rows, icons}
}

// Stasis can ask for two things, both on tabs the user picked there. Unloading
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
