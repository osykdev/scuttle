import ScuttleCore
import SwiftUI

struct ScuttleReclaimSheet: View {
    let store: MonitorStore
    @State private var selection: Set<ReclaimCategory> = []
    @State private var showActive = false

    var body: some View {
        let plan = store.reclaimPlan
        let memory = plan.availableCategories.filter { $0 == .unloadOllamaLLMs || $0 == .stopOrphanServers }
        let active = plan.availableCategories.filter { $0 == .stopActiveDevServers || $0 == .stopRunningContainers }
        let cleanup = plan.availableCategories.filter { $0 == .pruneDeadMCPContainers || $0 == .pruneDeadOtherContainers }
        let selected = selection.intersection(plan.availableCategories)
        let removals = cleanup.filter(selected.contains).reduce(0) { $0 + plan.count(for: $1) }

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Scuttle").font(.system(size: 16, weight: .semibold))
                Spacer()
                NativePillButton(title: "Back") { store.isScuttleDrawerOpen = false }
            }
            if !memory.isEmpty || !active.isEmpty {
                group("Memory") {
                    rows(memory, plan: plan)
                    if !active.isEmpty {
                        if !memory.isEmpty { HairlineDivider() }
                        DisclosureGroup(isExpanded: $showActive) {
                            rows(active, plan: plan)
                        } label: {
                            Text(selected.isDisjoint(with: active) ? "Active work · not selected" : "Active work · selected")
                        }
                        .padding(9)
                    }
                }
            }
            if !cleanup.isEmpty {
                group("Container cleanup") { rows(cleanup, plan: plan) }
            }
            if !plan.hasAnyActionableItems {
                Text("No items to clean up.").foregroundStyle(.secondary)
            } else {
                HairlineDivider()
                VStack(spacing: 5) {
                    HStack {
                        Text("Estimated memory")
                        Spacer()
                        Text(ByteFormatting.memory(plan.estimatedBytes(for: selected))).bold()
                    }
                    HStack {
                        Text("Containers to remove")
                        Spacer()
                        Text("\(removals)").bold()
                    }
                }
                .monospacedDigit()
                Button("Scuttle Selected") { store.executeScuttle(selection: selected) }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 12))
        .padding(14)
        .onAppear { selection = plan.defaultSelection }
        .onChange(of: plan.availableCategories) { _, categories in selection.formIntersection(categories) }
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).fontWeight(.semibold).foregroundStyle(.secondary)
            ControlCenterCard { VStack(spacing: 0) { content() } }
        }
    }

    private func rows(_ categories: [ReclaimCategory], plan: ReclaimPlan) -> some View {
        ForEach(categories) { category in
            if category != categories.first { HairlineDivider() }
            Toggle(isOn: Binding(get: { selection.contains(category) }, set: { checked in
                if checked { selection.insert(category) } else { selection.remove(category) }
            })) {
                HStack(spacing: 6) {
                    Text(label(category, plan: plan)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    let bytes = plan.bytes(for: category)
                    if bytes > 0 { Text(ByteFormatting.memory(bytes)).monospacedDigit().fixedSize() }
                }
            }
            .toggleStyle(.checkbox)
            .padding(.horizontal, 9)
            .frame(minHeight: 34)
        }
    }

    private func label(_ category: ReclaimCategory, plan: ReclaimPlan) -> String {
        let count = plan.count(for: category)
        let plural = count == 1 ? "" : "s"
        switch category {
        case .unloadOllamaLLMs:
            if count == 1, let model = plan.ollamaModels.first { return "Unload \(model.name)" }
            return "Unload \(count) Ollama models"
        case .stopOrphanServers: return "Stop \(count) orphan server\(plural)"
        case .stopActiveDevServers: return "Stop \(count) dev server\(plural)"
        case .stopRunningContainers: return "Stop \(count) running container\(plural)"
        case .pruneDeadMCPContainers: return "Prune \(count) stopped MCP container\(plural)"
        case .pruneDeadOtherContainers:
            let other = plan.mcpDeadCount > 0 ? "other " : ""
            return "Prune \(count) \(other)stopped container\(plural)"
        }
    }
}
