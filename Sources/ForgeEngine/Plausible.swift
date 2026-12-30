import Foundation

extension Double {
    /// Files and services can say any number, and converting one that is not finite or is
    /// enormous stops the program. No audiobook is near a thousand hours.
    var isPlausibleLength: Bool { self >= 0 && self <= 3_600_000 }

    var plausibleLength: Double? { isPlausibleLength ? self : nil }
}

extension Duration {
    /// Safe with any value: what is not a number is zero, and the rest is limited.
    public static func safeSeconds(_ value: Double) -> Duration {
        value.isNaN ? .zero : .seconds(min(max(value, -1e9), 1e9))
    }
}
