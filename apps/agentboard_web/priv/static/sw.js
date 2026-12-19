// Shows notifications, also when no page of agentboard is open. The browser starts it when
// one arrives. See AgentboardWeb.Push for what is in it.
//
// It handles nothing else: pages load as if it weren't there.

self.addEventListener("install", () => self.skipWaiting())

// One after the other, and more than a second apart. Chromium drops one that has the same words as
// another within a second, and what doesn't say what it's about always has the same words.
const APART = 1200
let turn = Promise.resolve()
let last = 0

self.addEventListener("push", event => {
  const message = event.data.json()
  turn = turn.catch(() => {}).then(() => show(message))
  event.waitUntil(turn)
})

async function show({title, body, path, tags, still, at}) {
  const early = last + APART - Date.now()
  if (early > 0) await new Promise(done => setTimeout(done, early))
  if (still) await takeAway(new Set(still), at)
  last = Date.now()
  await self.registration.showNotification(title, {
    body,
    // One about the same thing takes the place of the other.
    tag: tags[0],
    renotify: true,
    icon: "/images/icon-192.png",
    data: {path, tags, at}
  })
}

// What was answered somewhere else. Only together with a new one, because browsers don't let a
// message arrive that shows nothing. Several can arrive at once and in any order, and an old one
// knows nothing of what came after it.
async function takeAway(still, at) {
  for (const shown of await self.registration.getNotifications())
    if (shown.data.at < at && !shown.data.tags.some(tag => still.has(tag))) shown.close()
}

self.addEventListener("notificationclick", event => {
  event.notification.close()
  const url = new URL(event.notification.data.path, self.location.origin).href

  event.waitUntil((async () => {
    const pages = await self.clients.matchAll({type: "window", includeUncontrolled: true})
    const open = pages.find(page => page.url === url)
    // Another page stays as it is, because someone may be writing there.
    return open ? open.focus() : self.clients.openWindow(url)
  })())
})
