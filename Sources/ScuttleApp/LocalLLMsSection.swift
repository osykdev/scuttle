import ScuttleCore
import SwiftUI

struct LocalLLMsSection: View {
    let store: MonitorStore

    private var models: [LocalLLM] { store.filteredLLMs }

    var body: some View {
        VStack(spacing: 5) {
            SectionHeaderRow(store: store, section: .localLLMs, subtitle: subtitle, canCollapse: !models.isEmpty)
            if models.isEmpty {
                HairlineDivider().padding(.top, 4)
            } else if !store.isSectionCollapsed(.localLLMs) {
                ControlCenterCard {
                    VStack(spacing: 0) {
                        ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                            if index > 0 { HairlineDivider() }
                            llmRow(model)
                        }
                    }
                }
            }
        }
    }

    private var subtitle: String {
        guard let first = models.first else {
            return store.isFiltering && !store.snapshot.llmResult.models.isEmpty ? "No matching models" : "No models loaded"
        }
        return models.count == 1 ? first.runtime.rawValue : "\(models.count) loaded"
    }

    private func llmRow(_ model: LocalLLM) -> some View {
        let itemKey = PopoverSelectableItem.llm(model.id)
        let busy = store.busyItemIDs.contains(model.id)
        return NativeHoverRow(isSelected: store.selectedItem == itemKey) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name)
                        .font(.system(size: 12, weight: .semibold))
                        .truncationMode(.middle)
                    Text(model.expiryLabel() ?? model.metadataLine)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .help(model.metadataLine)
                Spacer(minLength: 0)
                Text(ByteFormatting.memory(model.memoryBytes))
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .fixedSize()
                Button(model.canUnloadViaAPI ? "Unload" : "Stop") {
                    store.unloadModel(model)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(busy)
            }
        }
        .id(itemKey.scrollID)
        .onTapGesture {
            if store.viewMode == .runtime { store.selectedItem = itemKey }
        }
        .contextMenu {
            if store.snapshot.llmResult.apiUnloadableModels.count > 1 {
                Button("Unload All Ollama Models") { store.unloadAllOllamaModels() }
            }
            Button(model.canUnloadViaAPI ? "Unload from Memory (keep_alive: 0)" : "Stop Server (SIGTERM)") {
                store.unloadModel(model)
            }
            if !model.canUnloadViaAPI, model.pid != nil {
                Button("Force Kill (SIGKILL)", role: .destructive) {
                    store.forceStopLLMServer(model)
                }
            }
            Divider()
            Button("Copy Model Name") {
                store.copyToPasteboard(model.name, label: "Copied \(model.name)")
            }
            if let port = model.port {
                Button("Open http://localhost:\(String(port))") {
                    store.openInBrowser(port: port)
                }
            }
        }
    }
}
