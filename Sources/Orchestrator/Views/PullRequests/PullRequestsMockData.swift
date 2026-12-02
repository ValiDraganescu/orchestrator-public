import Foundation
import OrchestratorCore
import OrchestratorShared
import OrchestratorPullRequests

/// Sample data from the design boards, for the SwiftUI previews only.
/// Nothing here reaches the running tab: the views take their data as
/// parameters and the screen hands them the store's.
enum PullRequestsMockData {
    static let projectID = UUID(uuidString: "00000000-0000-0000-0000-00000000A11C")!
    static let remote = GitHubRemote(owner: "acme-corp", repo: "bookings-api")
    static let now = Date(timeIntervalSince1970: 1_792_141_800)

    static let open: [PullRequestSummary] = [
        PullRequestSummary(
            number: 198, title: "feat(vouchers): spend and give back GiftBox vouchers on voucher events",
            author: "octocat", headRef: "feat/voucher-events", baseRef: "main", headSHA: "a1b2c3d4e5f6a7b8",
            isDraft: false, state: .open, additions: 412, deletions: 38, changedFiles: 6,
            createdAt: now.addingTimeInterval(-2 * 3600), updatedAt: now.addingTimeInterval(-1800),
            url: "https://github.com/acme-corp/bookings-api/pull/198", checks: .passing(total: 4)),
        PullRequestSummary(
            number: 197, title: "feat(loyalty): browse the partner SFTP folder from the Reports page",
            author: "ValiDraganescu", headRef: "feat/sftp-browser", baseRef: "main", headSHA: "b2c3d4e5f6a7b8c9",
            isDraft: false, state: .open, additions: 1204, deletions: 96, changedFiles: 19,
            createdAt: now.addingTimeInterval(-86_400), updatedAt: now.addingTimeInterval(-3600),
            url: "https://github.com/acme-corp/bookings-api/pull/197", checks: .pending(done: 2, total: 4)),
        PullRequestSummary(
            number: 196, title: "feat(vouchers): apply the voucher spec to the reserve code action",
            author: "octocat", headRef: "feat/reserve-code-spec", baseRef: "main", headSHA: "c3d4e5f6a7b8c9d0",
            isDraft: false, state: .open, additions: 88, deletions: 41, changedFiles: 4,
            createdAt: now.addingTimeInterval(-86_400 - 7200), updatedAt: now.addingTimeInterval(-7200),
            url: "https://github.com/acme-corp/bookings-api/pull/196", checks: .failing(failed: 1, total: 4)),
    ]

    static let merged: [PullRequestSummary] = [
        PullRequestSummary(
            number: 195, title: "fix(reports): round voucher totals the same way as the ledger",
            author: "octocat", headRef: "fix/report-rounding", baseRef: "main", headSHA: "d4e5f6a7b8c9d0e1",
            isDraft: false, state: .merged, additions: 19, deletions: 7, changedFiles: 2,
            createdAt: now.addingTimeInterval(-3 * 86_400), updatedAt: now.addingTimeInterval(-3 * 86_400),
            mergedAt: now.addingTimeInterval(-3 * 86_400),
            url: "https://github.com/acme-corp/bookings-api/pull/195", checks: .passing(total: 4)),
        PullRequestSummary(
            number: 194, title: "chore(ci): cache pnpm store between jobs",
            author: "ValiDraganescu", headRef: "chore/pnpm-cache", baseRef: "main", headSHA: "e5f6a7b8c9d0e1f2",
            isDraft: false, state: .merged, additions: 11, deletions: 3, changedFiles: 1,
            createdAt: now.addingTimeInterval(-4 * 86_400), updatedAt: now.addingTimeInterval(-4 * 86_400),
            mergedAt: now.addingTimeInterval(-4 * 86_400),
            url: "https://github.com/acme-corp/bookings-api/pull/194", checks: .passing(total: 4)),
    ]

