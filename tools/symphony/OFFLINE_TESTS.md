# Offline tests for Symphony adapter tickets

A normal Symphony launch builds the pinned test dependencies alongside the
trusted runtime. The generated workflow tells adapter/test-source workers
which trusted `test-ticket` command to run from their ticket root. A passing
offline run satisfies an acceptance criterion that names
`tools/symphony/run --test` for the same adapter suite.

The helper uses a fresh directory under the ticket checkout, copies the
trusted runtime and its test dependencies, and overlays only the adapter and
test inputs it supports. It does not run the ticket's launcher or patch
installer, change shared caches, or fetch dependencies. It runs Mix in a
dedicated macOS sandbox with a clean environment, no network, no reads of
the rest of the user's home, and writes limited to its temporary directory
plus the specific Xcode tool lookup cache used by Apple's Git shim.
The directory is removed when the helper exits. The expected warning about
Mix's TCP event subscription does not prevent tests from running.

Changes to the upstream pin, patch installer, dependency setup, and actual
launcher behavior need their own host-side verification. If test dependency
preparation fails, Symphony can still run ordinary tickets, but the offline
adapter check isn't available until a later trusted launch succeeds.

To retry a blocked adapter ticket after installing this update, restart
Symphony from the updated main checkout, then move the ticket back to
**Ready**. Confirm the worker's test result and linked PR as usual.
