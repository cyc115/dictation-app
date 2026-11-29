import Foundation

/// Which page of a long list is shown: at most `pageSize` rows, so History, Corrections, Vocabulary,
/// Commands and Read Aloud never draw thousands at once. Search filters the whole list first; the
/// results are then paged (`slice`). `page` counts from 0 and may run past the end (rows deleted
/// underneath it); every answer clamps it to the last page.
struct Pager: Equatable {
    static let pageSize = 50
    var page = 0

    /// Pages `total` rows take; one even when there are none.
    func pageCount(_ total: Int) -> Int { max(1, (total + Self.pageSize - 1) / Self.pageSize) }

    /// `page`, clamped into the pages `total` rows take.
    func current(_ total: Int) -> Int { min(max(page, 0), pageCount(total) - 1) }

    /// The rows of the shown page, as indices into the list: 50..<100 reads "51–100".
    func range(_ total: Int) -> Range<Int> {
        let start = current(total) * Self.pageSize
        return start..<min(start + Self.pageSize, total)
    }

    /// The shown page's rows of `items`.
    func slice<T>(_ items: [T]) -> ArraySlice<T> { items[range(items.count)] }

    /// The page row `index` is on: where to go before scrolling to it.
    static func page(containing index: Int) -> Int { max(index, 0) / pageSize }
}

extension Array {
    /// The items with `search` (what's typed in the toolbar's search field, trimmed) in any of their
    /// `fields`, ignoring case; all of them while nothing is typed.
    func searched(_ search: String, _ fields: (Element) -> [String]) -> [Element] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return self }
        return filter { fields($0).contains { $0.localizedCaseInsensitiveContains(query) } }
    }

    /// The same for one field, without an array per item: History's 10,000 dictations searched on
    /// every keystroke.
    func searched(_ search: String, _ field: (Element) -> String) -> [Element] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return self }
        return filter { field($0).localizedCaseInsensitiveContains(query) }
    }
}
