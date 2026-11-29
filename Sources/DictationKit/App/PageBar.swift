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
                arrow("chevron.left", "Previous page", id: "prev", to: current - 1, enabled: current > 0)
                Text("\(rows.lowerBound + 1, format: .number)–\(rows.upperBound, format: .number) of \(total, format: .number)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(id + ".page.label")
                arrow("chevron.right", "Next page", id: "next", to: current + 1, enabled: current < pager.pageCount(total) - 1)
            }
            .font(.callout)
            .frame(maxWidth: .infinity)
        }
    }

    private func arrow(_ symbol: String, _ help: String, id suffix: String, to page: Int, enabled: Bool) -> some View {
        Button { pager.page = page } label: { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            // Its own grey, fainter when off: one on the whole bar would hide which arrow is off.
            .foregroundStyle(enabled ? .secondary : .quaternary)
            .disabled(!enabled)
            .help(help)
            .accessibilityLabel(help)
            .accessibilityIdentifier(id + ".page." + suffix)
    }
}
