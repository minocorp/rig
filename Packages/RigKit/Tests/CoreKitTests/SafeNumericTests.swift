import Testing
@testable import CoreKit

@Suite("Safe numeric conversion")
struct SafeNumericTests {
    @Test func nonFiniteValuesDoNotTrap() {
        #expect(Int(clamping: Double.nan, in: 0...10, nanDefault: 5) == 5)
        #expect(Int(clamping: Double.infinity, in: 0...10, nanDefault: 5) == 10)
        #expect(Int(clamping: -Double.infinity, in: 0...10, nanDefault: 5) == 0)
        #expect(Int(clamping: Double.nan, in: 0...10, nanDefault: 50) == 10)
    }

    @Test func hugeValuesClampToTheTypeRange() {
        #expect(Int(clamping: 1e30) == Int.max)
        #expect(Int(clamping: -1e30) == Int.min)
        #expect(Int(clamping: Double(Int.max)) == Int.max)
        #expect(UInt16(clamping: 70_000.0) == UInt16.max)
        #expect(UInt16(clamping: -3.0) == 0)
        #expect(Int32(clamping: Float.greatestFiniteMagnitude) == Int32.max)
    }

    @Test func rounding() {
        #expect(Int(clamping: 3.9) == 3)
        #expect(Int(clamping: -3.9) == -3)
        #expect(Int(clamping: 3.5, in: 0...10, nanDefault: 0, rounding: .toNearestOrAwayFromZero) == 4)
    }

    @Test func floatingClamp() {
        #expect(Double.nan.clamped(to: 0...1, nanDefault: 0.5) == 0.5)
        #expect(7.0.clamped(to: 0...1, nanDefault: 0.5) == 1)
        #expect(Double.infinity.finiteOr(2) == 2)
        #expect(15.clamped(to: 0...10) == 10)
    }
}