    static let body = """
    ## Summary
    Listen to `voucher.spent` and `voucher.refunded` from GiftBox and mirror them onto the booking's voucher balance.

    ## Motivation
    Partners asked for the balance to follow their events instead of the nightly import.

    ## Changes
    - New webhook handler `handleVoucherEvent`
    - Ledger `giveBack()` for refunds
    - Dedupe table for replayed events

    ## How to Test
    1. Set `GIFTBOX_WEBHOOK_SECRET`
    2. Replay the fixture events in `test/vouchers/fixtures`

    ## Risk
    Touches the voucher ledger and the GiftBox webhook handler. A double-processed event would debit twice. Rollback: revert, events replay from the partner queue.
    """

    static let files: [PullRequestFile] = [
        PullRequestFile(path: "src/vouchers/webhooks/giftbox.ts", additions: 96, deletions: 12, status: "modified"),
        PullRequestFile(path: "src/vouchers/ledger.ts", additions: 140, deletions: 9, status: "modified"),
        PullRequestFile(path: "src/vouchers/types.ts", additions: 22, deletions: 0, status: "modified"),
        PullRequestFile(path: "src/vouchers/dedupe.ts", additions: 41, deletions: 0, status: "added"),
        PullRequestFile(path: "test/vouchers/events.test.ts", additions: 96, deletions: 0, status: "added"),
        PullRequestFile(path: "src/partner-events.ts", additions: 17, deletions: 8, status: "modified"),
    ]

    static let detail = PullRequestDetail(
        summary: open[0], body: body, commitCount: 3,
        checks: [
            PullRequestCheck(name: "tested", status: .success, durationSeconds: 102),
            PullRequestCheck(name: "test", status: .success, durationSeconds: 190),
            PullRequestCheck(name: "static", status: .success, durationSeconds: 58),
            PullRequestCheck(name: "fd", status: .success, durationSeconds: 22),
        ],
        files: files)

    static let reviewID = "review-198"

    static let review = ReviewRecord(
        id: reviewID, projectID: projectID, remote: remote, number: 198, headSHA: "a1b2c3d4e5f6a7b8", baseRef: "main",
        worktreePath: "/Users/me/git/acme/bookings_api-worktrees/pr-198", branch: "pr-198",
        sessionID: UUID(), engine: .claude, agent: "orc-pr-reviewer", model: "fable", effort: "medium",
        suggestedVerdict: .requestChanges, verdict: nil,
        summary: """
        Thanks, the event handling reads well and the tests cover the happy path.

        Two things need to change before merge:

        1. The ledger row is written before the dedupe check (giftbox.ts:84), so a replayed `voucher.spent` debits twice.
        2. `giveBack()` errors are swallowed with a 200 (giftbox.ts:89), so a failed refund leaves the balance moved and nobody retries.

        Smaller points inline.
        """,
        editedSummary: nil, status: .active, createdAt: now.addingTimeInterval(-600), updatedAt: now.addingTimeInterval(-10))

    static let findings: [Finding] = [
        Finding(id: "f1", reviewID: reviewID, severity: .blocking, title: "Ledger written before the dedupe check",
                path: "src/vouchers/webhooks/giftbox.ts", line: 84,
                body: "The dedupe check on :85 runs after this write, and router.ts:12 has no dedupe middleware, so a replayed event debits twice. Move the `dedupe()` call above the write (or make it part of the same transaction).",
                evidence: "router.ts:12 lists [auth, parseJson]", origin: .reviewer),
        Finding(id: "f2", reviewID: reviewID, severity: .blocking, title: "giveBack() swallows the ledger error and still answers 200",
                path: "src/vouchers/webhooks/giftbox.ts", line: 89,
                body: "`giveBack()` can throw after the ledger row at :84 is already written. The catch answers 200, so the partner never retries and the refund is lost silently.",
                editedBody: "If `giveBack()` throws, the ledger row from :84 is already committed and this catch still returns 200, so the partner never retries and the refund is lost silently. Let the error propagate (the partner replays the event) or make the two writes one transaction.",
                origin: .discussion),
        Finding(id: "f3", reviewID: reviewID, severity: .shouldFix, title: "voucher-summary sums ledger.amount in cents and euros",
                path: "src/reports/voucher-summary.ts", line: 31,
                body: "New ledger rows carry `amount` in cents; this report still treats it as euros.", origin: .reviewer),
        Finding(id: "f4", reviewID: reviewID, severity: .shouldFix, title: "Refund path never checks the voucher is still open",
                path: "src/vouchers/ledger.ts", line: 142, body: "A closed voucher can be refunded into a negative balance.", origin: .reviewer),
        Finding(id: "f5", reviewID: reviewID, severity: .shouldFix, title: "No test for a replayed voucher.spent event",
                path: "test/vouchers/events.test.ts", line: 1, body: "The Risk section names this case; the suite never replays an event.", origin: .reviewer),
        Finding(id: "f6", reviewID: reviewID, severity: .nit, title: "Event type union duplicates the one in partner-events.ts",
                path: "src/vouchers/types.ts", line: 8, body: "Import `PartnerEventType` instead.", origin: .reviewer),
        Finding(id: "f7", reviewID: reviewID, severity: .nit, title: "Log line says \"refund\" for a give-back",
                path: "src/vouchers/ledger.ts", line: 150, body: "Say give-back, the ledger uses that word everywhere else.", origin: .reviewer, included: false),
        Finding(id: "f8", reviewID: reviewID, severity: .nit, title: "PR body \"How to Test\" still names the old env var",
                path: nil, line: nil, body: "`GIFTBOX_WEBHOOK_SECRET` was renamed in #190.", origin: .byOperator, included: false),
    ]

