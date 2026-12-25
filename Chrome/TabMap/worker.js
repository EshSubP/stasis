import {close, describe, front, open, renew, report, roused, show, sleep, unload, wake} from './map.mjs'

// The helper exits at once unless Stasis is running, so an idle link costs
// nothing. While Stasis runs, the open port keeps this worker alive and the
// helper asks for one report per sweep. A request may first name tabs to unload,
// one tab to show, or one window to describe, put to sleep, close, wake or build again.
// What a request asked about is answered in the report that follows it.
const session = crypto.randomUUID()
let port
// A window of hundreds of tabs takes longer to build than the helper waits for an answer. So it is built beside
// the sweeps, which go on, and its answer travels in the first report after it is done.
const built = []

function connect() {
  if (port) return
  const link = chrome.runtime.connectNative('local.stasis.tabmap')
  const drop = () => { void chrome.runtime.lastError; if (port === link) port = undefined }
  port = link
  const sent = new Set()
  link.onDisconnect.addListener(drop)
  link.onMessage.addListener(async request => {
    try {
      const answers = {}
      if (request && typeof request === 'object') {
        await unload(request.unload)
        await show(request.show)
        if (request.front !== undefined) await front(request.front)
        if (request.rest !== undefined) answers.rested = await describe(request.rest)
        if (request.sleep !== undefined) await sleep(request.sleep)
        if (request.close !== undefined) await close(request.close)
        if (request.wake !== undefined) answers.woken = await wake(request.wake)
        if (request.open !== undefined) open(request.open).then(answer => { if (answer) built.push(answer) }, () => undefined)
        // A newer build is waiting in the folder: load it. The new worker connects and reports by itself.
        if (await renew(request.build)) return
      }
      const next = await report(session, sent)
      if (built.length) answers.opened = built.shift()
      link.postMessage({...next, ...answers})
    } catch { link.disconnect(); drop() }
  })
}

// Opening any tab of a resting window wakes it, with or without Stasis.
chrome.tabs.onActivated.addListener(change => { roused(change.tabId, change.windowId) })
chrome.alarms.create('link', {periodInMinutes: 0.5})
chrome.alarms.onAlarm.addListener(connect)
chrome.action.onClicked.addListener(connect)
chrome.runtime.onStartup.addListener(connect)
chrome.runtime.onInstalled.addListener(connect)
connect()
