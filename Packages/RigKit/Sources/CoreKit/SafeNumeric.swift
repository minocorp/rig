import Foundation

/// Numeric conversions that never trap (§6.5). Values from config, the UI or other
/// processes must not reach `Int(someDouble)` directly: NaN, infinity and out-of-range
/// values trap there (W6, A6, M13, K11).
public extension FixedWidthInteger {
    /// Converts a floating-point value, clamping it into `range`. NaN becomes `nanDefault`
    /// (itself clamped into `range`); infinities and out-of-range values become the nearest bound.
    init<F: BinaryFloatingPoint>(
        clamping value: F,
        in range: ClosedRange<Self>,
        nanDefault: Self,
        rounding rule: FloatingPointRoundingRule = .towardZero
    ) {
        guard !value.isNaN else {
            self = Swift.min(Swift.max(nanDefault, range.lowerBound), range.upperBound)
            return
        }
        let rounded = value.rounded(rule)
        // F(Self.max) can round up past Self.max, so compare with >= / <= on the bound.
        if rounded <= F(range.lowerBound) {
            self = range.lowerBound
        } else if rounded >= F(range.upperBound) {
            self = range.upperBound
        } else {
            self = Self(rounded)
        }
    }

    /// Converts a floating-point value over the whole range of `Self`.
    init<F: BinaryFloatingPoint>(
        clamping value: F,
        nanDefault: Self = 0,
        rounding rule: FloatingPointRoundingRule = .towardZero
    ) {
        self.init(clamping: value, in: Self.min...Self.max, nanDefault: nanDefault, rounding: rule)
    }
}

public extension BinaryFloatingPoint {
    /// Clamps into `range`; NaN becomes `nanDefault`.
    func clamped(to range: ClosedRange<Self>, nanDefault: Self) -> Self {
        guard !isNaN else { return Swift.min(Swift.max(nanDefault, range.lowerBound), range.upperBound) }
        return Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }

    /// `self` if finite, otherwise `fallback`.
    func finiteOr(_ fallback: Self) -> Self {
        isFinite ? self : fallback
    }
}

public extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
