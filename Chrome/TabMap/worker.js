import {report, show, unload} from './map.mjs'

// The helper exits at once unless Stasis is running, so an idle link costs
// nothing. While Stasis runs, the open port keeps this worker alive and the
// helper asks for one report per sweep. A request may first name tabs to unload
// or one tab to show.
const session = crypto.randomUUID()
let port

function connect() {
  if (port) return
  const link = chrome.runtime.connectNative('local.stasis.tabmap')
  const drop = () => { void chrome.runtime.lastError; if (port === link) port = undefined }
  port = link
  const sent = new Set()
  link.onDisconnect.addListener(drop)
  link.onMessage.addListener(async request => {
    try {
      if (request && typeof request === 'object') {
        await unload(request.unload)
        await show(request.show)
      }
      link.postMessage(await report(session, sent))
    } catch { link.disconnect(); drop() }
  })
}

chrome.alarms.create('link', {periodInMinutes: 0.5})
chrome.alarms.onAlarm.addListener(connect)
chrome.action.onClicked.addListener(connect)
chrome.runtime.onStartup.addListener(connect)
chrome.runtime.onInstalled.addListener(connect)
connect()
