# Agent access covers synced workouts

Quadrille keeps the authoritative workout log on each device, so an agent
can only see the workout rows that have reached Account sync. The HTTP API
exposes workout actions and their results, including history, personal
records and next-set recommendations, without requiring the agent to
reconstruct the app's calculations. Guest profiles, device preferences,
backup restoration, rest alerts and watch controls stay on the device.
