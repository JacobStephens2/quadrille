// A self-contained example. No calls to the app, storage or notifications.
const byId = id => document.getElementById(id);
const sets = byId('sets');
const log = byId('log');
const rest = byId('rest');
const complete = byId('complete');
const announcement = byId('announcement');
const total = 3;
const restSeconds = 90;
let entries;
let draft;
let deadline;
let interval;

function stepper(field, step, min, max) {
  const control = byId('adjust').content.firstElementChild.cloneNode(true);
  const value = control.querySelector('output');
  const [minus, plus] = control.querySelectorAll('button');
  const unit = field === 'weight' ? '5 pounds' : '1 rep';
  minus.setAttribute('aria-label', 'Decrease ' + field + ' by ' + unit);
  plus.setAttribute('aria-label', 'Increase ' + field + ' by ' + unit);
  function update(delta) {
    draft[field] += delta;
    value.textContent = draft[field];
    minus.disabled = draft[field] <= min;
    plus.disabled = draft[field] >= max;
  }
  minus.onclick = () => update(-step);
  plus.onclick = () => update(step);
  update(0);
  return control;
}

function showSets() {
  sets.replaceChildren();
  for (let i = 0; i < total; i++) {
    const row = sets.insertRow();
    row.insertCell().textContent = i + 1;
    const weight = row.insertCell();
    const reps = row.insertCell();
    const status = row.insertCell();
    if (entries[i]) {
      weight.textContent = entries[i].weight;
      reps.textContent = entries[i].reps;
      status.append(log.querySelector('svg').cloneNode(true));
      status.setAttribute('aria-label', 'Logged');
    } else if (i === entries.length && !deadline) {
      row.className = 'active';
      weight.append(stepper('weight', 5, 5, 995));
      reps.append(stepper('reps', 1, 1, 99));
      status.setAttribute('aria-label', 'Current set');
    } else {
      weight.textContent = reps.textContent = '—';
      status.setAttribute('aria-label', 'Upcoming');
    }
  }
  const done = entries.length === total;
  rest.hidden = !deadline;
  complete.hidden = !done;
  log.hidden = done || !!deadline;
  if (!log.hidden) log.firstChild.textContent = 'Log set ' + (entries.length + 1) + ' ';
}

function reset() {
  clearInterval(interval);
  deadline = 0;
  entries = [{ weight: 225, reps: 5 }];
  draft = { ...entries[0] };
  showSets();
}

function endRest() {
  const moveFocus = rest.contains(document.activeElement);
  clearInterval(interval);
  deadline = 0;
  showSets();
  announcement.textContent = 'Rest complete. Ready for set 3.';
  if (moveFocus) log.focus({ preventScroll: true });
}

function tick() {
  const seconds = Math.ceil((deadline - Date.now()) / 1000);
  if (seconds <= 0) return endRest();
  byId('remaining').textContent = [Math.floor(seconds / 60), seconds % 60]
    .map(n => String(n).padStart(2, '0')).join(':');
  byId('progress').style.strokeDashoffset = 1 - Math.min(1, seconds / restSeconds);
}

log.onclick = () => {
  entries.push({ ...draft });
  if (entries.length < total) {
    deadline = Date.now() + restSeconds * 1000;
    tick();
    interval = setInterval(tick, 250);
    announcement.textContent = 'Set 2 logged. Rest for 90 seconds.';
  } else {
    announcement.textContent = 'All three sets complete.';
  }
  showSets();
  byId(deadline ? 'skip' : 'again').focus({ preventScroll: true });
};
for (const button of rest.querySelectorAll('[data-seconds]')) {
  button.onclick = () => {
    deadline += Number(button.dataset.seconds) * 1000;
    tick();
  };
}
byId('skip').onclick = endRest;
byId('reset').onclick = byId('again').onclick = () => {
  reset();
  announcement.textContent = 'Demo reset. Ready for set 2.';
  log.focus({ preventScroll: true });
};
reset();
byId('sheet').hidden = false;
