import SwiftUI
import LimitBarCore

// Shared by the Claude and Codex sections of the Rate Limit tab so both
// providers' percentage-based windows render identically.
struct PercentRateLimitRowView: View {
    let label: String
    let percentUsed: Double
    let severity: ClaudeRateLimitSeverity
    let resetsAt: Date?
    let isActive: Bool
    let insight: QuotaInsightState?
    let anomaly: QuotaAnomalyState?
    let insightsStorageAvailable: Bool
    var showsAnalysis = true

    var body: some View {
        if showsAnalysis { card } else { CompactLimitRow(label: label, percentUsed: percentUsed, color: usageColor, resetsAt: resetsAt, isActive: isActive) }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                if isActive {
                    Text("Active")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.blue.opacity(0.14), in: Capsule())
                }
                Spacer()
                Text("\(Int(max(0, 100 - percentUsed).rounded(.down)))% left")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(usageColor)
            }

            ProgressView(value: LimitBarFill.remainingFraction(percentUsed: percentUsed))
                .tint(usageColor)

            HStack {
                Text(PercentRateLimitPresentation.percentageUsed(percentUsed))
                Spacer()
                if let resetsAt {
                    Text("Resets \(RateLimitTimeFormatting.remainingText(now: Date(), resetsAt: resetsAt))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if showsAnalysis {
                insightText
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if let anomaly {
                    Text(PercentRateLimitPresentation.anomalyDisclosure(anomaly))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("quota-anomaly-disclosure")
                }
            }
        }
        .padding(12)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var insightText: some View {
        if !insightsStorageAvailable {
            Text("Quota insights unavailable: local storage could not be opened.")
                .foregroundStyle(.orange)
        } else if resetsAt == nil {
            Text("Quota insights unavailable: an exact reported reset is required.")
        } else if let insight {
            switch insight {
            case let .unavailable(finding):
                VStack(alignment: .leading, spacing: 2) {
                    Text("Measured: \(finding.measuredObservationCount) observations over \(duration(finding.measuredSpan)).")
                    Text(PercentRateLimitPresentation.methodDisclosure(insight))
                        .accessibilityIdentifier("quota-insight-method")
                        .accessibilityLabel(PercentRateLimitPresentation.methodDisclosure(insight))
                        .accessibilityValue(PercentRateLimitPresentation.methodDisclosure(insight))
                }
            case let .qualified(finding):
                VStack(alignment: .leading, spacing: 2) {
                    Text("Measured: \(finding.measuredObservationCount) observations over \(duration(finding.measuredSpan)).")
                    Text(PercentRateLimitPresentation.methodDisclosure(insight))
                        .accessibilityIdentifier("quota-insight-method")
                        .accessibilityLabel(PercentRateLimitPresentation.methodDisclosure(insight))
                        .accessibilityValue(PercentRateLimitPresentation.methodDisclosure(insight))
                    Text(calculatedText(finding))
                }
            }
        } else {
            Text("Measured: collecting observations. Calculated findings unavailable.")
        }
    }

    private func calculatedText(_ finding: QualifiedQuotaInsight) -> String {
        let burn = finding.calculatedBurnPercentPerHour
        let range = PercentRateLimitPresentation.burnRange(burn)
        guard let exhaustion = finding.calculatedExhaustionRange else {
            return "Calculated: recent burn \(range); exhaustion not projected before reset."
        }
        return "Calculated: recent burn \(range); exhaustion range \(PercentRateLimitPresentation.exhaustionRange(exhaustion))."
    }

    private func duration(_ interval: TimeInterval) -> String {
        let minutes = max(0, Int(interval / 60))
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    private var usageColor: Color { LimitColor.forUsed(percentUsed, severity: severity) }
}

/// Same thresholds as the full cards: yellow from 70% used, red from 90%.
enum LimitColor {
    static func forUsed(_ percentUsed: Double, severity: ClaudeRateLimitSeverity = .unknown) -> Color {
        if severity == .exceeded || percentUsed >= 90 { return .red }
        if severity == .warning || percentUsed >= 70 { return .yellow }
        return .green
    }
}

/// One thin line per limit for the menu-bar popover: label, bar, amount left, reset.
struct CompactLimitRow: View {
    let label: String
    let percentUsed: Double
    let color: Color
    let resetsAt: Date?
    var isActive = false

    private var percentLeft: Int { Int(max(0, 100 - percentUsed).rounded(.down)) }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Text(label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary.opacity(0.85))
                if isActive {
                    Circle().fill(.blue).frame(width: 5, height: 5)
                        .accessibilityLabel("Active")
                }
            }
            .frame(width: 128, alignment: .leading)
            .help(label)

            CompactLimitBar(fraction: LimitBarFill.remainingFraction(percentUsed: percentUsed), color: color)

            Text("\(percentLeft)% left")
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 66, alignment: .trailing)

            Text(resetsAt.map { Self.shortReset(now: Date(), resetsAt: $0) } ?? "")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 50, alignment: .trailing)
                .help(resetsAt.map { "Resets \(RateLimitTimeFormatting.remainingText(now: Date(), resetsAt: $0))" } ?? "")
        }
        .font(.system(size: 12))
        .frame(height: 22)
    }

    /// "3h 10m" under a day, "2d 4h" beyond. The full time is in the tooltip.
    static func shortReset(now: Date, resetsAt: Date) -> String {
        let seconds = resetsAt.timeIntervalSince(now)
        guard seconds >= 24 * 3600 else { return RateLimitTimeFormatting.remainingText(now: now, resetsAt: resetsAt) }
        let hours = Int(seconds / 3600)
        return hours % 24 == 0 ? "\(hours / 24)d" : "\(hours / 24)d \(hours % 24)h"
    }
}

