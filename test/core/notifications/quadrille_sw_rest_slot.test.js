// Service-worker rest slot: a cancel that arrives while showNotification is
// still pending must not leave the outgoing body on quadrille-rest, and must
// not close a newer schedule that owns the tag afterwards.
//
// TimestampTrigger is a service-worker global. The message listener is the
// third registration in quadrille_sw.js; dispatching the install listener
// does not exercise this race.

const fs = require('fs');
const path = require('path');

const code = fs.readFileSync(
  path.join(__dirname, '../../../web/quadrille_sw.js'),
  'utf8',
);

function loadWorker() {
  const listeners = [];
  const notes = [];
  global.TimestampTrigger = class TimestampTrigger {
    constructor(timestamp) {
      this.timestamp = timestamp;
    }
  };
  global.self = {
    addEventListener: (type, fn) => listeners.push({ type, fn }),
    skipWaiting() {},
    clients: { claim: () => Promise.resolve() },
    TimestampTrigger: global.TimestampTrigger,
    registration: {
      showNotification(_title, options) {
        return new Promise((resolve) => {
          setTimeout(() => {
            notes.push({
              body: options.body,
              tag: options.tag,
              data: options.data,
              close() {
                const index = notes.indexOf(this);
                if (index !== -1) notes.splice(index, 1);
              },
            });
            resolve();
          }, 20);
        });
      },
      getNotifications() {
        return Promise.resolve(notes.slice());
      },
    },
  };
  eval(code);
  return { listeners, notes };
}

function dispatch(listeners, data) {
  let extra = Promise.resolve();
  const message = listeners.find((listener) => listener.type === 'message');
  if (!message) throw new Error('no message listener');
  message.fn({
    data,
    waitUntil(promise) {
      extra = promise;
    },
  });
  return extra;
}

async function settle() {
  await new Promise((resolve) => setTimeout(resolve, 40));
}

(async () => {
  {
    const worker = loadWorker();
    const armed = dispatch(worker.listeners, {
      type: 'scheduleRest',
      title: 'Rest complete',
      body: 'Next: Outgoing',
      timestamp: Date.now() + 60000,
    });
    const cancelled = dispatch(worker.listeners, { type: 'cancelRest' });
    await Promise.all([armed, cancelled]);
    await settle();
    if (worker.notes.length !== 0) {
      console.log(
        'FAILED in-flight schedule survived cancel',
        worker.notes.map((note) => note.body),
      );
      process.exit(1);
    }
  }

  {
    const worker = loadWorker();
    const armed = dispatch(worker.listeners, {
      type: 'scheduleRest',
      title: 'Rest complete',
      body: 'Next: Outgoing',
      timestamp: Date.now() + 60000,
    });
    const cancelled = dispatch(worker.listeners, { type: 'cancelRest' });
    const incoming = dispatch(worker.listeners, {
      type: 'scheduleRest',
      title: 'Rest complete',
      body: 'Next: Incoming',
      timestamp: Date.now() + 60000,
    });
    await Promise.all([armed, cancelled, incoming]);
    await settle();
    const bodies = worker.notes.map((note) => note.body);
    if (bodies.length !== 1 || bodies[0] !== 'Next: Incoming') {
      console.log('FAILED newer schedule was not kept', bodies);
      process.exit(1);
    }
  }

  console.log('PASSED');
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
