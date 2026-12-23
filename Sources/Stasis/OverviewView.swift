import SwiftUI
import ProcessKit

struct OverviewView: View {
    let snapshot: Snapshot
    let updated: Date
    let openProject: (ProcessKit.Group) -> Void
    @State private var showCPU = false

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
                    VStack(alignment: .leading, spacing: 19) {
                        metrics
                        breakdown
                        Divider()
                        topProjects
                    }.padding(.bottom, 14)
                }
            }
            .padding(.horizontal, 24).padding(.top, 12)
            .frame(width: bounds.size.width, height: bounds.size.height)
        }
    }

    private var metrics: some View {
        let used = snapshot.used.map(memoryLabel) ?? "—"
        return HStack(spacing: 0) {
            metric("Pressure", snapshot.pressure.title, color: snapshot.pressure.tint)
            Divider()
            metric("Memory used", used, detail: "of \(memoryLabel(snapshot.total))")
            Divider()
            metric("CPU usage", snapshot.systemCPU.map { String(format: "%.1f%%", $0) } ?? "—")
                .help("Busy time across all CPU cores since the last sample")
            Divider()
            metric("Swap used", snapshot.swapUsed.map(memoryLabel) ?? "—")
        }
        .padding(.vertical, 13)
        .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
    }

    private func metric(_ label: String, _ value: String, detail: String? = nil, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).foregroundStyle(color).monospacedDigit()
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 13)
    }

    private var breakdown: some View {
        let rows = snapshot.resources
        let total = rows.reduce(0.0) { $0 + (amount($1) ?? 0) }
        return VStack(alignment: .leading, spacing: 11) {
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
                ForEach(rows) { row in
                    resourceRow(row, total: total)
                }
                Text(showCPU
                     ? "Your processes · 100% equals one core. Bars show each category’s share of measured CPU time."
                     : "Your processes · Bars show each category’s share of process footprints. These can exceed physical RAM.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func amount(_ row: ResourceUsage) -> Double? {
        showCPU ? row.cpu : Double(row.bytes)
    }

    private func resourceRow(_ row: ResourceUsage, total: Double) -> some View {
        let share = total > 0 ? (amount(row) ?? 0) / total : 0
        let cpu = row.cpu.map { String(format: "%.1f%%", $0) } ?? "—"
        return HStack(spacing: 12) {
            Label(row.id.rawValue, systemImage: row.id.icon)
                .foregroundStyle(.primary, row.id.tint)
                .frame(width: 126, alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Capsule().fill(row.id.tint).frame(width: proxy.size.width * min(1, share))
                    }
            }.frame(height: 9).accessibilityHidden(true)
            Text(showCPU ? cpu : memoryLabel(row.bytes))
                .monospacedDigit().frame(width: 78, alignment: .trailing)
        }
        .lineLimit(1).frame(height: 20)
        .help("\(row.count) processes · \(String(format: "%.1f%%", share * 100)) of the measured total")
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
