# Offline tests for Symphony adapter tickets

A trusted Symphony launch prepares pinned test dependencies. Workers editing
adapter/test sources do the normal coding handoff and leave the pinned suite
pending. Before pushing, the **host** launches the fixed offline verifier
outside the worker's sandbox, so macOS never needs to nest Seatbelt sandboxes.
The candidate tests still execute in their own sandbox, not with host access.

The verifier copies the trusted runtime to a disposable ticket directory and
overlays the required adapter and test inputs. Missing files fail verification;
the trusted baseline cannot replace a deleted candidate file. The verifier does
not run the ticket's launcher or installer. Mix runs with a clean environment,
no network, no reads of the rest of the user's home, and writes limited to the
temporary directory and Apple's source-tool lookup cache. The scratch directory
is removed on exit. A passing run satisfies the adapter acceptance check that
names `tools/symphony/run --test`.

Changes to the upstream pin, patch installer, dependency setup, or launcher
need separate human verification. If pinned dependencies could not be staged,
the runner can continue ordinary tasks but will not publish adapter changes.

To retry #47 after merging, pull main, restart Symphony, and move the issue to
**Ready**. The host runs the offline suite automatically before opening the PR.
