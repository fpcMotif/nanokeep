import SwiftUI

private let accentPink = Color(hex: "#ff2d78")

struct ShellView: View {
    let props: ShellProps
    let emit: @MainActor (PageEvent) -> Void
    let children: [AnyView]

    private struct Group: Identifiable { let id: String; let items: [SidebarItem] }

    private var groups: [Group] {
        props.items.reduce(into: [Group]()) { groups, item in
            if let i = groups.firstIndex(where: { $0.id == item.section }) {
                groups[i] = Group(id: item.section, items: groups[i].items + [item])
            } else {
                groups.append(Group(id: item.section, items: [item]))
            }
        }
        .sorted { $0.id.isEmpty && !$1.id.isEmpty }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<String?>(get: { props.page }, set: { if let page = $0, page != props.page { emit(PageEvent(page: page)) } })) {
                ForEach(groups) { group in
                    SwiftUI.Section {
                        ForEach(group.items, id: \.page) { item in SidebarRow(item: item).tag(item.page) }
                    } header: {
                        if !group.id.isEmpty { Text(group.id) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(props.machine).font(.headline)
                    Text(props.footer).font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            VStack(spacing: 0) { ForEach(children.indices, id: \.self) { children[$0] } }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

struct SidebarRow: View {
    let item: SidebarItem

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color(hex: item.tint), in: RoundedRectangle(cornerRadius: 6))
            Text(item.title)
            Spacer()
            Text(item.figure).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
        }
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.bold())
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
}

struct IconTile: View {
    let icon: String
    let tint: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.25))
    }
}

struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(18)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary))
    }
}

struct ConfirmDialogModifier: ViewModifier {
    let confirm: ConfirmDialog?
    let onConfirm: @MainActor () -> Void
    let onCancel: @MainActor () -> Void
    @State private var answered = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                confirm?.title ?? "",
                isPresented: Binding(get: { confirm != nil }, set: { shown in
                    guard !shown else { return }
                    Task { @MainActor in
                        if !answered { onCancel() }
                        answered = false
                    }
                })
            ) {
                Button(confirm?.action ?? "OK", role: confirm?.destructive == true ? .destructive : nil) {
                    answered = true
                    onConfirm()
                }
                Button("Cancel", role: .cancel) {
                    answered = true
                    onCancel()
                }
            } message: {
                Text(confirm?.message ?? "")
            }
            .onChange(of: confirm) { if confirm != nil { answered = false } }
    }
}

struct SpanKey: LayoutValueKey { static let defaultValue = 6 }

struct SpanRow: Layout {
    var spacing: CGFloat = 16

