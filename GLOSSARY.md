# Domain glossary

## Local profile

The named local database namespace, either guest (`quadrille_local`) or
per-account (`quadrille_user_<account id>`).

## Local profile generation

One runtime ownership period for a Local profile namespace and the exact open
database instance. A profile transition, database replacement, or owner-container
disposal permanently retires it. It is distinct from Rest timer write generations
and Account sync credential generations, which govern their own accepted work.

## Retained opening

One interaction's fixed target and submission authority within the Local
profile generation captured when it opens. Retirement or release rejects new
submission and supersedes feedback; persistence already accepted retains its
captured destination. Presentation opening eligibility remains separate.

## Backup transfer

Exporting or restoring a full backup within its invoking Local profile and
database generation. Retirement prevents new stages, while an already accepted
replacement or output submission may finish in its captured destination.

## Account sync

Reconciling workout rows between one verified account and its matching Local
profile. One action retains its owner throughout and becomes obsolete when
its ownership generation changes. Device settings, credentials, and Rest
timers are excluded from the payload. With Auto-sync enabled, Foreground
sync handles edits and completion triggers an immediate upload attempt.

## Account owner

The person who controls a Quadrille account and decides which agents may
act on their behalf.

## API token

A named, expiring credential a verified **Account owner** gives an agent
to work with their synced **Workout rows**. The owner can revoke each
token independently of their own sign-in.

## API token access

The permission an **Account owner** gives one **API token**. **Read only**
allows inspection, **Edit workouts** adds creation and changes, and
**Edit plus delete** also allows archiving, removal and discarding workouts.

## Foreground sync

**Account sync** while the app is open, so a workout can reach the account
as it is logged and the device can receive changes made by an agent.

## Cloud revision

One version of a verified account's synced **Workout rows**. Changes saved
only on a device are outside that revision until **Account sync** uploads them.

## Workout conflict

Two different changes to the same workout record since the device and
account last agreed on it. Both versions remain available for the
**Account owner** to choose between.

## Merge with account

The **Account owner**'s decision to reconcile the **Workout rows** restored
from a backup with those already in the account and resume **Account sync**.

## Log sharing

Someone's own choice to let Quadrille use a copy of their workout log to measure
and improve the coach's suggestions. The server's record for a verified account
is the only consent; the app keeps none. The log is made from eligible Set
entries and planned exercises in finished workouts, with names outside the
starter catalog numbered and without notes, pain, partial reps, dates or ids.
It is sent when someone agrees, and afterwards, once any Account sync has
finished, only if the server has just said that this account shares. A device
that knows fewer workouts than are shared never replaces them. One action keeps
its owner like Account sync does, and a start or stop makes earlier work
obsolete. Stopping deletes the shared copy. It is separate from Account sync.

## Workout rows

The Local profile records for Exercises, workout templates, workout sessions,
their exercise and Set entry rows, and Equipment busy reports, including
tombstones. Backup transfer, Account sync, and guest adoption share this row
payload. App settings belong to the full backup only, and Rest timers stay
with the Local profile.

## Workout row merge

The transaction that reconciles a workout payload into one captured Local
profile by table and row ID. Account sync compares the device and cloud
versions with their last shared snapshot. Both versions of an independently
changed row survive until the owner resolves the Workout conflict. Without
a shared snapshot, initial sync and guest adoption use the later of
`updatedAt` and `deletedAt`. A restored backup requires an explicit merge.
Tombstones carry deletions across devices.

## Session grid

The ordered exercise snapshots and their live Set entries for one non-deleted
workout session, including optional references to eligible previous completed
exercises. Watch and fresh read share this complete-grid contract. Missing or
deleted sessions have an empty grid; deleted exercises and Set entries are
excluded, while live exercises with no live sets remain present.

## Template management

Creating, renaming, duplicating, or archiving a reusable workout template within
the Local profile generation captured when its interaction opens. Retirement
rejects new submission while accepted persistence retains its captured
destination. It is distinct from Template exercise editing.

## Presentation opening

The invoking screen and optional owned modal for one interaction. Their captured
route identities and current visibility govern completion effects independently
of the interaction's Local profile generation. Eligibility is evaluated when
each attempt completes. A suppressed attempt stays silent, and a retry has its
own eligibility decision.

## Template exercise editing

Adding, changing, or removing an exercise row in a reusable template within the
Local profile generation captured by its editor or confirmation opening. Each
opening fixes its target and becomes obsolete when its owner retires.

## Exercise catalog editing

Creating or changing a reusable catalog Exercise within the Local profile
generation captured when its editor opens. Retirement rejects new submission
while accepted persistence retains its captured destination. It is distinct
from Template exercise editing, which changes a row in a reusable workout template.

## Session starting

Creating a workout by snapshotting a reusable template within its invoking
Local profile generation. Duplicate requests for the same template share only
the pending start; retirement makes its result obsolete.

## Workout plan

