# Check the cloud revision before an agent changes a workout

An agent can read a workout just before a phone uploads a new set. Each
agent write must identify the account revision it read, even though this
means an unrelated upload can require a fresh read. After authenticating
the caller, check for an identical retry before checking the revision so
a lost response never causes a second workout to start.