    private func widths(_ width: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        subviews.map { max(0, (width + spacing) * CGFloat($0[SpanKey.self]) / 6 - spacing) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 900
        let height = zip(subviews, widths(width, subviews))
            .map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            .max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(bounds.width, subviews)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 16
    var lineSpacing: CGFloat = 8

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = arrange(proposal.width ?? .infinity, subviews).size
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, arrange(bounds.width, subviews).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
}

struct DashboardView: View {
    let props: DashboardProps
    let emit: @MainActor (ToolbarEvent) -> Void

    private static let ranges = ["1m", "5m", "15m", "1h"]

    private var rows: [[Section]] {
        props.sections.reduce(into: [[Section]]()) { rows, section in
            let used = rows.last?.reduce(0) { $0 + $1.span } ?? 6
            if used + section.span > 6 || rows.isEmpty {
                rows.append([section])
            } else {
                rows[rows.count - 1].append(section)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: props.title, subtitle: props.subtitle) {
                if let range = props.range {
                    Picker("Range", selection: Binding(get: { range }, set: { emit(ToolbarEvent(action: "range", value: $0)) })) {
                        ForEach(Self.ranges, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }
                if let live = props.live {
                    Button { emit(ToolbarEvent(action: "live", value: live ? "false" : "true")) } label: {
                        Image(systemName: live ? "pause.fill" : "play.fill")
                    }
                    .help(live ? "Pause sampling" : "Resume sampling")
                }
            }
            ScrollView {
                VStack(spacing: 16) {
                    ForEach(rows, id: \.first?.id) { row in
                        SpanRow {
                            ForEach(row, id: \.id) { section in
                                SectionCard(section: section, emit: emit)
                                    .layoutValue(key: SpanKey.self, value: min(6, max(1, section.span)))
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .overlay { if props.sections.isEmpty { ProgressView("Reading the machine…") } }
        }
    }
}

struct SectionCard: View {
    let section: Section
    let emit: @MainActor (ToolbarEvent) -> Void

    var body: some View {
        let tint = Color(hex: section.tint)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconTile(icon: section.icon, tint: tint)
                Text(section.title).font(.headline).foregroundStyle(tint)
                Spacer()
                if let trailing = section.trailing {
                    Text(trailing).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                if let link = section.link {
                    Button { emit(ToolbarEvent(action: "open", value: link)) } label: {
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach(section.blocks.indices, id: \.self) { i in
                BlockView(block: section.blocks[i], tint: tint, wide: section.span >= 6, emit: emit)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(CardBackground())
    }
}

struct BlockView: View {
    let block: Block
    let tint: Color
    let wide: Bool
    let emit: @MainActor (ToolbarEvent) -> Void

    var body: some View {
        switch block.kind {
        case "hero": hero
        case "chart": chart
        case "bars": bars
        case "rows": rows
        case "list": list
        case "segments": SegmentBar(segments: block.segments ?? []).frame(height: 8)
        case "ring": ring
        case "text": Text(block.text ?? "").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case "button": banner
        default: EmptyView()
        }
    }

    private var bigValue: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let caption = block.caption { Text(caption).font(.callout).foregroundStyle(.secondary) }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(block.value ?? "").font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                if let unit = block.unit { Text(unit).font(.title3).foregroundStyle(.secondary) }
            }
        }
    }

    private var stats: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(block.stats ?? [], id: \.self) { stat in
                VStack(alignment: .leading, spacing: 2) {
                    Text(stat.label).font(.caption).foregroundStyle(.secondary)
                    Text(stat.value).font(.callout.weight(.semibold)).monospacedDigit()
                    if let note = stat.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var hero: some View {
        if wide {
            HStack(alignment: .top, spacing: 24) {
                bigValue.frame(minWidth: 180, alignment: .leading)
                stats
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                bigValue
                stats
            }
        }
    }

    private var chart: some View {
        let series = block.series ?? []
        return VStack(alignment: .leading, spacing: 6) {
            if !series.isEmpty {
                HStack(spacing: 12) {
                    Spacer()
                    ForEach(series, id: \.label) { s in
                        HStack(spacing: 4) {
                            Circle().fill(Color(hex: s.color)).frame(width: 7, height: 7)
                            Text(s.label).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            VStack(spacing: 6) {
                DotMatrixChart(series: series, max: block.max ?? 1, rows: wide ? 12 : 6, tint: series.first.map { Color(hex: $0.color) } ?? tint)
                    .frame(height: wide ? 150 : 64)
                if let axis = block.axis, !axis.isEmpty {
                    HStack {
                        ForEach(axis.indices, id: \.self) { i in
                            Text(axis[i]).font(.caption2).foregroundStyle(.secondary)
                            if i < axis.count - 1 { Spacer() }
                        }
                    }
                }
            }
            .padding(10)
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var bars: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 24, alignment: .top), count: max(1, min(2, block.columns ?? 1)))
        return VStack(alignment: .leading, spacing: 12) {
            ForEach((block.groups ?? []).indices, id: \.self) { g in
                let group = block.groups![g]
                VStack(alignment: .leading, spacing: 8) {
                    if let title = group.title { Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary) }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(group.items.indices, id: \.self) { i in BarRow(item: group.items[i]) }
                    }
                }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 12) {
            ForEach((block.rows ?? []).indices, id: \.self) { i in
                let row = block.rows![i]
                HStack {
                    Text(row.label).foregroundStyle(.secondary)
                    Spacer()
                    if let link = row.link {
                        Button(row.value) { emit(ToolbarEvent(action: "open", value: link)) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .fontWeight(.semibold)
                    } else {
                        Text(row.value).fontWeight(.semibold).monospacedDigit()
                    }
                }
            }
        }
    }

    private var list: some View {
        VStack(spacing: 10) {
            ForEach((block.items ?? []).indices, id: \.self) { i in
                let item = block.items![i]
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.name).lineLimit(1)
                        if let badge = item.badge {
                            Text(badge).font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Color.gray.opacity(0.15), in: Capsule())
                        }
                        Spacer()
                        Text(item.value).monospacedDigit()
                    }
                    if let fraction = item.fraction {
                        CapsuleBar(fraction: fraction, color: tint).frame(height: 4)
                    }
                }
            }
        }
    }

    private var ring: some View {
        let segments = block.segments ?? []
        return HStack(spacing: 20) {
            ZStack {
                DotRing(segments: segments.map { ($0.fraction, Color(hex: $0.color)) }, fraction: block.fraction ?? 0, tint: tint)
                VStack(spacing: 0) {
                    Text(block.label ?? "").font(.title3.bold()).monospacedDigit()
                    if let text = block.text { Text(text).font(.caption2).foregroundStyle(.secondary) }
                }
            }
            .frame(width: 140, height: 140)
            if !segments.isEmpty {
                VStack(spacing: 8) {
                    ForEach(segments, id: \.self) { s in
                        HStack(spacing: 6) {
                            Circle().fill(Color(hex: s.color)).frame(width: 8, height: 8)
                            Text(s.label)
                            Spacer()
                            Text(s.value).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var banner: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let caption = block.caption { Text(caption).font(.headline) }
                if let text = block.text { Text(text).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            Button(block.label ?? "") { emit(ToolbarEvent(action: "open", value: block.action)) }
                .buttonStyle(.borderedProminent)
                .tint(accentPink)
        }
    }
}

struct BarRow: View {
    let item: BarItem

    var body: some View {
        let color = Color(hex: item.color)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.label).lineLimit(1)
                if let note = item.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(width: 80, alignment: .leading)
            CapsuleBar(fraction: item.fraction, color: color).frame(height: 6)
            Text(item.value).monospacedDigit().frame(minWidth: 44, alignment: .trailing)
        }
    }
}

struct CapsuleBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.18))
                Capsule().fill(color).frame(width: geo.size.width * min(1, max(0, fraction)))
            }
        }
    }
}

struct SegmentBar: View {
    let segments: [Segment]

    var body: some View {
        GeometryReader { geo in
            let gaps = CGFloat(max(0, segments.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(segments, id: \.self) { s in
                    Capsule().fill(Color(hex: s.color))
                        .frame(width: max(0, (geo.size.width - gaps) * min(1, max(0, s.fraction))))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DotMatrixChart: View {
    let series: [ChartSeries]
    let max: Double
    let rows: Int
    let tint: Color
    private let columns = 60

    var body: some View {
        Canvas { context, size in
            let dx = size.width / CGFloat(columns), dy = size.height / CGFloat(rows)
            let r = Swift.min(dx, dy) * 0.3
            let count = series.map(\.values.count).max() ?? 0
            let offset = columns - Swift.min(columns, count)
            let scale = Swift.max(max, 1e-9)
            let colors = series.map { Color(hex: $0.color) }
            for c in 0..<columns {
                var bounds: [Int] = []
                if c >= offset {
                    let index = count - (columns - c)
                    var running = 0.0
                    for s in series {
                        running += index >= 0 && index < s.values.count ? Swift.max(0, s.values[index]) : 0
                        bounds.append(Swift.min(rows, Int((running / scale * Double(rows)).rounded())))
                    }
                }
                for row in 0..<rows {
                    let center = CGPoint(x: dx * (CGFloat(c) + 0.5), y: size.height - dy * (CGFloat(row) + 0.5))
                    let dot = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
                    let lit = bounds.firstIndex(where: { row < $0 })
                    context.fill(dot, with: .color(lit.map { colors[$0] } ?? tint.opacity(0.2)))
                }
            }
        }
    }
}

struct DotRing: View {
    let segments: [(Double, Color)]
    let fraction: Double
    let tint: Color

    private func color(at position: Double) -> Color {
        let unlit = Color.gray.opacity(0.22)
        if segments.isEmpty { return position < fraction ? tint : tint.opacity(0.18) }
        var running = 0.0
        for (share, color) in segments {
            running += share
            if position < running { return color }
        }
        return unlit
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = Swift.min(size.width, size.height) / 2
            let r = outer * 0.055
            for ring in 0..<3 {
                let radius = outer - r - CGFloat(ring) * r * 2.6
                let count = Int(2 * .pi * radius / (r * 2.6))
                guard count > 0 else { continue }
                for i in 0..<count {
                    let position = (Double(i) + 0.5) / Double(count)
                    let angle = position * 2 * .pi - .pi / 2
                    let point = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r)), with: .color(color(at: position)))
                }
            }
        }
    }
}

struct PageToolbarView: View {
    let props: ToolbarProps
    let emit: @MainActor (ToolbarEvent) -> Void
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: props.title, subtitle: props.subtitle) {
                HStack(spacing: 10) {
                    if let propsQuery = props.query {
                        TextField("Search", text: $query)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                            .onAppear { query = propsQuery }
                            .onChange(of: props.query) { if let q = props.query, q != query { query = q } }
                            .onChange(of: query) { if query != props.query { emit(ToolbarEvent(action: "search", value: query)) } }
                    }
                    if let segments = props.segments {
                        Picker("Show", selection: Binding(get: { segments.value }, set: { emit(ToolbarEvent(action: "segment", value: $0)) })) {
                            ForEach(segments.options, id: \.value) { Text($0.title).tag($0.value) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    ForEach(props.buttons, id: \.id) { button in
                        toolbarButton(button)
                    }
                }
            }
            if !props.notice.isEmpty {
                Text(props.notice).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.bottom, 8)
            }
        }
        .modifier(ConfirmDialogModifier(
            confirm: props.confirm,
            onConfirm: { emit(ToolbarEvent(action: "confirm", value: nil)) },
            onCancel: { emit(ToolbarEvent(action: "cancel", value: nil)) }
        ))
    }

    @ViewBuilder private func toolbarButton(_ button: ToolbarButton) -> some View {
        let view = Button { emit(ToolbarEvent(action: "button", value: button.id)) } label: {
            if let icon = button.icon { Label(button.title, systemImage: icon) } else { Text(button.title) }
        }
        .disabled(!button.enabled)
        if button.destructive {
            view.buttonStyle(.borderedProminent).tint(accentPink)
        } else {
            view
        }
    }
}

struct DataTableView: View {
    let props: TableProps
    let emit: @MainActor (TableEvent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ForEach(props.columns, id: \.key) { column in
                    Button { emit(TableEvent(action: "sort", key: column.key)) } label: {
                        HStack(spacing: 3) {
                            if column.numeric { Spacer(minLength: 0) }
                            Text(column.title).fontWeight(props.sort == column.key ? .semibold : .regular)
                            if props.sort == column.key {
                                Image(systemName: column.numeric != props.reversed ? "chevron.down" : "chevron.up")
                                    .font(.caption2.weight(.semibold))
                            }
                            if !column.numeric { Spacer(minLength: 0) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tableCell(column)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(props.rows.enumerated()), id: \.element.id) { index, row in
                        DataRowView(row: row, columns: props.columns, selected: row.id == props.selected, striped: index % 2 == 1)
                            .equatable()
                            .contentShape(Rectangle())
                            .onTapGesture { emit(TableEvent(action: "select", key: row.id)) }
                    }
                }
                .padding(.horizontal, 12)
            }
            Text(props.footer).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24).padding(.vertical, 8)
                .background(.bar)
        }
    }
}

struct DataRowView: View, Equatable {
    let row: TableRow
    let columns: [TableColumnSpec]
    let selected: Bool
    let striped: Bool

    var body: some View {
        HStack(spacing: 12) {
            ForEach(columns.indices, id: \.self) { i in
                let column = columns[i]
                HStack(spacing: 6) {
                    if i == 0, let level = row.level {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(row.expanded == true ? 90 : 0))
                            .opacity(row.expanded == nil ? 0 : 0.6)
                            .frame(width: 12)
                            .padding(.leading, CGFloat(level) * 18)
                    }
                    Text(i < row.cells.count ? row.cells[i] : "")
                        .lineLimit(1)
                        .monospacedDigit()
                        .foregroundStyle(selected ? Color.white : row.tone == column.key ? Color.orange : Color.primary)
                    if i == 0, let badge = row.badge {
                        Text(badge)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(selected ? Color.white : Color.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                }
                .tableCell(column)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(
            selected ? Color.accentColor : striped ? Color.primary.opacity(0.035) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
    }
}

private extension View {
    @ViewBuilder func tableCell(_ column: TableColumnSpec) -> some View {
        let alignment: Alignment = column.numeric ? .trailing : .leading
        if let width = column.width {
            frame(width: width, alignment: alignment)
        } else {
            frame(maxWidth: .infinity, alignment: alignment)
        }
    }
}

struct CleanupView: View {
    let props: CleanupProps
    let emit: @MainActor (CleanupEvent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: props.title, subtitle: props.subtitle) {
                Button { emit(CleanupEvent(action: "scan", kind: nil)) } label: { Image(systemName: "arrow.clockwise") }
                    .help("Scan again")
                    .disabled(props.phase == "scanning")
            }
            if !props.notice.isEmpty {
                Text(props.notice).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.bottom, 8)
            }
            ScrollView {
                VStack(spacing: 16) {
                    hero.padding(.horizontal, 24)
                    categories
                }
                .padding(.bottom, 24)
            }
        }
        .modifier(ConfirmDialogModifier(
            confirm: props.confirm,
            onConfirm: { emit(CleanupEvent(action: "confirm", kind: nil)) },
            onCancel: { emit(CleanupEvent(action: "cancel", kind: nil)) }
        ))
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 20) {
                IconTile(icon: "sparkles", tint: .orange, size: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Found to clean").font(.callout).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(props.found).font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(props.foundUnit).font(.title3).foregroundStyle(.secondary)
                    }
                    Text(props.chosen).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if props.phase == "scanning" { ProgressView().controlSize(.small) }
                Button(props.cleanTitle) { emit(CleanupEvent(action: "clean", kind: nil)) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(accentPink)
                    .disabled(!props.canClean)
            }
            LegendMatrix(legend: props.legend).frame(height: 160)
            FlowLayout {
                ForEach(props.legend, id: \.self) { entry in
                    HStack(spacing: 6) {
                        Circle().fill(Color(hex: entry.color)).frame(width: 8, height: 8)
                        Text(entry.label)
                        Text(entry.value).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
        .modifier(CardBackground())
    }

    private var categories: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                Text("Size").frame(width: 90, alignment: .trailing)
                Text("Files").frame(width: 70, alignment: .trailing)
                Text("Modified").frame(width: 110, alignment: .trailing)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            Divider()
            LazyVStack(spacing: 2) {
                ForEach(Array(props.rows.enumerated()), id: \.element.kind) { index, row in
                    CleanupRowView(row: row, striped: index % 2 == 1, emit: emit)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
    }
}

struct CleanupRowView: View {
    let row: CleanupRow
    let striped: Bool
    let emit: @MainActor (CleanupEvent) -> Void

    var body: some View {
        let color = Color(hex: row.color)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Group {
                        if row.empty {
                            Color.clear
                        } else {
                            Button { emit(CleanupEvent(action: "expand", kind: row.kind)) } label: {
                                Image(systemName: "chevron.right")
                                    .rotationEffect(.degrees(row.expanded ? 90 : 0))
                                    .foregroundStyle(.secondary)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(width: 16)
                    Group {
                        if row.empty {
                            Color.clear
                        } else {
                            Toggle("", isOn: Binding(get: { row.selected }, set: { _ in emit(CleanupEvent(action: "toggle", kind: row.kind)) }))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .tint(accentPink)
                        }
                    }
                    .frame(width: 20)
                    IconTile(icon: row.icon, tint: color, size: 22)
                    Text(row.title).fontWeight(.semibold)
                    Text(row.desc).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.size).monospacedDigit().frame(width: 90, alignment: .trailing)
                Text(row.files).monospacedDigit().frame(width: 70, alignment: .trailing)
                Text(row.modified).monospacedDigit().frame(width: 110, alignment: .trailing)
            }
            if row.selected && !row.empty && !row.note.isEmpty {
                Label(row.note, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 74)
            }
            if row.expanded {
                VStack(spacing: 4) {
                    ForEach(row.items.indices, id: \.self) { i in
                        HStack {
                            Text(row.items[i].name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(row.items[i].size).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
                .padding(.leading, 104)
                .padding(.trailing, 192)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(striped ? Color.primary.opacity(0.035) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct LegendMatrix: View {
    let legend: [CleanupLegend]
    private let rows = 14

    var body: some View {
        Canvas { context, size in
            let dy = size.height / CGFloat(rows)
            let columns = Swift.max(1, Int(size.width / dy))
            let dx = size.width / CGFloat(columns)
            let r = Swift.min(dx, dy) * 0.3
            let total = columns * rows
            let colors = legend.map { (Color(hex: $0.color), $0.fraction) }
            for i in 0..<total {
                let position = (Double(i) + 0.5) / Double(total)
                var running = 0.0
                var fill = Color.gray.opacity(0.2)
                for (color, share) in colors {
                    running += share
                    if position < running { fill = color; break }
                }
                let c = i / rows, row = i % rows
                let center = CGPoint(x: dx * (CGFloat(c) + 0.5), y: dy * (CGFloat(row) + 0.5))
                context.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)), with: .color(fill))
            }
        }
    }
}
