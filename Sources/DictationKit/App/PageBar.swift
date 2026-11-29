import SwiftUI

/// Under a paged list: `‹  51–100 of 3,214  ›`, the arrows off at either end. With a search on,
/// `total` is the matches. Hidden while everything fits on one page.
struct PageBar: View {
    @Binding var pager: Pager
    let total: Int
    /// Starts its accessibility ids: "history" gives `history.page.prev`, `.next` and `.label`.
    let id: String

    var body: some View {
        if pager.pageCount(total) > 1 {
            let current = pager.current(total)
            let rows = pager.range(total)
            HStack(spacing: 12) {
                Button { pager.page = current - 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(current == 0)
                    .help("Previous page")
                    .accessibilityLabel("Previous page")
                    .accessibilityIdentifier(id + ".page.prev")
                Text("\(rows.lowerBound + 1, format: .number)–\(rows.upperBound, format: .number) of \(total, format: .number)")
                    .monospacedDigit()
                    .accessibilityIdentifier(id + ".page.label")
                Button { pager.page = current + 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(current == pager.pageCount(total) - 1)
                    .help("Next page")
                    .accessibilityLabel("Next page")
                    .accessibilityIdentifier(id + ".page.next")
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        }
    }
}
