extension Speaker {
    /// A hue in 0..<1 derived from the id alone, so a Speaker keeps its color across launches and edits.
    /// Stepping by the golden ratio keeps the first Speakers' hues far apart.
    public var hue: Double {
        (Double(id) * 0.618_033_988_749_895).truncatingRemainder(dividingBy: 1)
    }
}
