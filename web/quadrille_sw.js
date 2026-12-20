// Quadrille rest-timer service worker.
//
// Registered at a narrow scope so it never conflicts with Flutter's own
// service worker. It does two things:
//   1. Schedules the "rest complete" notification with a TimestampTrigger when
//      the browser supports it — this fires even if the tab is later closed.
//      Where unsupported, the page's in-page timer handles it instead.
//   2. Focuses (or opens) Quadrille when the notification is tapped.
//
// Both the scheduled notification and the page fallback use the same tag, so
// if both happen to fire they coalesce into one notification instead of two.

const REST_TAG = 'quadrille-rest';

// showNotification resolves after the notification exists. A cancel that
// arrives before that must close the outgoing body and leave a newer schedule.
// A slower show can resolve after a newer one and replace it; closing that
// stale generation then has to publish the latest schedule again.
let restGeneration = 0;
let restShown = Promise.resolve();
let latestRest = null;

function restGenerationOf(notification) {
  const data = notification.data;
  if (!data || typeof data.restGeneration !== 'number') return null;
  return data.restGeneration;
}

function restOptions(payload) {
  return {
    body: payload.body,
    tag: REST_TAG,
    renotify: true,
    requireInteraction: false,
    showTrigger: new TimestampTrigger(payload.timestamp),
    data: { restGeneration: payload.generation },
  };
}

// Refuse before showNotification so a cancel that already cleared latestRest
// cannot be overtaken by a show that passed an earlier check.
function publishRest(payload) {
  if (
    payload.generation !== restGeneration ||
    !latestRest ||
    latestRest.generation !== payload.generation
  ) {
    return Promise.resolve();
  }
  const shown = self.registration.showNotification(
    payload.title,
    restOptions(payload),
  );
  restShown = shown.catch(() => {});
  return shown.then(() => {
    if (payload.generation === restGeneration) return;
    return closeRestThrough(payload.generation).then(() => {
      if (!latestRest || latestRest.generation !== restGeneration) return;
      return publishRest(latestRest);
    });
  });
}

function closeRestThrough(generation) {
  return self.registration
    .getNotifications({ tag: REST_TAG, includeTriggered: true })
    .then((list) => {
      list.forEach((notification) => {
        const owned = restGenerationOf(notification);
        if (owned === null || owned <= generation) notification.close();
      });
    })
    .catch(() => {});
}

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

self.addEventListener('message', (event) => {
  const data = event.data || {};
  if (data.type === 'scheduleRest') {
    if (!('TimestampTrigger' in self)) return; // page timer covers this browser
    const generation = ++restGeneration;
    latestRest = {
      generation: generation,
      title: data.title,
      body: data.body,
      timestamp: data.timestamp,
    };
    event.waitUntil(publishRest(latestRest));
  } else if (data.type === 'cancelRest') {
    const pending = restShown;
    const cancelled = restGeneration;
    restGeneration += 1;
    latestRest = null;
    event.waitUntil(pending.then(() => closeRestThrough(cancelled)));
  }
});

// Web Push: the server sends this at the rest deadline, so it fires even when
// the tab is fully closed. Same tag as the in-page/triggered notification, so
// they coalesce into one.
self.addEventListener('push', (event) => {
  let data = {};
  try {
    data = event.data ? event.data.json() : {};
  } catch (e) {
    data = {};
  }
  const title = data.title || 'Rest complete';
  event.waitUntil(
    self.registration.showNotification(title, {
      body: data.body || 'Time for your next set.',
      tag: REST_TAG,
      renotify: true,
    })
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil(
    self.clients
      .matchAll({ type: 'window', includeUncontrolled: true })
      .then((clientList) => {
        for (const client of clientList) {
          if ('focus' in client) return client.focus();
        }
        if (self.clients.openWindow) return self.clients.openWindow('/');
      })
  );
});
