import SwiftUI
import MicrofeedCore

struct TagPicker: View {
    @Environment(\.dismiss) private var dismiss
    let tags: [FeedTag]
    @Binding var selected: Set<String>
    let title: String
    var hint: String = "Choose tags for this item."
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Clear selection") { selected = [] }.disabled(selected.isEmpty)
                } footer: {
                    Text(hint)
                }
                ForEach(tags.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { tag in
                    let isSelected = selected.contains(tag.id)
                    Button {
                        if selected.contains(tag.id) {
                            selected.remove(tag.id)
                        } else {
                            selected.insert(tag.id)
                        }
                    } label: {
                        HStack {
                            Text(tag.name).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                if tags.isEmpty {
                    Text("No tags yet. Tags created on the instance appear after syncing.")
                        .foregroundStyle(.secondary)
                }
            }
            .searchable(text: $search, prompt: "Find a tag")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
