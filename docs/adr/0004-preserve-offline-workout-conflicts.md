# Keep both versions of a conflicting workout record

The cloud revision can protect an agent from stale writes only after a
device uploads its edits. When a device and the account have independently
changed the same record, preserve both versions for the owner to compare
instead of deciding by timestamp. Keep syncing unrelated records so one
disputed set cannot hold up the rest of a workout.
