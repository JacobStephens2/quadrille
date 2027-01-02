// The email link remains available if the form can't load or submit.
const inviteForm = document.querySelector('#invite-form');
const inviteEmail = document.querySelector('#invite-email');
const inviteButton = inviteForm.querySelector('button');
const inviteStatus = document.querySelector('#invite-status');
const inviteFallback = document.querySelector('#invite-fallback');

inviteForm.addEventListener('submit', async event => {
  event.preventDefault();
  if (inviteButton.disabled) return;
  inviteButton.disabled = true;
  inviteEmail.readOnly = true;
  inviteButton.textContent = 'Sending…';
  inviteStatus.textContent = '';
  inviteFallback.hidden = true;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetch(inviteForm.action, {
      method: 'POST',
      credentials: 'omit',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify({email: inviteEmail.value.trim()}),
      signal: controller.signal,
    });
    if (response.status === 422) {
      inviteStatus.textContent = 'Check your email address and try again.';
      inviteEmail.focus();
    } else if (response.status === 429) {
      inviteStatus.textContent = 'Too many requests. Please try again in an hour.';
    } else if (response.ok && (await response.json()).ok === true) {
      inviteForm.reset();
      inviteForm.hidden = true;
      inviteStatus.textContent = 'Request received. If a spot opens up, look for a TestFlight invitation from Apple.';
      inviteStatus.focus({preventScroll: true});
    } else {
      throw new Error('Request not confirmed');
    }
  } catch {
    inviteStatus.textContent = 'We couldn’t confirm your request. Try again or email us.';
    inviteFallback.hidden = false;
  } finally {
    clearTimeout(timeout);
    inviteButton.disabled = false;
    inviteEmail.readOnly = false;
    inviteButton.textContent = 'Request invite';
  }
});

if (window.fetch && window.AbortController) {
  inviteForm.hidden = false;
  inviteFallback.hidden = true;
}
