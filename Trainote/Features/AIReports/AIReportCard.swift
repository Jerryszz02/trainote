import SwiftUI

/// Read-only card. Applying candidates, changing goals, and navigation remain F's responsibility.
struct AIReportCard: View {
  let content: AIReportContent
  var isHistory = false
  var now = Date.now
  var savedComment: [String]?
  var factLabel: (MetricFact) -> String = { _ in L10n.text("health.aireportcard.recorded.metric.db09dd") }
  var onDetails: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label(sourceLabel, systemImage: "text.document")
          .font(.headline)
        Spacer()
        if isHistory { Text(L10n.text("health.aireportcard.history.19e0e3")).font(.caption).foregroundStyle(.secondary) }
        else if content.isExpired(at: now) { Text(L10n.text("health.aireportcard.needs.update.30e81c")).font(.caption).foregroundStyle(.secondary) }
      }
      let review = ReviewCopy(input: content.input)
      Text(review.available ? review.lead : ReportPresentation.summary(content.report))
      if content.report.model == OnDeviceReportPolicy.model {
        Text(L10n.text("localAI.report.source"))
          .font(.caption).foregroundStyle(.secondary)
          .accessibilityIdentifier("reports.source.onDevice")
      }
      if review.available {
        ForEach(Array(review.rows.enumerated()), id: \.offset) { _, row in
          Text(row).font(.subheadline)
        }
        if !review.factsOnly && !isHistory {
          if review.weekly && !content.report.recommendations.isEmpty {
            Text(L10n.text("review.next")).font(.headline)
          }
          ForEach(Array(content.report.recommendations.prefix(3).enumerated()), id: \.offset) { _, item in
            Text(review.action(item)).font(.subheadline)
          }
          if let keys = content.report.coach ?? savedComment, WeeklyCoach.valid(keys, input: content.input) {
            Text(L10n.text(savedComment == nil ? "review.coach" : "review.savedComment")).font(.headline)
            Text(keys.map { L10n.text($0) }.joined(separator: " ")).font(.subheadline)
          }
        }
      } else {
        ForEach(Array(content.report.observations.enumerated()), id: \.offset) { _, observation in
          VStack(alignment: .leading, spacing: 4) {
            if let fact = content.input.facts.first(where: { observation.evidenceIDs.contains($0.id) }) {
              Text(factLabel(fact)).font(.subheadline.weight(.medium))
            }
            Text(ReportPresentation.supports(content.report)
              ? ReportPresentation.display(observation, facts: content.input.facts) : observation.text)
              .font(.subheadline).foregroundStyle(.secondary)
          }
        }
        ForEach(Array(content.report.recommendations.enumerated()), id: \.offset) { _, recommendation in
          Text(ReportPresentation.supports(content.report)
            ? ReportPresentation.recommendation(recommendation.text) : recommendation.text).font(.subheadline)
        }
      }
      Button(L10n.text("health.aireportcard.view.evidence.and.details.1d9ddc"), action: onDetails).font(.subheadline)
      Text(L10n.text("health.aireportcard.valid.until.9dc24f", String(content.report.validUntil.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale)))))
        .font(.caption).foregroundStyle(.secondary)
    }
    .padding()
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    .accessibilityElement(children: .contain)
  }

  private var sourceLabel: String {
    if content.report.isLocalFallback { return L10n.text("health.aireportcard.basic.report.9a5716") }
    if content.report.model == OnDeviceReportPolicy.model { return L10n.text("localAI.report.title") }
    return L10n.text("health.aireportcard.ai.reports.9885c1")
  }
}
