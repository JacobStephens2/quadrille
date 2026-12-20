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

function loadWorker(delays) {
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
        const delay =
          delays && Object.prototype.hasOwnProperty.call(delays, options.body)
            ? delays[options.body]
            : 20;
        return new Promise((resolve) => {
          setTimeout(() => {
            // Same tag replaces the previous rest alert, as the Notifications API does.
            for (let i = notes.length - 1; i >= 0; i--) {
              if (notes[i].tag === options.tag) notes.splice(i, 1);
            }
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
          }, delay);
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

  {
    // The page re-arms by cancelling, then scheduling. The outgoing show
    // resolves after the incoming one has replaced it. Closing that stale
    // generation must not leave the shared slot empty.
    const worker = loadWorker({ 'Next: Outgoing': 40, 'Next: Incoming': 5 });
    const outgoing = dispatch(worker.listeners, {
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
    await Promise.all([outgoing, cancelled, incoming]);
    await settle();
    const bodies = worker.notes.map((note) => note.body);
    // Closing the stale generation must not leave the shared slot empty.
    if (bodies.length === 0) {
      console.log('FAILED slower show erased the newer alert', bodies);
      process.exit(1);
    }
    const surviving = worker.notes[0];
    const generation = surviving.data && surviving.data.restGeneration;
    if (typeof generation === 'number' && surviving.body !== 'Next: Incoming') {
      console.log('FAILED slower show left a stale generation', bodies);
      process.exit(1);
    }
  }

  {
    // A cancel after the newer schedule must stick. The slower show's
    // completion must not publish that schedule again.
    const worker = loadWorker({ 'Next: Outgoing': 40, 'Next: Incoming': 5 });
    const outgoing = dispatch(worker.listeners, {
      type: 'scheduleRest',
      title: 'Rest complete',
      body: 'Next: Outgoing',
      timestamp: Date.now() + 60000,
    });
    dispatch(worker.listeners, { type: 'cancelRest' });
    const incoming = dispatch(worker.listeners, {
      type: 'scheduleRest',
      title: 'Rest complete',
      body: 'Next: Incoming',
      timestamp: Date.now() + 60000,
    });
    await incoming;
    const cancelled = dispatch(worker.listeners, { type: 'cancelRest' });
    await Promise.all([outgoing, cancelled]);
    await settle();
    if (worker.notes.length !== 0) {
      console.log(
        'FAILED stale show republished a cancelled alert',
        worker.notes.map((note) => note.body),
      );
      process.exit(1);
    }
  }

  console.log('PASSED');
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
