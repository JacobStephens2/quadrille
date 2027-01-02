/// The words someone agrees to before sharing their workout log, and the
/// version the server records with that agreement. Raise [logSharingVersion]
/// together with the server whenever what is sent, or why, changes.
library;

const int logSharingVersion = 1;

const String logSharingWhy =
    "Shared logs are used to measure the coach's suggestions and make them "
    'better.';

const List<String> logSharingSent = [
  'For each finished workout: how many days it came after the first one, how '
      'long it took, and whether it was before 2027. Rough dates can be worked '
      'out from this.',
  'For each exercise: its type, planned sets, reps or hold time, rest, and '
      'what it was paired with.',
  'For each completed set: weight, reps or hold time, left and right reps, '
      'effort (RPE), and when in the workout you did it.',
  "Names from Quadrille's starter list of exercises. Any other exercise is "
      'sent as "Custom 1", "Custom 2" and so on.',
];

const List<String> logSharingNeverSent = [
  'Your email address',
  'Notes of any kind',
  'Pain and partial reps',
  'Names of your workouts, templates and own exercises',
  'Calendar dates',
  'Reports of busy equipment',
];

const String logSharingKept =
    'The shared copy is stored with your account, so that it can be deleted. '
    'It is updated when you finish a workout or open the app.';

const String logSharingStopping =
    "You can stop at any time. Stopping deletes the shared copy from Quadrille's "
    'server. Totals already worked out from many people stay.';

const String logSharingOptional =
    'This is optional. Nothing else in the app changes, whether you share or '
    'not.';

const String logSharingAgreement =
    'I am 18 or older and agree to share my workout log.';

/// The request that sends [log]. Only someone's own agreement, given just
/// before, may set [agreed]; a later refresh carries no consent.
Map<String, dynamic> logSharingBody(
  Map<String, dynamic> log, {
  required bool agreed,
}) => {
  'consent': agreed ? {'version': logSharingVersion, 'adult': true} : null,
  'log': log,
};
