import PDFKit
import SwiftUI
import UIKit

/// Colours offered for text boxes. Fixed values, never dynamic system
/// colours: the text is drawn onto a page that stays white in Dark Mode.
enum TextBoxColor: String, CaseIterable, Identifiable {
    case black, gray, red, blue, green

    var id: Self { self }

    var title: String {
        switch self {
        case .black: "Black"
        case .gray: "Gray"
        case .red: "Red"
        case .blue: "Blue"
        case .green: "Green"
        }
    }

    var uiColor: UIColor {
        switch self {
        case .black: UIColor(red: 0, green: 0, blue: 0, alpha: 1)
        case .gray: UIColor(red: 0.35, green: 0.35, blue: 0.38, alpha: 1)
        case .red: UIColor(red: 0.80, green: 0.10, blue: 0.10, alpha: 1)
        case .blue: UIColor(red: 0.05, green: 0.30, blue: 0.80, alpha: 1)
        case .green: UIColor(red: 0.05, green: 0.50, blue: 0.20, alpha: 1)
        }
    }

    /// The closest choice to an existing annotation's colour.
    static func closest(to color: UIColor?) -> TextBoxColor {
        guard let color else { return .black }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return .black }
        func distance(_ other: UIColor) -> CGFloat {
            var or: CGFloat = 0, og: CGFloat = 0, ob: CGFloat = 0, oa: CGFloat = 0
            other.getRed(&or, green: &og, blue: &ob, alpha: &oa)
            return (r - or) * (r - or) + (g - og) * (g - og) + (b - ob) * (b - ob)
        }
        return allCases.min { distance($0.uiColor) < distance($1.uiColor) } ?? .black
    }
}

/// Identifiable wrapper so a tapped annotation can drive `.sheet(item:)`.
struct EditableAnnotation: Identifiable {
    let id = UUID()
    let annotation: PDFAnnotation
}

/// Adds a new text box or edits an existing one: text, size and colour.
/// Position is set afterwards by dragging the box on the page.
struct TextBoxSheet: View {
    let isEditing: Bool
    let onSave: (_ text: String, _ fontSize: CGFloat, _ color: UIColor) -> Void
    var onDelete: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var fontSize: Double
    @State private var color: TextBoxColor
    @State private var showingDeleteConfirm = false
    @FocusState private var isTextFocused: Bool

    init(
        isEditing: Bool,
        text: String = "",
        fontSize: CGFloat,
        color: TextBoxColor = .black,
        onSave: @escaping (_ text: String, _ fontSize: CGFloat, _ color: UIColor) -> Void,
        onDelete: (() -> Void)? = nil
    ) {
        self.isEditing = isEditing
        self.onSave = onSave
        self.onDelete = onDelete
        _text = State(initialValue: text)
        _fontSize = State(initialValue: Double(min(max(fontSize, 8), 72)))
        _color = State(initialValue: color)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Text to add", text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .focused($isTextFocused)
                } footer: {
                    Text(isEditing
                         ? "Drag the text on the page to move it."
                         : "The text appears in the middle of the screen. Drag it to move it, and tap it to change it later.")
                }

                Section("Size") {
                    HStack(spacing: DesignSystem.Spacing.m) {
                        Image(systemName: "textformat.size.smaller")
                            .foregroundStyle(.secondary)
                        Slider(value: $fontSize, in: 8...72, step: 1)
                            .accessibilityLabel("Text size")
                        Image(systemName: "textformat.size.larger")
                            .foregroundStyle(.secondary)
                        Text("\(Int(fontSize)) pt")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }

                Section("Colour") {
                    HStack(spacing: DesignSystem.Spacing.l) {
                        ForEach(TextBoxColor.allCases) { option in
                            Button {
                                Haptics.selection()
                                color = option
                            } label: {
                                Circle()
                                    .fill(Color(uiColor: option.uiColor))
                                    .frame(width: 30, height: 30)
                                    .overlay {
                                        Circle()
                                            .strokeBorder(Color.accentColor, lineWidth: color == option ? 3 : 0)
                                            .padding(-5)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(option.title)
                            .accessibilityAddTraits(color == option ? .isSelected : [])
                        }
                        Spacer()
                    }
                    .padding(.vertical, DesignSystem.Spacing.xs)
                }

                if isEditing, onDelete != nil {
                    Section {
                        Button("Delete Text", role: .destructive) {
                            showingDeleteConfirm = true
                        }
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Text" : "Add Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditing ? "Save" : "Add") {
                        onSave(trimmed, CGFloat(fontSize), color.uiColor)
                        dismiss()
                    }
                    .compatGlassButtonStyle(prominent: true)
                    .disabled(trimmed.isEmpty)
                }
            }
            .confirmationDialog("Delete this text?", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    onDelete?()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear {
                if !isEditing { isTextFocused = true }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Opens a sticky note: read it, change it, or delete it.
struct StickyNoteSheet: View {
    let onSave: (String) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var showingDeleteConfirm = false
    private let original: String

    init(text: String, onSave: @escaping (String) -> Void, onDelete: @escaping () -> Void) {
        self.onSave = onSave
        self.onDelete = onDelete
        self.original = text
        _text = State(initialValue: text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Note text", text: $text, axis: .vertical)
                        .lineLimit(3...12)
                } footer: {
                    Text("Drag the note icon on the page to move it.")
                }
                Section {
                    Button("Delete Note", role: .destructive) {
                        showingDeleteConfirm = true
                    }
                }
            }
            .navigationTitle("Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        onSave(text)
                        dismiss()
                    }
                    .compatGlassButtonStyle(prominent: true)
                    .disabled(text == original)
                }
            }
            .confirmationDialog("Delete this note?", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    onDelete()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }
}
