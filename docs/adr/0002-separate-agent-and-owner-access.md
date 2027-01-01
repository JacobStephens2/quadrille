# Separate agent access from owner sign-in

An agent with a normal login session could delete the account or replace
workout data through raw sync. Only verified owners signed in to Settings
can issue and revoke API tokens. Each token grants Read only by default,
Edit workouts, or Edit plus delete through the workout API, leaving account
management, raw sync and push subscriptions with the owner.