    static let diff = FileDiff(path: "src/vouchers/webhooks/giftbox.ts", hunks: [
        FileDiff.Hunk(header: "@@ -72,10 +78,26 @@ export async function handleVoucherEvent(req, res)", lines: [
            .init(kind: .context, oldNumber: 72, newNumber: 78, text: "  const event = parseVoucherEvent(req.body);"),
            .init(kind: .context, oldNumber: 73, newNumber: 79, text: "  const booking = await bookings.byVoucher(event.voucherId);"),
            .init(kind: .removed, oldNumber: 74, newNumber: nil, text: "  await ledger.record(booking.id, event);"),
            .init(kind: .added, oldNumber: nil, newNumber: 80, text: "  if (!booking) return res.status(404).end();"),
            .init(kind: .added, oldNumber: nil, newNumber: 81, text: ""),
            .init(kind: .added, oldNumber: nil, newNumber: 82, text: "  const amount = event.type === \"voucher.spent\" ? -event.amount : event.amount;"),
            .init(kind: .added, oldNumber: nil, newNumber: 83, text: "  // write first so the partner sees the balance change immediately"),
            .init(kind: .added, oldNumber: nil, newNumber: 84, text: "  await ledger.record(booking.id, { ...event, amount });"),
            .init(kind: .added, oldNumber: nil, newNumber: 85, text: "  if (await dedupe(event.id)) return res.status(200).end();"),
            .init(kind: .added, oldNumber: nil, newNumber: 86, text: ""),
            .init(kind: .added, oldNumber: nil, newNumber: 87, text: "  if (event.type === \"voucher.refunded\") {"),
            .init(kind: .added, oldNumber: nil, newNumber: 88, text: "    try {"),
            .init(kind: .added, oldNumber: nil, newNumber: 89, text: "      await ledger.giveBack(booking.id, event.voucherId, amount);"),
            .init(kind: .added, oldNumber: nil, newNumber: 90, text: "    } catch (err) {"),
            .init(kind: .added, oldNumber: nil, newNumber: 91, text: "      log.warn(\"giveBack failed\", { err }); // partner retries otherwise"),
            .init(kind: .added, oldNumber: nil, newNumber: 92, text: "    }"),
            .init(kind: .added, oldNumber: nil, newNumber: 93, text: "  }"),
            .init(kind: .context, oldNumber: 75, newNumber: 94, text: "  return res.status(200).end();"),
            .init(kind: .context, oldNumber: 76, newNumber: 95, text: "}"),
        ]),
    ])

    @MainActor
    static func workspaceModel() -> ReviewWorkspaceModel {
        let model = ReviewWorkspaceModel(reviewID: reviewID)
        model.seed(files: files, diffs: [diff])
        return model
    }

    /// A store with nothing in it: previews of the store-backed containers
    /// show their empty / stub states.
    @MainActor
    static func emptyStore() -> PullRequestStore {
        PullRequestStore(databasePath: NSTemporaryDirectory() + "pull-requests-preview.sqlite")
    }
}
