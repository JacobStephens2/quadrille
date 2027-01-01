# Quadrille workout API design and coverage

Use this checklist to verify the HTTP API against the app after [Account sync](../GLOSSARY.md#account-sync).
The same workout can be edited offline, so an agent can only describe the
latest data the server has seen.

The [agent guide](../server/AGENT_GUIDE.md) includes runnable HTTP examples.
The deployed service publishes the guide at `/api/workouts/v1/guide` and the
OpenAPI schema at `/api/workouts/v1/openapi.json`. MCP is deferred until a
client needs it.

## Workout permissions

| App workflow | Read only | Edit workouts | Edit plus delete |
| --- | --- | --- | --- |
| Today | Latest active workout, progress, last completed workout and available templates | Start a template or log a text-only workout | Discard an active workout |
| Exercises | Search by name or category and inspect defaults | Create or edit a catalog exercise | Archive an exercise |
| Templates | List templates and read their ordered rows | Create, rename or duplicate a template, add or edit linked or free-text rows | Archive a template or remove a row |
| Session grid | Read snapshots, previous sets, per-side plate loads, suggested starting values, progression and the next pending set | Add a set, complete, correct or skip a set, update notes and finish | Remove a set |
| History | Read completed workouts, duration, grids and exercise records | Edit overall workout notes | Delete a completed workout and its grid |
| Equipment | Read observations and counts by gym weekday and hour | Report busy equipment | Undo a report |

Each level includes the permissions to its left. Read only is the default.
The app's repositories support archiving catalog exercises and removing
individual sets, though the current screens expose neither action.
Only a verified owner signed in to Quadrille can manage API tokens in
Settings. A workout token cannot manage sign-in, export the owner's
account, delete the account, access raw sync or manage push subscriptions.

## Token management in Settings

- Give each token a name and access level. Offer 30, 90 and 365 days,
  with 90 days selected by default.
- Show the secret once when created. Afterward show the name, access,
  creation date, expiry and last use. Allow immediate individual revocation.
- Ordinary sign-out leaves tokens working. Signing out everywhere or
  completing a password reset revokes all of the account's tokens.
- Confirm that expired and revoked tokens cannot read or change a workout,
  even when retrying a previously successful request.

## Cases to verify against the app

- Starting a workout through the API requires an explicit choice of lb
  or kg. When comparing records in the app and API, 100 kg must outrank
  150 lb. Preserve the recorded unit on each set.
- Duplicate a template with rows 1, 2A and 2B. Start the copy, then edit
  its template. The started workout keeps its original rows and pending
  sets. The next-set recommendation rotates through the superset.
- Log a timed hold, a unilateral set and a weighted set with partials,
  reps in reserve and notes. A skipped set contributes no personal record.
  A text-only workout has no measured duration.
- Match exercise history by display name, including accented case pairs.
  Only eligible completed sets count. Earlier performance can also match
  the original template row when the exercise has been renamed.
- Discard an active workout or delete a completed workout, then upload
  a stale device copy. The session and its grid stay deleted. A busy
  report survives and keeps the original time at the gym.
- Verify that guest records, device preferences, full backup restoration,
  rest countdowns, notifications and watch controls remain device-local.
  Logging a set can suggest rest without arming an alert on another device.

## Handoff between a device and an agent

Enable Auto-sync by default for new verified accounts. Preserve existing
preferences and offer to enable Auto-sync when an owner creates a token
with it turned off. Guest data stays local.

1. Start a workout on a phone. Save locally even if the network is down.
2. With Auto-sync enabled, upload edits within a few seconds of the last
   change. Confirm that the agent sees the workout once it reaches the account.
   Check the latest cloud update time before reporting progress.
3. Change the workout notes through the API. With Auto-sync enabled, the
   open app checks for changes every 15 seconds and applies the updated notes.
4. Finish on the phone or log a text-only workout. Trigger upload immediately
   with Auto-sync enabled. Show whether the workout is pending or saved to
   the cloud. Keep failed uploads pending locally and retry when the app
   reconnects or reopens.
5. Change accounts while an upload is pending. No workout or feedback from
   the outgoing account should appear in the new one.
6. Have an agent read a workout, upload a change from the phone and attempt
   an agent write based on the old revision. Reject the stale write and
   direct the agent to read again.
7. Simulate a lost response after a successful start. A retry with the same
   request ID and inputs must return the original result, even though the
   successful start advanced the revision. Reject reuse for a different write.

## Offline edits and backup restores

- Start with the same synced set on a phone and in the cloud. Record 8 reps
  offline on the phone and have an agent record 10 online. On reconnect,
  keep both values, show which came from the device and which came from the
  account, and let the owner choose. Keep syncing other records, including
  other sets in the same workout.
- Reopen the app before resolving the conflict. Both versions must still be
  available. After the owner chooses, sync the selected version and verify
  that the conflict stays resolved. An unchanged stale copy on a device
  should never trigger a conflict by itself.
- Restore an old backup with Auto-sync enabled in the backup file. Verify
  that no automatic upload or download runs, including after reopening or
  signing back in. Keep the cloud records intact and show **Merge with
  account** in Settings.
- Choose **Merge with account** to reconcile the restored workout rows with
  the current account and resume sync. Keep device preferences and credentials
  out of the workout data. Surface any conflicting edits for the owner.

## Decision records

- [What the agent can do](adr/0001-agent-access-to-synced-workouts.md)
- [What the owner controls](adr/0002-separate-agent-and-owner-access.md)
- [Stale writes and retries](adr/0003-guard-workout-writes-by-cloud-revision.md)
- [Overlapping offline edits](adr/0004-preserve-offline-workout-conflicts.md)
- [Sync after backup restoration](adr/0005-pause-sync-after-backup-restore.md)
