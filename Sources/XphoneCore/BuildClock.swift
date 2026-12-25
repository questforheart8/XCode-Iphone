import Foundation

/// How long each step of a build took. The last build's times tell how far the next one is, because the compiler itself
/// doesn't say.
public struct BuildClock: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public let name: String
        public fileprivate(set) var seconds = 0.0
        /// The name without numbers, because "Compiling 21 Swift files" is the same step as "Compiling 22 Swift files".
        fileprivate var kind: String {
            let kind = name.filter { !$0.isNumber }
            return kind.replacingOccurrences(of: "files", with: "file")
        }
    }

    /// The last one is still going until `finish`.
    public private(set) var steps: [Step] = []
    public private(set) var started: Date
    public private(set) var finished: Date?
    private var stepStarted: Date

    public init(at now: Date = Date()) { (started, stepStarted) = (now, now) }

    public mutating func begin(_ name: String, at now: Date = Date()) {
        endStep(now)
        steps.append(Step(name: name))
    }

    public mutating func finish(at now: Date = Date()) {
        endStep(now)
        finished = now
    }

    private mutating func endStep(_ now: Date) {
        if !steps.isEmpty { steps[steps.count - 1].seconds = max(0, now.timeIntervalSince(stepStarted)) }
        stepStarted = now
    }

    public func seconds(at now: Date = Date()) -> Double { max(0, (finished ?? now).timeIntervalSince(started)) }

    /// The steps that the last build still had after this one's current step. Empty if the builds are too different.
    public func upcoming(after last: BuildClock?) -> [String] {
        guard let last, finished == nil, let place = place(in: last) else { return [] }
        return last.steps[(place + 1)...].map(\.name)
    }

    /// From 0 to 1, or nil if there is nothing to compare with. Never says that a build is done before it is.
    public func part(comparedWith last: BuildClock?, at now: Date = Date()) -> Double? {
        if finished != nil { return 1 }
        guard let last, let place = place(in: last) else { return nil }
        let total = last.steps.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return nil }
        let before = last.steps[..<place].reduce(0) { $0 + $1.seconds }
        let current = min(max(0, now.timeIntervalSince(stepStarted)), last.steps[place].seconds)
        return min(0.98, (before + current) / total)
    }

    private func place(in last: BuildClock) -> Int? {
        guard let current = steps.last else { return nil }
        // Steps with the same name, such as several C files, are matched in their order.
        let earlier = steps.dropLast().filter { $0.kind == current.kind }.count
        let same = last.steps.indices.filter { last.steps[$0].kind == current.kind }
        return same.isEmpty ? nil : same[min(earlier, same.count - 1)]
    }

    /// "0:45" or "12:03".
    public static func text(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        return "\(whole / 60):" + (whole % 60 < 10 ? "0" : "") + "\(whole % 60)"
    }
}
