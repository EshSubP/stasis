import SwiftUI
import ProcessKit
import Charts

struct OverviewView: View {
    let snapshot: Snapshot
    let updated: Date
    /// The last 60 samples of each reading, oldest first.
    let memory: [Double]
    let cpu: [Double]
    let swap: [Double]
    let open: (Panel) -> Void
    let openProject: (ProcessKit.Group) -> Void
    @State private var showCPU = false
    @State private var hovered: ResourceCategory?

    var body: some View {
        GeometryReader { bounds in
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("System Overview").font(.largeTitle.bold())
                    Spacer()
                    Text("Updated \(updated, format: .dateTime.hour().minute().second())")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        metrics
                        memoryAccount
                        breakdown
                        topProjects
                    }.padding(.bottom, 14).remembersScroll()
                }
            }
            .padding(.horizontal, 24).padding(.top, 12)
            .frame(width: bounds.size.width, height: bounds.size.height)
        }
    }

    private var metrics: some View {
        let tint = snapshot.pressure.tint
        let cores = ProcessInfo.processInfo.activeProcessorCount
        return HStack(spacing: 12) {
            tile("Pressure", snapshot.pressure.title, "Reported by macOS", color: tint) { pressureSteps }
            tile("Memory used", snapshot.used.map(memoryLabel) ?? "—", "of \(memoryLabel(snapshot.total))") {
                Sparkline(values: memory, top: Double(snapshot.total), tint: tint)
            }.help("Estimated system memory used. The line covers the last 60 samples.")
            tile("CPU usage", snapshot.systemCPU.map { String(format: "%.1f%%", $0) } ?? "—",
                 cores == 1 ? "Across 1 core" : "Across \(cores) cores") {
                Sparkline(values: cpu, top: 100, tint: .accentColor)
            }.help("Busy time across all CPU cores since the last sample. The line covers the last 60 samples.")
            tile("Swap used", snapshot.swapUsed.map(memoryLabel) ?? "—", "Memory moved to disk") {
                // Scaled to its own peak, with a floor so a little swap does not fill the tile.
                Sparkline(values: swap, top: max((swap.max() ?? 0) * 1.25, 268_435_456), tint: .accentColor)
            }.help("The line covers the last 60 samples, scaled to its own peak.")
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func tile<Graph: View>(_ label: String, _ value: String, _ detail: String, color: Color = .primary,
                                   @ViewBuilder graph: () -> Graph) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            // No rolling digits: each one keeps the window drawing frames for about a second, and these change
            // on almost every 2 s sample. That cost about 10x the main-thread time of the rest of the screen.
            Text(value).font(.title2.weight(.semibold)).foregroundStyle(color).monospacedDigit()
            Text(detail).font(.caption).foregroundStyle(.secondary)
            graph().frame(height: 30).padding(.top, 6).accessibilityHidden(true)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13).card(12)
        .accessibilityElement(children: .combine)
    }

    /// Three steps, filled up to the level macOS reports.
    private var pressureSteps: some View {
        let level = switch snapshot.pressure {
        case .normal: 1
        case .elevated: 2
        case .critical: 3
        case .unknown: 0
        }
        return HStack(spacing: 4) {
            ForEach(1...3, id: \.self) { step in
                Capsule().fill(step <= level ? AnyShapeStyle(snapshot.pressure.tint) : AnyShapeStyle(.quaternary))
                    .frame(height: 6)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .animation(.default, value: level)
    }

    /// The memory in use, divided into parts that add up to it. Process figures alone cannot, since they also
    /// count memory that macOS has compressed.
    @ViewBuilder private var memoryAccount: some View {
        if let account = snapshot.account {
            let parts: [(name: String, bytes: UInt64, style: AnyShapeStyle, note: String)] = [
                ("Your processes", account.resident, AnyShapeStyle(Color.accentColor), "In memory as it is"),
                ("Compressed memory", account.store, AnyShapeStyle(Color.accentColor.opacity(0.45)),
                 (snapshot.compressor.map { "Holds \(memoryLabel($0.holds)) · \(memoryLabel(min(account.compressed, $0.holds))) yours" } ?? "Packed down by macOS")),
                ("macOS and other accounts", account.system, AnyShapeStyle(Color.gray), "The system itself"),
                ("Available", account.available, AnyShapeStyle(.quaternary), "Free, or cache macOS can drop")
            ]
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Where memory goes").font(.title3.bold())
                    Spacer()
                    Text("\(memoryLabel(account.used)) in use of \(memoryLabel(account.total))")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                GeometryReader { proxy in
                    // What is left of the track is the available part.
                    let used = parts.prefix(3).filter { $0.bytes > 0 }
                    let width = max(0, proxy.size.width - CGFloat(used.count) * 2)
                    HStack(spacing: 2) {
                        ForEach(used, id: \.name) { part in
                            Rectangle().fill(part.style)
                                .frame(width: width * Double(part.bytes) / Double(max(account.total, 1)))
                        }
                    }
                }
                .frame(height: 14).background(.quaternary).clipShape(Capsule())
                .animation(.smooth(duration: 0.35), value: account)
                .accessibilityHidden(true)
                HStack(alignment: .top, spacing: 12) {
                    ForEach(parts, id: \.name) { part in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Circle().fill(part.style).frame(width: 8, height: 8)
                                Text(part.name).font(.callout).foregroundStyle(.secondary)
                            }
                            // Changes at once, as the tiles above do.
                            Text(memoryLabel(part.bytes)).font(.title3.weight(.semibold)).monospacedDigit()
                            Text(part.note).font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                Text(accountNote(account)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).card()
        }
    }

    private func accountNote(_ account: MemoryAccount) -> String {
        var note = "The first three add up to the memory in use. Your processes hold \(memoryLabel(account.footprint)) in all: "
            + "\(memoryLabel(account.resident)) in memory and \(memoryLabel(account.compressed)) that macOS has compressed"
        note += account.footprint > account.total ? ", which is how more than the installed memory fits." : "."
        if let swap = account.swap, swap > 0 {
            note += " Compressed memory stays packed in RAM, and \(memoryLabel(swap)) of the packed data has moved to swap on disk."
        }
        return note
    }

    /// A row of the breakdown table.
    private struct Line: Identifiable {
        let usage: ResourceUsage
        let share: Double
        /// Listed under the row above, which already counts it.
        var nested = false
        var id: ResourceCategory { usage.id }
    }

    /// A browser is an app too, and the Applications list holds it. So Browsers sits under Applications, whose
    /// figures cover both and match that list.
    private func lines(_ parts: [(ResourceUsage, Double)]) -> [Line] {
        let browsers = parts.first { $0.0.id == .browsers && $0.0.count > 0 }
        return parts.flatMap { row, share -> [Line] in
            switch row.id {
            case .browsers: return []
            case .applications:
                guard let browsers else { return [Line(usage: row, share: share)] }
                var both = row
                both.count += browsers.0.count
                both.bytes += browsers.0.bytes
                if row.compressed != nil || browsers.0.compressed != nil {
                    both.compressed = (row.compressed ?? 0) + (browsers.0.compressed ?? 0)
                }
                both.cpu = row.cpu == nil && browsers.0.cpu == nil ? nil : (row.cpu ?? 0) + (browsers.0.cpu ?? 0)
                return [Line(usage: both, share: share + browsers.1), Line(usage: browsers.0, share: browsers.1, nested: true)]
            default: return [Line(usage: row, share: share)]
            }
        }
    }

    private var breakdown: some View {
        let total = snapshot.resources.reduce(0.0) { $0 + (amount($1) ?? 0) }
        // One segment for each category, with browsers beside the other apps.
        let order: [ResourceCategory] = [.applications, .browsers, .agents, .development, .other]
        let rows = order.compactMap { id in snapshot.resources.first { $0.id == id } }
        let shares = rows.map { total > 0 ? (amount($0) ?? 0) / total : 0 }
        let parts = Array(zip(rows, shares))
        let split = self.split
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Resource breakdown").font(.title3.bold())
                Spacer()
                Picker("Resource", selection: $showCPU) {
                    Text("Memory").tag(false)
                    Text("CPU").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 155)
            }
            if rows.allSatisfy({ $0.count == 0 }) {
                Text("No readable processes for this account.").foregroundStyle(.secondary)
            } else {
                GeometryReader { proxy in
                    let shown = parts.filter { $0.1 > 0 }
                    let width = max(0, proxy.size.width - CGFloat(max(0, shown.count - 1)) * 2)
                    HStack(spacing: 2) {
                        ForEach(shown, id: \.0.id) { row, share in
                            let packed = showCPU || !split || row.bytes == 0 ? 0 : Double(row.bytes - row.resident) / Double(row.bytes)
                            HStack(spacing: 0) {
                                Rectangle().fill(row.id.tint)
                                Rectangle().fill(row.id.tint.opacity(0.4)).frame(width: width * share * packed)
                            }
                            .frame(width: width * share)
                                .opacity(hovered == nil || hovered == row.id || (hovered == .applications && row.id == .browsers) ? 1 : 0.3)
                        }
                    }
                }
                .frame(height: 14)
                .background(.quaternary)
                .clipShape(Capsule())
                .animation(.smooth(duration: 0.35), value: shares)
                .animation(.easeOut(duration: 0.15), value: hovered)
                .accessibilityHidden(true)
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Text("Category").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Share").frame(width: 52, alignment: .trailing)
                        Text("CPU").frame(width: 68, alignment: .trailing)
                        if split {
                            Text("In memory").frame(width: 86, alignment: .trailing)
                            Text("Compressed").frame(width: 96, alignment: .trailing)
                            Text("Total").frame(width: 86, alignment: .trailing)
                        } else {
                            Text("Memory").frame(width: 86, alignment: .trailing)
                        }
                        Color.clear.frame(width: 10, height: 1)
                    }
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 4)
                    ForEach(lines(parts)) { resourceRow($0) }
                    if split {
                        Divider().padding(.horizontal, 8).padding(.vertical, 3)
                        totalRow(rows)
                    }
                }.padding(.horizontal, -8)
                Text(showCPU
                     ? "Your processes · 100% equals one core. The bar shows each category’s share of measured CPU time."
                     : split
                     ? "Your processes · The bar shows each category’s share of the total, with the compressed part faded. In memory and Compressed add up to Total, which can exceed the installed memory."
                     : "Your processes · The bar shows each category’s share of process footprints. These can exceed physical RAM.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16).card()
    }

    /// Whether macOS said how much of each process is compressed.
    private var split: Bool { snapshot.account != nil }

    /// The figures at the end of a row, shared by the categories and their total.
    @ViewBuilder private func figures(_ row: ResourceUsage, share: Double) -> some View {
        Text(String(format: "%.0f%%", share * 100)).foregroundStyle(.secondary)
            .frame(width: 52, alignment: .trailing)
        Text(row.cpu.map { String(format: "%.1f%%", $0) } ?? "—")
            .foregroundStyle(showCPU ? .primary : .secondary).frame(width: 68, alignment: .trailing)
        if split {
            Text(memoryLabel(row.resident))
                .foregroundStyle(showCPU ? .secondary : .primary).frame(width: 86, alignment: .trailing)
            Text(memoryLabel(row.bytes - row.resident))
                .foregroundStyle(.secondary).frame(width: 96, alignment: .trailing)
        }
        Text(memoryLabel(row.bytes))
            .foregroundStyle(showCPU ? .secondary : .primary).frame(width: 86, alignment: .trailing)
    }

    /// Every category together, so each column can be checked against its sum.
    private func totalRow(_ rows: [ResourceUsage]) -> some View {
        var all = ResourceUsage(id: .other)
        for row in rows {
            all.count += row.count
            all.bytes += row.bytes
            all.compressed = (all.compressed ?? 0) + (row.bytes - row.resident)
            if let cpu = row.cpu { all.cpu = (all.cpu ?? 0) + cpu }
        }
        return HStack(spacing: 12) {
            Image(systemName: "sum").foregroundStyle(.secondary).frame(width: 20)
            Text("Your processes").fontWeight(.medium)
            Text(all.count == 1 ? "1 process" : "\(all.count) processes").font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            figures(all, share: all.bytes > 0 || showCPU ? 1 : 0)
            Color.clear.frame(width: 10, height: 1)
        }
        .fontWeight(.medium).monospacedDigit().lineLimit(1)
        .padding(.horizontal, 8).frame(height: 34)
        .accessibilityElement(children: .combine)
    }

    private func amount(_ row: ResourceUsage) -> Double? {
        showCPU ? row.cpu : Double(row.bytes)
    }

    private typealias Destination = (name: String, go: () -> Void)

    /// Where a category's row leads, when there is a screen that lists what it holds.
    private func destination(_ category: ResourceCategory) -> Destination? {
        func group(_ id: ProcessKit.Group) -> Destination? {
            snapshot.projects.contains { $0.id == id } ? (id.name, { openProject(id) }) : nil
        }
        switch category {
        case .browsers:
            let chrome = snapshot.projects.contains { $0.processes.contains(where: \.isChrome) }
            return chrome ? ("Chrome Tabs", { open(.chrome) }) : group(.apps)
        case .agents: return ("Agent Sessions", { open(.agents) })
        case .development: return ("Home", { open(.home) })
        case .applications: return group(.apps)
        case .other: return group(.other)
        }
    }

    @ViewBuilder private func resourceRow(_ entry: Line) -> some View {
        let row = entry.usage, share = entry.share
        let target = destination(row.id)
        let line = HStack(spacing: 12) {
            Image(systemName: row.id.icon).foregroundStyle(row.id.tint).frame(width: 20)
                .padding(.leading, entry.nested ? 32 : 0)
            Text(row.id.rawValue).fontWeight(entry.nested ? .regular : .medium)
            Text(row.count == 1 ? "1 process" : "\(row.count) processes").font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            figures(row, share: share)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                .frame(width: 10).opacity(target == nil ? 0 : 1)
        }
        .monospacedDigit().lineLimit(1)
        .padding(.horizontal, 8).frame(height: entry.nested ? 30 : 34).contentShape(Rectangle())
        .background(Color.primary.opacity(hovered == row.id ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 7))
        .onHover { inside in
            if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
        }
        let note = "\(row.count) processes · \(String(format: "%.1f%%", share * 100)) of the measured total."
            + (entry.nested ? " Counted in Applications." : "")
        if let target {
            Button(action: target.go) { line }.buttonStyle(.plain)
                .help(note + " Opens \(target.name).")
        } else {
            line.help(note)
        }
    }

    private var topProjects: some View {
        let projects = snapshot.topProjects
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Top projects").font(.title3.bold())
                Spacer()
                Text("By memory").font(.caption).foregroundStyle(.secondary)
            }
            if projects.isEmpty {
                Text("No processes linked to a project yet.").foregroundStyle(.secondary).padding(.top, 8)
            }
            ForEach(projects) { project in
                Button { openProject(project.id) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                        Text(project.id.name).fontWeight(.medium).lineLimit(1)
                        Spacer()
                        Text(memoryLabel(project.bytes)).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.frame(height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).help(project.id.subtitle)
            }
        }
        .padding(16).card()
    }
}

/// A trend line with no axes. New samples enter from the right, so the line does not rescale as it fills.
private struct Sparkline: View {
    let values: [Double]
    let top: Double
    let tint: Color

    var body: some View {
        let offset = 60 - values.count
        Chart(values.indices, id: \.self) { i in
            AreaMark(x: .value("Sample", i + offset), y: .value("Value", values[i]))
                .foregroundStyle(LinearGradient(colors: [tint.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom))
            LineMark(x: .value("Sample", i + offset), y: .value("Value", values[i]))
                .foregroundStyle(tint).lineStyle(StrokeStyle(lineWidth: 1.5))
        }
        .chartXScale(domain: 0...59).chartYScale(domain: 0...max(top, 1))
        .chartXAxis(.hidden).chartYAxis(.hidden)
    }
}

private extension ResourceCategory {
    var icon: String {
        switch self {
        case .browsers: "globe"
        case .agents: "terminal"
        case .development: "hammer"
        case .applications: "square.grid.2x2"
        case .other: "gearshape"
        }
    }

    var tint: Color {
        switch self {
        case .browsers: .blue
        case .agents: .purple
        case .development: .teal
        case .applications: .orange
        case .other: .gray
        }
    }
}
