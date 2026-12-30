import SwiftUI

/// Over the app, once after an update.
struct WhatsNewHost: ViewModifier {
    @State private var news = WhatsNew.shared

    func body(content: Content) -> some View {
        content
            .task { await news.check() }
            .sheet(item: Binding(get: { news.shown }, set: { if $0 == nil { news.close() } })) { notes in
                WhatsNewSheet(notes: notes)
            }
    }
}

/// «Что нового в 2.60.2»: the points of the release, «Понятно».
struct WhatsNewSheet: View {
    let notes: WhatsNew.Notes
    @State private var height: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Что нового в \(notes.version)")
                .font(.title3.bold())
            VStack(alignment: .leading, spacing: 10) {
                ForEach(notes.lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Link("Все версии на GitHub", destination: WhatsNew.releases)
                .font(.subheadline.weight(.semibold))
            Button("Понятно") { WhatsNew.shared.close() }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("whatsNew.done")
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: 520, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .solidSheet()
    }
}
