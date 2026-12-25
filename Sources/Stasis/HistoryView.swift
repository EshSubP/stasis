import SwiftUI
import Charts
import ProcessKit

private enum Span: String, CaseIterable {
    case quarter = "15m", hour = "1h", six = "6h", day = "24h", week = "7d"
    var seconds: Int64 {
        switch self {
        case .quarter: 900
        case .hour: 3600
        case .six: 21600
        case .day: 86400
        case .week: 604800
        }
    }
}

private enum Metric: String, CaseIterable {
    case memory = "Memory", cpu = "CPU", pressure = "Pressure", swap = "Swap used", traffic = "Swap I/O"

    var color: Color {
        switch self {
        case .memory: .blue
        case .cpu: .teal
        case .pressure: .orange
        case .swap: .purple
        case .traffic: .pink
        }
    }

    func value(_ point: HistoryPoint) -> Double? {
        switch self {
        case .memory: point.memory
        case .cpu: point.cpu
        case .pressure: point.pressure == 4 ? 3 : point.pressure
        case .swap: point.swap
        case .traffic: point.traffic
        }
    }

    func label(_ value: Double?) -> String {
        guard let value else { return "—" }
        switch self {
        case .pressure: return value >= 3 ? "Critical" : value >= 2 ? "Elevated" : "Normal"
        case .cpu: return String(format: "%.1f%%", value)
        case .traffic: return memoryLabel(UInt64(max(0, value))) + "/s"
        default: return memoryLabel(UInt64(max(0, value)))
        }
    }
}

private struct Sample: Identifiable {
    let id: Int64
    let date: Date
    let value: Double
    let segment: Int
}

struct HistoryView: View {
    let monitor: Monitor
    let snapshot: Snapshot
    @State private var scope = HistoryScope.system
    @State private var span = Span.quarter
    @State private var selection: Int64?
    @State private var series: HistorySeries?
    @State private var metric = Metric.memory
    @State private var failed = false
    @State private var cursor: Date?

    private struct Request: Equatable {
        let scope: HistoryScope
        let span: Span
        let selection: Int64?
        let recorded: Int64?
    }