Today's version of a template, fitted to the time the lifter has: exercises in
the order to do them, with set counts and superset groups, and the ones left
out. It is made from the template, earlier misses and the lifter's own pace,
and is never stored. Session starting may snapshot only a plan's exercises,
relabelled in planned order; the template never changes. Starting without a
plan snapshots the full template.

## Missed exercise

A template exercise with no eligible Set entry in a completed workout of its
template, whether skipped, swapped or left out by a Workout plan. Misses in a
row count back from the latest such workout that has any eligible Set entry,
and stop at workouts older than the exercise row.

## Workout duration

The overall length of one workout session, from Session starting to Session
ending. The start is `startedAt`, stamped when the template is snapshotted -
the 4-minute primer counts toward the total. While the workout is active the
duration is live elapsed from `startedAt`; in History it is
`completedAt - startedAt`. A session whose `completedAt` is missing or not
after `startedAt` has no duration to show.

## Session ending

Finishing or discarding one workout session within its invoking Local profile,
retaining that ownership through Rest timer cancellation, session persistence,
and any automatic Account sync submission.

## Session notes editing

Editing overall workout notes through one editor opening that fixes its workout
and invoking Local profile generation. Retirement rejects new saves and
supersedes feedback while already accepted persistence retains its captured
destination. Presentation opening eligibility remains separate.

## History deletion

Deleting a completed workout and its recorded Session exercises and Set entries
within the Local profile generation captured when confirmation opens. Retirement
rejects new deletion and supersedes feedback while accepted persistence retains
its captured destination. Presentation opening eligibility remains separate.

## Set entry

One numbered set belonging to a Session exercise. Timed exercises currently
store seconds in its reps field. For Exercise history and the Session grid's
previous-exercise references, a Set entry is eligible when it is live, has
completed status and a completion timestamp, and belongs to a live Session
exercise in a live completed workout. The Session grid also applies its
previous-workout rules.

## Exercise history

Eligible completed Set entries for one Session exercise display name within
one Local profile, grouped by completed workout session newest first, with
personal records computed from the same rows. Display name matching uses the
same case-insensitive comparison as the Session grid's previous-exercise
references, including accented pairs such as É and é.

## Equipment busy report

A timestamped observation that the equipment for an exercise was already in
use when wanted. Reports belong to one Local profile and match exercise display
names case-insensitively, like Exercise history. They retain the gym's original
weekday/hour, survive discarded workouts, and can be undone. Busy times count
reports by weekday and hour; they do not estimate occupancy or quiet times.

## Exercise adjusting

Swapping an exercise of the active workout for another catalog exercise, or
moving it behind the next unfinished one ("Do it later"), while none of its
sets is completed. It changes only that session's snapshot, within the Local
profile generation captured when the interaction opens. The replacement is a new
Session exercise, so a set another device logged on the old one stays with the
old one. It does not refer to the template row, so its history follows its new name and the
planned exercise counts as missed.

## Workout refit

"Fit what's left": taking sets and exercises that are still pending out of the
active workout so that it ends within the time the lifter still has, within the
Local profile generation captured when the interaction opens. It uses the
Workout plan's rules and the lifter's pace moved towards today's, but keeps the
order and pairs nothing. Completed Set entries never change. What goes becomes
tombstones, an exercise left out counts as missed, and one undo restores exactly
those rows while the workout is active. The time limit chosen at Session
starting is remembered only while the app runs; it decides when to offer a
refit, which is always available from the workout's menu.

## Next-set suggestion

Up to three choices of weight and reps for one unlogged Set entry, best first,
each with a plain reason. They come from eligible earlier Set entries for the
same display name that are measured the same way (load, assistance or machine
setting), converted to the set's unit and using the weaker side, plus the sets
done today. Timed exercises get none. The first choice prefills the Set-entry
draft unless the set already holds input; only the lifter logs it.

## Set-entry draft

The unsaved editable values for a Set entry during one sheet opening. Each
opening retains its invoking Local profile and database generation.

## Set entry logging

Saving a Set-entry draft as completed or skipped, publishing its next-set
recommendation and optionally starting its Rest timer within the invoking
Local profile. The opening becomes obsolete when that Local profile or
database generation changes.

## Rest timer

The single active persisted wall-clock rest countdown for the current local
profile, with optional Session exercise context. Its saved deadline and label
drive the countdown and alert adapters. An elapsed deadline remains present
until the Rest timer is replaced or dismissed. Only commands owning the current
Local profile and active Rest timer write generation may schedule, cancel, or
project alerts. Wiping a guest Local profile cancels that alert and clears the
watch, the same way dismissing does. Sign-out and non-guest profile transitions
retire the outgoing Local profile's Rest timer write generation and dismiss
published alerts (including cancelling scheduled Web Push and removing this
browser's stored Web Push subscription while the outgoing session still
authorizes it) before revoking the session or switching profiles, without
deleting or permanently sealing the outgoing profile's saved rows. That
removal leaves the account's other devices subscribed. The web client clears
its subscribed state so the signed-in account registers this browser's
subscription.