struct CompactLimitBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.18))
                Capsule().fill(color).frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// Provider name on the left, plan or account on the right, with optional controls.
struct CompactSectionHeader<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            trailing()
        }
        .padding(.bottom, 2)
    }
}

extension CompactSectionHeader where Trailing == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

enum PercentRateLimitPresentation {
    static func percentageUsed(_ percentage: Double) -> String {
        "Measured: \(Int(percentage.rounded()))% used"
    }

    static func methodDisclosure(_ insight: QuotaInsightState) -> String {
        switch insight {
        case let .qualified(finding):
            "Calculated \(finding.forecastMethod.rawValue) qualified; provider weighting is unknown."
        case let .unavailable(finding):
            "Calculated \(finding.forecastMethod.rawValue) unavailable: \(finding.reason.displayText.lowercased())."
        }
    }

    static func anomalyDisclosure(_ state: QuotaAnomalyState) -> String {
        switch state {
        case let .finding(finding):
            return "Calculated anomaly qualified using \(finding.metadata.method.rawValue). \(limitationDisclosure(finding.metadata.limitations))"
        case let .noFinding(finding):
            return "Calculated anomaly check qualified using \(finding.metadata.method.rawValue); no anomaly found. \(limitationDisclosure(finding.metadata.limitations))"
        case let .observedZero(finding):
            return "Calculated anomaly check qualified using \(finding.metadata.method.rawValue); Observed Zero. \(limitationDisclosure(finding.metadata.limitations))"
        case let .unavailable(finding):
            return "Anomaly analysis unavailable using \(finding.metadata.method.rawValue): \(finding.reason.rawValue). \(limitationDisclosure(finding.metadata.limitations))"
        }
    }

    static func burnRange(_ range: QuotaInsightRange) -> String {
        "\(burnBound(range.lower))-\(burnBound(range.upper))% per hour"
    }

    static func exhaustionRange(
        _ range: ClosedRange<Date>,
        calendar: Calendar = .current,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        if calendar.isDate(range.lowerBound, inSameDayAs: range.upperBound) {
            formatter.dateFormat = "h:mm a"
        } else {
            formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        }
        return "\(formatter.string(from: range.lowerBound))-\(formatter.string(from: range.upperBound))"
    }

    private static func burnBound(_ value: Double) -> String {
        if value > 0, value < 0.005 { return "<0.01" }
        return value < 1 ? String(format: "%.2f", value) : String(format: "%.1f", value)
    }

    private static func limitationDisclosure(_ limitations: [QuotaAnomalyLimitation]) -> String {
        guard !limitations.isEmpty else { return "No recorded limitations." }
        let labels = limitations.map { limitation in
            switch limitation {
            case .providerWeightingUnknown: "Provider weighting unknown"
            case .noCausalAttribution: "No causal attribution"
            case .syntheticFixtureValidationOnly: "Method validated with synthetic fixtures only"
            case .incompatibleAdapterVersion: "Incompatible adapter version"
            case .incompatibleClientVersion: "Incompatible client version"
            case .incompatibleProviderFormatVersion: "Incompatible provider format version"
            case .supersededEvidenceExcluded: "Superseded evidence excluded"
            }
        }
        return "Limitations: \(labels.joined(separator: "; "))."
    }
}
