import SwiftUI

// MARK: - Mock model

/// Selection in the Passwords tab's left sidebar. Drives both the
/// entry list (middle column) and the detail / dashboard (right
/// column).
enum VaultSidebarSelection: Hashable {
    case all
    case favorites
    case recentlyUsed
    case tag(MockTag.ID)
    /// Entries shared with any project ("Shared with projects", `VaultShares`).
    case sharedWithProjects
    /// Entries shared with one project.
    case sharedWithProject(UUID)
    /// Passwords ▸ Age: age keys, saved recipients, encrypt / decrypt files.
    case age
}

struct MockTag: Identifiable, Hashable {
    let id: String
    let name: String
    let color: Color
    let count: Int
}

struct MockPasswordEntry: Identifiable, Hashable {
    let id: String
    let title: String
    let username: String
    let url: String
    let domain: String
    /// Letter badge color, derived from domain so similar entries
    /// cluster visually (e.g. multiple AWS accounts).
    let accent: Color
    let hasTOTP: Bool
    let strength: Strength
    let tags: [String]
    let updatedDaysAgo: Int
    let issues: [Issue]
    let attachmentCount: Int
    let notes: String?

    enum Strength: String { case strong, medium, weak }
    enum Issue: Hashable {
        case weak
        case reused
        case noTOTP
        case breached
    }
}

enum PasswordVaultMock {
    static let tags: [MockTag] = [
        MockTag(id: "personal", name: "Personal", color: .blue, count: 14),
        MockTag(id: "work", name: "Work", color: .orange, count: 21),
        MockTag(id: "servers", name: "Servers", color: .teal, count: 6),
        MockTag(id: "banking", name: "Banking", color: .green, count: 5),
        MockTag(id: "social", name: "Social", color: .pink, count: 9)
    ]

    static let entries: [MockPasswordEntry] = [
        MockPasswordEntry(id: "github", title: "GitHub", username: "valentindraganescu", url: "https://github.com/login", domain: "github.com", accent: Color(red: 0.16, green: 0.16, blue: 0.18), hasTOTP: true, strength: .strong, tags: ["work"], updatedDaysAgo: 12, issues: [], attachmentCount: 0, notes: "Org owner; 2FA via TOTP."),
        MockPasswordEntry(id: "aws-prod", title: "AWS \u{00B7} prod", username: "vali@example.com", url: "https://signin.aws.amazon.com", domain: "aws.amazon.com", accent: Color(red: 0.95, green: 0.55, blue: 0.05), hasTOTP: true, strength: .strong, tags: ["work", "servers"], updatedDaysAgo: 2, issues: [], attachmentCount: 1, notes: "Root account. MFA required for all sign-ins."),
        MockPasswordEntry(id: "aws-staging", title: "AWS \u{00B7} staging", username: "vali@example.com", url: "https://signin.aws.amazon.com", domain: "aws.amazon.com", accent: Color(red: 0.95, green: 0.55, blue: 0.05), hasTOTP: true, strength: .strong, tags: ["work", "servers"], updatedDaysAgo: 31, issues: [], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "linear", title: "Linear", username: "vali@example.com", url: "https://linear.app", domain: "linear.app", accent: Color(red: 0.36, green: 0.40, blue: 0.95), hasTOTP: false, strength: .medium, tags: ["work"], updatedDaysAgo: 90, issues: [.noTOTP], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "stripe", title: "Stripe", username: "billing@example.com", url: "https://dashboard.stripe.com", domain: "stripe.com", accent: Color(red: 0.40, green: 0.30, blue: 0.95), hasTOTP: true, strength: .strong, tags: ["work", "banking"], updatedDaysAgo: 7, issues: [], attachmentCount: 2, notes: "API keys live in attachments."),
        MockPasswordEntry(id: "openai", title: "OpenAI Platform", username: "vali@example.com", url: "https://platform.openai.com", domain: "openai.com", accent: Color(red: 0.10, green: 0.65, blue: 0.55), hasTOTP: true, strength: .strong, tags: ["work"], updatedDaysAgo: 18, issues: [], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "anthropic", title: "Anthropic Console", username: "vali@example.com", url: "https://console.anthropic.com", domain: "anthropic.com", accent: Color(red: 0.85, green: 0.50, blue: 0.30), hasTOTP: true, strength: .strong, tags: ["work"], updatedDaysAgo: 4, issues: [], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "vercel", title: "Vercel", username: "vali@example.com", url: "https://vercel.com", domain: "vercel.com", accent: Color(red: 0.10, green: 0.10, blue: 0.10), hasTOTP: false, strength: .strong, tags: ["work", "servers"], updatedDaysAgo: 21, issues: [.noTOTP], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "twitter", title: "X (Twitter)", username: "@valentin", url: "https://x.com", domain: "x.com", accent: Color(red: 0.10, green: 0.10, blue: 0.10), hasTOTP: false, strength: .weak, tags: ["personal", "social"], updatedDaysAgo: 412, issues: [.weak, .noTOTP, .breached], attachmentCount: 0, notes: "Migrate to a stronger password."),
        MockPasswordEntry(id: "hetzner", title: "Hetzner Cloud", username: "vali@example.com", url: "https://accounts.hetzner.com", domain: "hetzner.com", accent: Color(red: 0.85, green: 0.10, blue: 0.10), hasTOTP: true, strength: .strong, tags: ["servers"], updatedDaysAgo: 14, issues: [], attachmentCount: 1, notes: nil),
        MockPasswordEntry(id: "wise", title: "Wise", username: "vali@example.com", url: "https://wise.com", domain: "wise.com", accent: Color(red: 0.10, green: 0.85, blue: 0.55), hasTOTP: true, strength: .strong, tags: ["banking", "personal"], updatedDaysAgo: 5, issues: [], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "revolut-old", title: "Revolut (old)", username: "vali@example.com", url: "https://revolut.com", domain: "revolut.com", accent: Color(red: 0.10, green: 0.10, blue: 0.10), hasTOTP: false, strength: .medium, tags: ["banking", "personal"], updatedDaysAgo: 220, issues: [.reused, .noTOTP], attachmentCount: 0, notes: "Reused with old email account.")
    ]

    static var recentlyUsedIDs: [MockPasswordEntry.ID] {
        ["aws-prod", "anthropic", "stripe", "github", "wise"]
    }

    static var favoriteIDs: [MockPasswordEntry.ID] {
        ["github", "anthropic", "stripe", "aws-prod"]
    }
}
