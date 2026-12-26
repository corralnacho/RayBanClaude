import SwiftUI
import UIKit

/// View and manage memory: delete entries, add your own, import from the Claude app.
struct MemoryView: View {
    @ObservedObject var memory: MemoryStore
    @Binding var enabled: Bool

    @State private var newFact = ""
    @State private var showImport = false
    @State private var confirmClear = false

    var body: some View {
        List {
            Group {
                Section {
                    Toggle("Claude recuerda cosas sobre vos", isOn: $enabled)
                } footer: {
                    Text("Decí “Hey Claude, recordá que…” y lo anota. Con “olvidate de…” lo borra. La lista se guarda en este iPhone y se le manda a Claude al empezar cada conversación.")
                }

                if enabled {
                    Section {
                        Button {
                            showImport = true
                        } label: {
                            Label("Traer desde la app de Claude", systemImage: "square.and.arrow.down.on.square")
                        }
                        HStack {
                            TextField("Agregá un dato, por ejemplo: “Tomo el café sin azúcar”", text: $newFact)
                                .submitLabel(.done)
                                .onSubmit(addFact)
                            Button("Guardar", action: addFact)
                                .disabled(MemoryStore.clean(newFact).isEmpty)
                        }
                    }

                    Section {
                        if memory.items.isEmpty {
                            Text("Todavía no hay nada anotado.").foregroundStyle(Color.hudMuted)
                        }
                        ForEach(memory.items.reversed()) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.text)
                                Text(item.created, format: .dateTime.day().month().year())
                                    .font(.hudMono(10)).foregroundStyle(Color.hudMuted)
                            }
                        }
                        .onDelete { offsets in
                            // Display is reversed (newest on top) → convert indices back
                            let count = memory.items.count
                            memory.remove(at: IndexSet(offsets.map { count - 1 - $0 }))
                        }
                    } header: {
                        HUDLabel("Anotado (\(memory.items.count))")
                    } footer: {
                        Text("Deslizá a la izquierda para borrar.")
                    }

                    if !memory.items.isEmpty {
                        Section {
                            Button("Borrar todo", role: .destructive) { confirmClear = true }
                        }
                    }
                }
            }
            .hudSection()
        }
        .navigationTitle("Memoria")
        .hudList()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showImport) { MemoryImportView(memory: memory) }
        .confirmationDialog("¿Borrar los \(memory.items.count) datos?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Borrar todo", role: .destructive) { memory.clear() }
        }
    }

    private func addFact() {
        guard memory.add(newFact) != nil else { return }
        newFact = ""
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// Import from the official Claude app: there you ask Claude for a summary
/// and paste it here. (There is no interface for reading the chats directly.)
struct MemoryImportView: View {
    @ObservedObject var memory: MemoryStore
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var copied = false

    static let prompt = "Resumí en puntos cortos lo que sabés de mí por nuestros chats anteriores: nombre, estudio o trabajo, gustos, planes y fechas importantes. Una línea por punto, sin introducción."

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    step(1, "Abrí la app de Claude y mandale esta pregunta:")
                    Text(Self.prompt)
                        .font(.callout)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.hudBackground.opacity(0.7), in: RoundedRectangle(cornerRadius: HUDMetrics.radius))
                        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius)
                            .strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
                    Button {
                        UIPasteboard.general.string = Self.prompt
                        copied = true
                    } label: {
                        Label(copied ? "Copiada ✓" : "Copiar pregunta", systemImage: "doc.on.doc")
                    }
                    step(2, "Copiá la respuesta y pegala acá abajo.")
                } header: {
                    HUDLabel("Cómo se hace")
                } footer: {
                    Text("Revisá la respuesta antes de pegarla y sacá lo que no quieras compartir.")
                }
                .hudSection()

                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .scrollContentBackground(.hidden)
                    // PasteButton pastes without the "Allow Paste?" prompt
                    PasteButton(payloadType: String.self) { strings in
                        if let pasted = strings.first { text = pasted }
                    }
                } header: {
                    HUDLabel("Respuesta de Claude")
                } footer: {
                    Text("Cada línea se guarda como un dato, solo en este iPhone.")
                }
                .hudSection()
            }
            .hudList()
            .navigationTitle("Desde la app de Claude")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Traer") {
                        _ = memory.importLines(text)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            HUDStepBadge(number: number)
            Text(text)
        }
    }
}
