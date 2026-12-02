// Runs when the test bundle is loaded, before any test: every test process
// persists under its own Application Support namespace, never the live
// `Orchestrator` tree, whatever test runs first and whether or not it
// calls `TestNamespaceIsolation.activate()`.
//
// Why a load-time hook: with one process per test class (`make gate`,
// `swift test --parallel`, `swift test --filter`), a class that touches a
// persistence path without activating the isolation used to be safe only
// because an earlier test in the same process had activated it.
//
// The fast runner (scripts/test-fast.py) sets the variable itself, one
// namespace per worker, so processes running at the same time never share
// state.json, sockets or files; that value is kept.
#include <stdlib.h>

__attribute__((constructor))
static void orchestrator_tests_isolate(void) {
    setenv("ORCHESTRATOR_APP_SUPPORT_NAMESPACE", "OrchestratorCoreTests", 0);
}
