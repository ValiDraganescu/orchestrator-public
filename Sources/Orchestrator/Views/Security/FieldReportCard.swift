import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// Grok's field report for one CVE: the structured chips (fix, disputes,
/// mitigation, exploitation) when the JSON block parsed, the Markdown text
/// (links http/https only: it is untrusted web content), the footer with
/// age · X posts · cost, and Ask again. `compact` (the tab's detail pane)
/// shows the chips and the footer only, with "full report" expanding.
struct FieldReportCard: View {
    let cveID: String
    let state: FieldReportState
    var compact = false
    let actions: SecurityActions
    var budget: FieldReports.Budget? = nil
    @State private var showFull = false

    private var spentToday: Double { budget?.spentTodayUSD ?? 0 }
    private var dailyUSD: Double { budget?.dailyUSD ?? FieldReports.defaultDailyBudgetUSD }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            switch state {
            case .none(let reason):
                notAsked(reason)
            case .running:
                HStack(spacing: AppShellTokens.paddingS) {
                    ProgressView().controlSize(.small)
                    Text("Asking Grok what X and the web say about \(cveID)…")
                        .scaledFont(.system(size: 12)).foregroundStyle(AppShellTokens.secondaryInk)
                }
            case .ready(let report):
                ready(report)
            }
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }

    private func notAsked(_ reason: String?) -> some View {
        HStack(spacing: AppShellTokens.paddingM) {
            VStack(alignment: .leading, spacing: 2) {
                Text("No field report yet").scaledFont(.system(size: 12, weight: .medium))
                Text(reason ?? "Grok searches X and the web for what developers say about the fix, mitigations and exploitation (about \(SecurityFormatting.usd(FieldReports.estimatedCostUSD)) at low effort; \(SecurityFormatting.usd(spentToday)) of \(SecurityFormatting.usd(dailyUSD)) spent today).")
                    .scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Field report") { actions.fieldReport(cveID, false) }
                .controlSize(.small)
                .disabled(reason != nil)
        }
    }

    @ViewBuilder
    private func ready(_ report: FieldReport) -> some View {
        if let s = report.structured {
            structuredRows(s)
        } else {
            Text("Grok left out the structured block, so only its text is shown.")
                .scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
        }
        if !compact || showFull || report.structured == nil {
            SafeMarkdown(markdown: report.text)
        }
        footer(report)
    }

    private func structuredRows(_ s: FieldReport.Structured) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !s.fix.versions.isEmpty || s.fix.confirmedBy != .none {
                row(chip: fixLabel(s.fix), color: s.fix.confirmedBy == .maintainer ? .green : .orange,
                    text: s.fix.versions.isEmpty ? "no version named" : s.fix.versions.joined(separator: ", "),
                    links: SecurityLinks.safe(s.fix.links))
            }
            ForEach(Array(s.disputes.enumerated()), id: \.offset) { _, dispute in
                row(chip: "Disputed", color: .red, text: dispute.claim, links: SecurityLinks.safe([dispute.source ?? ""]))
            }
            ForEach(Array(s.mitigations.enumerated()), id: \.offset) { _, mitigation in
                row(chip: "Mitigation", color: .blue, text: mitigation, links: [])
            }
            row(chip: "Exploitation", color: s.exploitation.inTheWild == .reported ? .red : .secondary,
                text: exploitationText(s.exploitation), links: [])
            if compact, !s.summary.isEmpty {
                Text(s.summary).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(chip: String, color: Color, text: String, links: [URL]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
            Chip(label: chip, color: color, size: .compact)
                .frame(width: 92, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).scaledFont(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                if !links.isEmpty { FlowLinks(urls: links) }
            }
        }
    }

    private func fixLabel(_ fix: FieldReport.Fix) -> String {
        switch fix.confirmedBy {
        case .maintainer: return "Fix confirmed"
        case .thirdParty: return "Fix claimed"
        case .none: return "Fix"
        }
    }

    private func exploitationText(_ e: FieldReport.Exploitation) -> String {
        var parts: [String] = [e.poc ? "public PoC" : "no public PoC found"]
        switch e.inTheWild {
        case .reported: parts.append("in-the-wild reports")
        case .none: parts.append("no in-the-wild reports")
        case .unknown: parts.append("in the wild: unknown")
        }
        return parts.joined(separator: " · ")
    }

    private func footer(_ report: FieldReport) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Text(footerText(report)).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
            if compact, report.structured != nil {
                Button(showFull ? "hide full report" : "full report") { showFull.toggle() }
                    .buttonStyle(.link).controlSize(.small)
            }
            Spacer()
            Button("Ask again") { actions.fieldReport(cveID, true) }
                .controlSize(.small)
                .help("Run Grok again (about \(SecurityFormatting.usd(FieldReports.estimatedCostUSD)); \(SecurityFormatting.usd(spentToday)) of \(SecurityFormatting.usd(dailyUSD)) spent today)")
        }
    }

    private func footerText(_ report: FieldReport) -> String {
        var parts = [SecurityFormatting.ago(report.createdAt)]
        parts.append("\(report.xPostCount) X post\(report.xPostCount == 1 ? "" : "s")")
        if let cost = report.costUSD { parts.append(SecurityFormatting.usd(cost)) }
        return parts.joined(separator: " · ")
    }
}

/// Paragraph-by-paragraph inline Markdown whose links are kept only when
/// they are http/https (`SecurityLinks.safe`): everything else renders as
/// plain text. For untrusted text (field reports, CVE descriptions).
struct SafeMarkdown: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                Text(attributed(block))
                    .scaledFont(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var blocks: [String] {
        var out: [String] = []
        var current: [String] = []
        var inFence = false
        for line in markdown.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            // The fenced json block is the structured part; it is never shown as text.
            if t.hasPrefix("```") { inFence.toggle(); continue }
            if inFence { continue }
            if t.isEmpty {
                if !current.isEmpty { out.append(current.joined(separator: " ")); current = [] }
            } else if t.hasPrefix("- ") || t.hasPrefix("* ") || (t.first?.isNumber == true && t.contains(". ")) {
                if !current.isEmpty { out.append(current.joined(separator: " ")); current = [] }
                out.append(t)
            } else {
                current.append(t.hasPrefix("#") ? t.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces) : t)
            }
        }
        if !current.isEmpty { out.append(current.joined(separator: " ")) }
        return out
    }

    private func attributed(_ block: String) -> AttributedString {
        var text = block
        if text.hasPrefix("- ") || text.hasPrefix("* ") { text = "•  " + text.dropFirst(2) }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var attributed = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in attributed.runs {
            guard let link = run.link else { continue }
            if SecurityLinks.safe(link.absoluteString) == nil {
                attributed[run.range].link = nil
            }
        }
        return attributed
    }
}

#Preview("Field report") {
    VStack(spacing: 16) {
        FieldReportCard(cveID: "CVE-2026-10421", state: .ready(SecurityMockData.fieldReport), compact: true, actions: .noop)
        FieldReportCard(cveID: "CVE-2026-10421", state: .ready(SecurityMockData.fieldReport), actions: .noop)
        FieldReportCard(cveID: "CVE-2026-11402", state: .none(reason: nil), actions: .noop, budget: FieldReports.Budget(spentTodayUSD: 0.69))
        FieldReportCard(cveID: "CVE-2026-11402", state: .running, actions: .noop)
    }
    .padding()
    .frame(width: 520)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
