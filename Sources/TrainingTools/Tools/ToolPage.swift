/// One page of a list a tool returns (KIT-23): a long list comes in pages a model can read, each saying where the next starts.
struct ToolPage<Element> {
    /// The elements of this page, in the list's order.
    let items: [Element]
    /// The `offset` that returns the following page; `nil` when this page reaches the end.
    let nextOffset: Int?

    /// Cuts the page at `offset` out of `all`. A negative offset counts as 0 and a limit outside `1...maximum` is moved into it.
    init(_ all: [Element], offset: Int?, limit: Int?, default defaultLimit: Int, maximum: Int) {
        let start = min(max(offset ?? 0, 0), all.count)
        let size = min(max(limit ?? defaultLimit, 1), maximum)
        let end = start + min(size, all.count - start)
        items = Array(all[start..<end])
        nextOffset = end < all.count ? end : nil
    }
}