    var body: some View {
        GeometryReader { bounds in
            VStack(alignment: .leading, spacing: 13) {
                ViewThatFits(in: .horizontal) {
                    HStack { title; Spacer(); ranges }
                    VStack(alignment: .leading) { title; ranges }
                }
                HStack {
                    Picker("Scope", selection: $scope) {
                        ForEach(HistoryScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 220)
                    Spacer()
                    if scope != .system, let series, let selected = series.selected {
                        Picker("Recorded subject", selection: Binding(get: { selected.id }, set: { selection = $0 })) {
                            ForEach(series.subjects) { Text($0.name).tag($0.id) }
                        }.labelsHidden().lineLimit(1).help(selected.name)
                    }
                }
                Divider()
                if snapshot.historyFailed || failed {
                    ContentUnavailableView("History unavailable", systemImage: "externaldrive.badge.exclamationmark",
                        description: Text("Check free space and access to Application Support/Stasis. Live monitoring continues."))
                } else if let series {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            if series.points.isEmpty {
                                ContentUnavailableView("No readings in this range", systemImage: "clock")
                            } else {
                                chartContent(series.points)
                            }
                            Divider()
                            growth
                        }.padding(.bottom, 10).remembersScroll()
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                HStack {
                    Label("Local · 7-day retention", systemImage: "internaldrive")
                    Spacer()
                    if let recorded = snapshot.recorded {
                        Text("Recorded \(Date(timeIntervalSince1970: Double(recorded)), format: .dateTime.hour().minute().second())")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            .frame(width: bounds.size.width, height: bounds.size.height)
        }
        .onChange(of: scope) { selection = nil; metric = .memory; series = nil; cursor = nil }
        .onChange(of: span) { cursor = nil }
        .onChange(of: metric) { cursor = nil }
        .onChange(of: selection) { cursor = nil }
        .task(id: Request(scope: scope, span: span, selection: selection, recorded: snapshot.recorded)) {
            guard snapshot.recorded != nil else { return }
            do {
                let result = try await monitor.series(scope: scope, selection: selection, seconds: span.seconds)
                guard !Task.isCancelled else { return }
                series = result
                if scope != .system { selection = result.selected?.id }
                failed = false
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private var title: some View { Text("Resource History").font(.largeTitle.bold()).fixedSize() }
    private var ranges: some View {
        Picker("Time range", selection: $span) {
            ForEach(Span.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(width: 240)
    }

    private func chartContent(_ points: [HistoryPoint]) -> some View {
        let metrics: [Metric] = scope == .system ? Metric.allCases : [.memory, .cpu]
        let samples = makeSamples(points)
        let latest = points.last
        let focus = cursor.flatMap { date in
            samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 5) {
                ForEach(metrics, id: \.self) { item in
                    Button { metric = item } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.rawValue).font(.caption).foregroundStyle(.secondary)
                            Text(item.label(latest.flatMap(item.value))).font(.headline).monospacedDigit()
                        }
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                        .background(item == metric ? item.color.opacity(0.16) : Color.secondary.opacity(0.07),
                                    in: RoundedRectangle(cornerRadius: 9))
                        .overlay(alignment: .bottom) {
                            if item == metric { Capsule().fill(item.color).frame(height: 2).padding(.horizontal, 8) }
                        }
                    }.buttonStyle(.plain).accessibilityAddTraits(item == metric ? .isSelected : [])
                }
            }
            if samples.isEmpty {
                ContentUnavailableView("No separate reading", systemImage: "chart.xyaxis.line",
                    description: Text(scope == .session ? "Shared server usage cannot be assigned to an individual thread." : "This metric needs an available reading. Samples arrive about every 15 seconds."))
            } else {
                HStack {
                    Text(metric.rawValue).font(.headline)
                    Spacer()
                    if let focus {
                        Text("\(focus.date.formatted(date: .abbreviated, time: .standard)) · \(metric.label(focus.value))")
                    } else {
                        Text("Peak \(metric.label(samples.map(\.value).max()))")
                    }
                }.font(.callout).monospacedDigit()
                graph(samples, focus: focus)
                Text("\(points.count) \(points.count == 1 ? "reading" : "readings") · Latest \(latest?.time.formatted(date: .abbreviated, time: .standard) ?? "—")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var caption: String {
        if scope == .session { return "Codex threads show only attributed workers. Shared memory has no per-thread reading. CPU is per core." }
        if scope == .project { return "Project footprints include child processes once. CPU is per core." }
        if metric == .traffic { return "Combined pages swapped in and out per second, averaged between readings." }
        return "Recorded while Stasis is running. Drag across the chart to inspect a reading."
    }

    private func makeSamples(_ points: [HistoryPoint]) -> [Sample] {
        var result: [Sample] = []
        var segment = 0
        for point in points {
            guard let value = metric.value(point) else { segment += 1; continue }
            if let previous = result.last {
                let age = (snapshot.recorded ?? point.id) - previous.id
                let gap: Int64 = age >= 86400 ? 660 : age >= 3600 ? 150 : 45
                if point.id - previous.id > gap { segment += 1 }
            }
            result.append(Sample(id: point.id, date: point.time, value: value, segment: segment))
        }
        return result
    }

    private func axisLabel(_ date: Date, duration: Double) -> String {
        if duration < 300 { return date.formatted(.dateTime.hour().minute().second()) }
        if duration >= 86400 { return date.formatted(.dateTime.day().month().hour()) }
        return date.formatted(.dateTime.hour().minute())
    }

    // Bound the number of Swift Charts marks, preserving extrema and time gaps.
    private func reduced(_ samples: [Sample]) -> [Sample] {
        guard samples.count > 480 else { return samples }
        var result = [Sample]()
        let width = (samples.count + 119) / 120
        for i in stride(from: 0, to: samples.count, by: width) {
            let bucket = samples[i..<min(i + width, samples.count)]
            let low = bucket.min { $0.value < $1.value }?.id
            let high = bucket.max { $0.value < $1.value }?.id
            for point in bucket where point.id == low || point.id == high ||
                point.id == bucket.first?.id || point.id == bucket.last?.id {
                result.append(point)
            }
        }
        return result
    }

    private func graph(_ samples: [Sample], focus: Sample?) -> some View {
        let end = series?.points.last?.time ?? Date.now
        let first = series?.points.first?.time ?? end
        let duration = max(60, end.timeIntervalSince(first))
        let start = end.addingTimeInterval(-duration)
        let ticks = (0...4).map { start.addingTimeInterval(duration * Double($0) / 4) }
        let plotted = reduced(samples)
        let peak = samples.map(\.value).max() ?? 0
        let upper = metric == .pressure ? 3.2 : max(metric == .traffic ? 2048 : 1, peak * 1.08)
        let marks = metric == .pressure ? [1.0, 2, 3] : [0, upper / 2, upper]
        return Chart {
            ForEach(plotted) { sample in
                LineMark(x: .value("Time", sample.date), y: .value(metric.rawValue, sample.value),
                         series: .value("Run", sample.segment))
                    .interpolationMethod(metric == .pressure ? .stepEnd : .linear)
                    .foregroundStyle(metric.color)
                if samples.count < 60 || sample.id == samples.last?.id || sample.id == focus?.id || (sample.id == samples.first?.id) {
                    PointMark(x: .value("Time", sample.date), y: .value(metric.rawValue, sample.value))
                        .symbolSize(sample.id == focus?.id ? 65 : 20).foregroundStyle(metric.color)
                }
            }
            if let focus {
                RuleMark(x: .value("Time", focus.date)).foregroundStyle(.secondary)
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: 0...upper)
        .chartYAxis {
            AxisMarks(position: .leading, values: marks) { axis in
                AxisGridLine()
                if let value = axis.as(Double.self) { AxisValueLabel { Text(metric.label(value)) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: ticks) { axis in
                AxisGridLine()
                if let date = axis.as(Date.self) {
                    AxisValueLabel(anchor: axis.index == 0 ? .topLeading : axis.index == 4 ? .topTrailing : .top) {
                        Text(axisLabel(date, duration: duration))
                    }
                }
            }
        }
        .chartXSelection(value: $cursor)
        .frame(height: 180).padding(.trailing, 7)
    }

    private var growth: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Growing processes").font(.headline)
                Spacer()
                Text("Live · up to 15 min").font(.caption).foregroundStyle(.secondary)
            }
            if snapshot.rising.isEmpty {
                Text("No sustained increases detected yet. Requires at least a minute of samples and 16 MB of growth.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(snapshot.rising) { row in
                HStack {
                    Text(row.name).lineLimit(1)
                    Text("PID \(String(row.id.pid))").foregroundStyle(.secondary)
                    Spacer()
                    Text("+\(memoryLabel(row.bytes))").monospacedDigit().foregroundStyle(.orange)
                    Text("in \(row.seconds / 60) min").foregroundStyle(.secondary)
                }
            }
        }
    }
}
