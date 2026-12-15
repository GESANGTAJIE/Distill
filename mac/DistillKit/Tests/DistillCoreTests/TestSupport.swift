import Testing

extension Array {
    /// The element at `index`, or a failed requirement instead of a trap that takes the whole test run down.
    func element(_ index: Int) throws -> Element {
        try #require(indices.contains(index) ? self[index] : nil)
    }
}
