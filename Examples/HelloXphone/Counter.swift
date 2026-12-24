/// Plain Swift with generics, closures and strings, to exercise the standard library.
struct Counter<Value: BinaryInteger> {
    private(set) var history: [Value] = []
    var total: Value { history.reduce(0, +) }
    mutating func add(_ value: Value) { history.append(value) }
    var summary: String {
        history.isEmpty ? "Tap the button" : "Taps: \(history.count), total \(total)"
    }
}
