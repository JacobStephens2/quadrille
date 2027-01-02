// This paper log is a sample only. Its state never leaves the page.
const demo = document.querySelector('#demo');
const rows = demo.querySelectorAll('tbody tr');
const action = demo.querySelector('#action');
const remaining = demo.querySelector('#remaining');
const adjust = demo.querySelector('#adjust');
const entry = demo.querySelector('#set-entry').content.firstElementChild.cloneNode(true);
const [weight, reps] = entry.querySelectorAll('input');
const error = demo.querySelector('#entry-error');
const restSeconds = 90;
let interval;
let deadline;
let stage;

// Move the same two inputs to set 3 so it starts with the previous set's values.
function formatSet() {
  return Number(weight.value.replace(',', '.')) + ' × ' + Number(reps.value);
}

function validateEntry() {
  const pounds = weight.value.replace(',', '.');
  const weightOK = /^\d{1,4}(?:\.\d{1,2})?$/.test(pounds) && Number(pounds) > 0;
  const repsOK = /^\d{1,3}$/.test(reps.value) && Number(reps.value) > 0;
  weight.setAttribute('aria-invalid', String(!weightOK));
  reps.setAttribute('aria-invalid', String(!repsOK));
  error.textContent = !weightOK ? 'Enter 0.01 to 9,999.99 lb, up to two decimal places.'
    : !repsOK ? 'Enter a whole number from 1 to 999 reps.' : '';
  action.disabled = !weightOK || !repsOK;
  demo.querySelector('.current .mark').disabled = action.disabled;
  return !action.disabled;
}

entry.addEventListener('input', validateEntry);
entry.addEventListener('focusin', event => event.target.select());
entry.addEventListener('keydown', event => {
  if (event.key !== 'Enter' || event.isComposing) return;
  event.preventDefault();
  if (event.repeat) return;
  if (event.target === weight) reps.focus();
  else logSet();
});

function show(nextStage, message = '') {
  stage = nextStage;
  const resting = stage === 'rest';
  const done = stage === 'complete';
  const current = stage === 'second' ? 1 : stage === 'third' ? 2 : -1;
  const logged = stage === 'second' ? 1 : done ? 3 : 2;

  rows.forEach((row, i) => {
    row.classList.toggle('current', i === current);
    row.classList.toggle('logged', i < logged);
    const check = row.querySelector('button.mark');
    if (check) {
      check.disabled = i !== current;
      check.setAttribute('aria-label', i < logged ? 'Set ' + (i + 1) + ' logged' : 'Log set ' + (i + 1));
    }
  });
  demo.querySelector('#tip').hidden = stage !== 'second';
  demo.querySelector('.rest').hidden = done;
  demo.querySelector('#complete').hidden = !done;
  adjust.hidden = !resting;
  action.hidden = false;
  action.textContent = resting ? 'Skip' : done ? 'Try again' : 'Log set ' + (current + 1);
  demo.querySelector('#announcement').textContent = message;
  if (stage === 'second') {
    remaining.textContent = '01:30';
    weight.value = weight.defaultValue;
    reps.value = reps.defaultValue;
    rows[2].cells[2].textContent = formatSet();
  }
  if (current !== -1) {
    rows[current].cells[2].replaceChildren(entry);
    validateEntry();
  }
}

function endRest() {
  const moveFocus = adjust.contains(document.activeElement);
  clearInterval(interval);
  remaining.textContent = '00:00';
  show('third', 'Rest complete. Ready for set 3.');
  if (moveFocus) action.focus({preventScroll: true});
}

function tick() {
  const seconds = Math.ceil((deadline - Date.now()) / 1000);
  if (seconds <= 0) return endRest();
  remaining.textContent = [Math.floor(seconds / 60), seconds % 60]
    .map(n => String(n).padStart(2, '0')).join(':');
}

function logSet() {
  if (!validateEntry()) {
    entry.querySelector('[aria-invalid="true"]').focus();
    return;
  }
  const recorded = formatSet();
  entry.replaceWith(recorded);
  if (stage === 'second') {
    rows[2].cells[2].textContent = recorded;
    deadline = Date.now() + restSeconds * 1000;
    show('rest', 'Set 2 logged. Rest for 90 seconds.');
    tick();
    interval = setInterval(tick, 250);
  } else if (stage === 'third') {
    show('complete', 'All three sample sets logged.');
  }
  action.focus({preventScroll: true});
}

for (const check of demo.querySelectorAll('button.mark')) check.onclick = logSet;
for (const button of adjust.querySelectorAll('button')) {
  button.onclick = () => {
    deadline = Math.min(deadline + Number(button.dataset.seconds) * 1000, Date.now() + 3600000);
    tick();
  };
}
action.onclick = () => {
  if (stage === 'rest') endRest();
  else if (stage === 'complete') show('second', 'Sample reset. Ready for set 2.');
  else logSet();
};
show('second');
