import Foundation
import ResourceCore

struct NetworkAggregateRates {
    let downloadText: String
    let uploadText: String

    init(snapshot: Snapshot?, locale: Locale = .current) {
        let detail = snapshot?.networkDetail
        // Go records the current aggregate at the end of each history series.
        // Summing interface rows can count the same traffic on a tunnel and its carrier.
        let history = detail?.interfaces?.isEmpty == false ? detail?.history : nil
        downloadText = Self.rateText(history?.rx.last, locale: locale)
        uploadText = Self.rateText(history?.tx.last, locale: locale)
    }

    private static func rateText(_ mebibytesPerSecond: Double?, locale: Locale) -> String {
        // Zero can mean no delta, a first sample without a baseline, or a reset.
        // The wire format supplies no way to identify a confirmed zero.
        guard let rate = mebibytesPerSecond, rate > 0 else { return "未知" }

        let value: Double
        let unit: String
        if rate >= 1 {
            (value, unit) = (rate, "MiB/s")
        } else if rate >= 1.0 / 1024 {
            (value, unit) = (rate * 1024, "KiB/s")
        } else {
            (value, unit) = (rate * 1_048_576, "B/s")
        }

        let format = FloatingPointFormatStyle<Double>.number.locale(locale).precision(.fractionLength(0...2))
        let number = value < 0.01 ? "<\(0.01.formatted(format))" : value.formatted(format)
        return "\(number) \(unit)"
    }
}
