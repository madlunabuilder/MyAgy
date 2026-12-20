import AppKit
import SwiftUI

// MARK: - Token Dashboard

private struct NeedleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let cx: CGFloat = rect.midX
        let cy: CGFloat = rect.midY
        let len: CGFloat = min(rect.width, rect.height) * 0.40
        p.move(to: CGPoint(x: cx - 7, y: cy - 2.2))
        p.addLine(to: CGPoint(x: cx + len, y: cy))
        p.addLine(to: CGPoint(x: cx - 7, y: cy + 2.2))
        p.closeSubpath()
        return p
    }
}

private struct CompactSpeedometerCardView: View {
    let snap: TokenSnapshot

    private var maxScale: Double {
        let p = max(snap.peakTokS ?? 0, snap.currentTokS ?? 0)
        if p <= 100 { return 100 }
        if p <= 300 { return 300 }
        if p <= 500 { return 500 }
        if p <= 1000 { return 1000 }
        return ceil(p / 200.0) * 200.0
    }

    private func progressFor(_ val: Double?) -> Double {
        guard let v = val, maxScale > 0 else { return 0 }
        return min(1.0, max(0.0, v / maxScale))
    }

    private var contextBarColor: Color {
        if snap.contextUsedPct >= 92 { return PanelTheme.danger }
        if snap.contextUsedPct >= 80 { return PanelTheme.amber }
        return PanelTheme.accent
    }

    private var modelText: String {
        "\(snap.activeModelName)\(snap.activePhase.isEmpty ? "" : " " + snap.activePhase)"
    }

    private var avgText: String {
        snap.avgTokS.map { formatChineseRate($0) } ?? "-- Token/秒"
    }

    private var peakText: String {
        snap.peakTokS.map { formatChineseRate($0) } ?? "-- Token/秒"
    }

    private var contextLabelText: String {
        let used = formatChineseTokenString(snap.contextUsedFmt)
        let size = formatChineseTokenString(snap.contextSizeFmt)
        return "\(used) / \(size) · \(String(format: "%.1f", snap.contextUsedPct))%"
    }

    @ViewBuilder
    private func gaugeTicks(center: CGPoint) -> some View {
        let outerR: CGFloat = 49
        ForEach(0...16, id: \.self) { idx in
            let frac = Double(idx) / 16.0
            let deg = 150.0 + frac * 240.0
            let rad = CGFloat(deg * .pi / 180.0)
            let c: CGFloat = cos(rad)
            let s: CGFloat = sin(rad)
            let isMajor = (idx % 2 == 0)
            let tLen: CGFloat = isMajor ? 5.5 : 3.0
            let innerR: CGFloat = outerR - tLen
            let p1 = CGPoint(x: center.x + c * outerR, y: center.y + s * outerR)
            let p2 = CGPoint(x: center.x + c * innerR, y: center.y + s * innerR)
            Path { p in
                p.move(to: p1)
                p.addLine(to: p2)
            }
            .stroke(isMajor ? PanelTheme.text3 : PanelTheme.border, lineWidth: isMajor ? 1.2 : 0.8)
        }
    }

    @ViewBuilder
    private func gaugeMarkers(center: CGPoint, avgProg: Double, peakProg: Double) -> some View {
        let markerR: CGFloat = 59
        if snap.avgTokS != nil {
            let avgDeg = 150.0 + avgProg * 240.0
            let avgRad = CGFloat(avgDeg * .pi / 180.0)
            let ax: CGFloat = center.x + cos(avgRad) * markerR
            let ay: CGFloat = center.y + sin(avgRad) * markerR
            Circle()
                .stroke(PanelTheme.text2, lineWidth: 1.4)
                .frame(width: 5.5, height: 5.5)
                .position(x: ax, y: ay)
        }
        if snap.peakTokS != nil {
            let pkDeg = 150.0 + peakProg * 240.0
            let pkRad = CGFloat(pkDeg * .pi / 180.0)
            let px: CGFloat = center.x + cos(pkRad) * markerR
            let py: CGFloat = center.y + sin(pkRad) * markerR
            Circle()
                .fill(PanelTheme.accent)
                .frame(width: 6, height: 6)
                .position(x: px, y: py)
        }
    }

    private func gaugeView(curProg: Double, avgProg: Double, peakProg: Double) -> some View {
        let curText: String = snap.currentTokS.map { "\(Int(round($0)))" } ?? "--"
        let maxText = formatCompactTokens(Int(maxScale))
        let trimEnd: CGFloat = CGFloat((240.0 / 360.0) * curProg)
        let needleDeg: Double = 150.0 + curProg * 240.0
        let gaugeSize: CGFloat = 118
        let arcStroke: CGFloat = 8

        return ZStack {
            Circle()
                .trim(from: 0, to: 240.0 / 360.0)
                .stroke(PanelTheme.border, style: StrokeStyle(lineWidth: arcStroke, lineCap: .round))
                .rotationEffect(.degrees(150))
                .frame(width: gaugeSize, height: gaugeSize)

            Circle()
                .trim(from: 0, to: trimEnd)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: [
                            PanelTheme.accent.opacity(0.7),
                            PanelTheme.accent
                        ]),
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(240)
                    ),
                    style: StrokeStyle(lineWidth: arcStroke, lineCap: .round)
                )
                .rotationEffect(.degrees(150))
                .frame(width: gaugeSize, height: gaugeSize)
                .animation(.spring(response: 0.45, dampingFraction: 0.8), value: curProg)

            GeometryReader { geo in
                let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                ZStack {
                    gaugeTicks(center: center)
                    gaugeMarkers(center: center, avgProg: avgProg, peakProg: peakProg)
                }
            }
            .frame(width: gaugeSize, height: gaugeSize)

            NeedleShape()
                .fill(PanelTheme.text)
                .rotationEffect(.degrees(needleDeg))
                .frame(width: gaugeSize, height: gaugeSize)
                .animation(.spring(response: 0.45, dampingFraction: 0.8), value: curProg)

            Circle()
                .fill(PanelTheme.surface)
                .overlay(Circle().stroke(PanelTheme.accent, lineWidth: 2))
                .frame(width: 9, height: 9)

            VStack(spacing: 0) {
                Text(curText)
                    .font(PanelTheme.sys(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(PanelTheme.text)
                    .contentTransition(.numericText())
                Text("Token/秒")
                    .font(PanelTheme.sys(size: 9.0, weight: .medium, design: .monospaced))
                    .foregroundColor(PanelTheme.text2)
            }
            .offset(y: 33)

            HStack {
                Text("0")
                Spacer()
                Text(maxText)
            }
            .font(PanelTheme.sys(size: 8.5, design: .monospaced))
            .foregroundColor(PanelTheme.text4)
            .padding(.horizontal, 14)
            .offset(y: 44)
        }
        .frame(width: 124, height: 116)
    }

    private var statsColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            if snap.activeModelName != "—" {
                HStack(spacing: 5) {
                    Circle()
                        .fill(PanelTheme.accent)
                        .frame(width: 5, height: 5)
                    Text(modelText)
                        .font(PanelTheme.sys(size: 11.5, weight: .medium))
                        .foregroundColor(PanelTheme.text)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(PanelTheme.bg))
                .overlay(Capsule().strokeBorder(PanelTheme.border, lineWidth: 1))
            }

            VStack(spacing: 7) {
                HStack {
                    HStack(spacing: 5) {
                        Circle().stroke(PanelTheme.text2, lineWidth: 1.4).frame(width: 6, height: 6)
                        Text("均值")
                            .font(PanelTheme.sys(size: 11.5))
                            .foregroundColor(PanelTheme.text2)
                    }
                    Spacer()
                    Text(avgText)
                        .font(PanelTheme.sys(size: 13.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(PanelTheme.text)
                }

                Rectangle().fill(PanelTheme.separator).frame(height: 0.75)

                HStack {
                    HStack(spacing: 5) {
                        Circle().fill(PanelTheme.accent).frame(width: 6, height: 6)
                        Text("峰值")
                            .font(PanelTheme.sys(size: 11.5))
                            .foregroundColor(PanelTheme.text2)
                    }
                    Spacer()
                    Text(peakText)
                        .font(PanelTheme.sys(size: 13.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(PanelTheme.text)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var contextFuelView: some View {
        let barHeight: CGFloat = 6
        return VStack(spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "fuelpump")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text2)
                Text("上下文油箱")
                    .font(PanelTheme.sys(size: 11))
                    .foregroundColor(PanelTheme.text2)
                Spacer()
                if !snap.contextSizeFmt.isEmpty {
                    Text(contextLabelText)
                        .font(PanelTheme.sys(size: 11, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(PanelTheme.text)
                } else {
                    Text("—")
                        .font(PanelTheme.sys(size: 11, design: .monospaced))
                        .foregroundColor(PanelTheme.text4)
                }
            }

            GeometryReader { geo in
                let pct = min(1.0, max(0.0, snap.contextUsedPct / 100.0))
                let fillW: CGFloat = snap.contextSizeFmt.isEmpty ? 0 : max(4, geo.size.width * CGFloat(pct))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(PanelTheme.bg)
                        .frame(height: barHeight)
                        .overlay(Capsule().strokeBorder(PanelTheme.border, lineWidth: 0.8))
                    if fillW > 0 {
                        Capsule()
                            .fill(contextBarColor)
                            .frame(width: fillW, height: barHeight)
                    }
                }
            }
            .frame(height: barHeight)
        }
    }

    var body: some View {
        let curProg = progressFor(snap.currentTokS)
        let avgProg = progressFor(snap.avgTokS)
        let peakProg = progressFor(snap.peakTokS)

        VStack(spacing: 10) {
            HStack(spacing: 14) {
                gaugeView(curProg: curProg, avgProg: avgProg, peakProg: peakProg)
                statsColumn
            }

            contextFuelView
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous).fill(PanelTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous).strokeBorder(PanelTheme.border, lineWidth: 1))
    }
}

private struct DailyTokenBarChartView: View {
    let points: [DailyTokenPoint]
    @State private var hoveredId: String? = nil

    private var maxTokens: Int {
        max(1, points.map { $0.totalTokens }.max() ?? 1)
    }

    private var todayId: String {
        formatLocalDayKey(Date())
    }

    private var hoveredPoint: DailyTokenPoint? {
        guard let hid = hoveredId else { return nil }
        return points.first(where: { $0.id == hid })
    }

    private var peakPoint: DailyTokenPoint? {
        points.max(by: { $0.totalTokens < $1.totalTokens })
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Text("每日消耗趋势")
                .font(PanelTheme.sys(size: 12, weight: .semibold))
                .foregroundColor(PanelTheme.text)
            Spacer()
            if let pt = hoveredPoint {
                Text("\(formatChineseMonthDay(pt.dateLabel)) · \(formatCompactTokens(pt.totalTokens)) · \(formatCNY(pt.costUSD))")
                    .font(PanelTheme.sys(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(PanelTheme.accent)
                    .lineLimit(1)
            } else if let pk = peakPoint, pk.totalTokens > 0 {
                Text("近 \(points.count) 日峰值 \(formatChineseMonthDay(pk.dateLabel)) · \(formatCompactTokens(pk.totalTokens))")
                    .font(PanelTheme.sys(size: 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(PanelTheme.text2)
                    .lineLimit(1)
            } else {
                Text("暂无消耗记录")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text4)
            }
        }
    }

    private var gridLines: some View {
        let gridHeight: CGFloat = 92
        let topPad: CGFloat = 12
        let lineH: CGFloat = 0.75
        return VStack(spacing: 0) {
            Rectangle().fill(PanelTheme.border.opacity(0.65)).frame(height: lineH)
            Spacer()
            Rectangle().fill(PanelTheme.border.opacity(0.45)).frame(height: lineH)
            Spacer()
            Rectangle().fill(PanelTheme.border.opacity(0.85)).frame(height: lineH)
        }
        .frame(height: gridHeight)
        .padding(.top, topPad)
    }

    private func barColumn(idx: Int, pt: DailyTokenPoint, currentTodayId: String) -> some View {
        let isHovered = (hoveredId == pt.id)
        let isToday = (pt.id == currentTodayId)
        let maxBarH: CGFloat = 88.0
        let barAreaH: CGFloat = 96.0
        let barHeight: CGFloat = pt.totalTokens > 0
            ? max(6.0, CGFloat(pt.totalTokens) / CGFloat(maxTokens) * maxBarH)
            : 2.0
        let barColor: Color = isHovered
            ? PanelTheme.accent
            : (isToday ? PanelTheme.accent.opacity(0.65) : PanelTheme.barNeutral)
        let barOpacity: Double = (hoveredId != nil && !isHovered) ? 0.50 : 1.0
        let showLabel = (points.count <= 7) || (idx % 2 == 0) || (idx == points.count - 1) || isHovered
        let barRadius: CGFloat = pt.totalTokens > 0 ? 3.5 : 1.0

        return VStack(spacing: 4) {
            ZStack(alignment: .bottom) {
                if isHovered {
                    Rectangle()
                        .fill(PanelTheme.border)
                        .frame(width: 0.75, height: barAreaH)
                }
                RoundedRectangle(cornerRadius: barRadius, style: .continuous)
                    .fill(pt.totalTokens > 0 ? barColor : PanelTheme.border)
                    .opacity(barOpacity)
                    .frame(height: barHeight)
            }
            .frame(height: barAreaH, alignment: .bottom)

            Text(showLabel ? pt.dateLabel : " ")
                .font(PanelTheme.sys(size: 8.5, weight: isHovered ? .semibold : .regular, design: .monospaced))
                .foregroundColor(isHovered ? PanelTheme.text : PanelTheme.text4)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredId = pt.id
            } else if hoveredId == pt.id {
                hoveredId = nil
            }
        }
    }

    private var barsRow: some View {
        let currentTodayId = todayId
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(points.enumerated()), id: \.element.id) { idx, pt in
                barColumn(idx: idx, pt: pt, currentTodayId: currentTodayId)
            }
        }
        .padding(.top, 8)
    }

    var body: some View {
        let chartHeight: CGFloat = 120
        return VStack(alignment: .leading, spacing: 8) {
            headerRow

            ZStack(alignment: .topLeading) {
                gridLines

                Text(formatCompactTokens(maxTokens))
                    .font(PanelTheme.sys(size: 8.5, design: .monospaced))
                    .foregroundColor(PanelTheme.text4)
                    .padding(.top, 0)

                barsRow
            }
            .frame(height: chartHeight)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous).fill(PanelTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous).strokeBorder(PanelTheme.border, lineWidth: 1))
    }
}

private struct UnifiedMetricTileView: View {
    let icon: String
    let title: String
    let value: String
    let subtitle: String
    var badgeText: String? = nil
    var isAccentValue: Bool = false
    var tileHeight: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(PanelTheme.sys(size: 10))
                    .foregroundColor(PanelTheme.text2)
                Text(title)
                    .font(PanelTheme.sys(size: 11, weight: .medium))
                    .foregroundColor(PanelTheme.text2)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let badge = badgeText {
                    Text(badge)
                        .font(PanelTheme.sys(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(PanelTheme.sage)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(PanelTheme.sage.opacity(0.14)))
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .font(PanelTheme.sys(size: 17, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(isAccentValue ? PanelTheme.accent : PanelTheme.text)
                    .contentTransition(.numericText())
                Spacer(minLength: 2)
                Text(subtitle)
                    .font(PanelTheme.sys(size: 9.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(PanelTheme.text4)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, minHeight: tileHeight, maxHeight: tileHeight, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous).fill(PanelTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous).strokeBorder(PanelTheme.border, lineWidth: 1))
    }
}

private struct UnifiedPricingCardView: View {
    let snap: TokenSnapshot
    let maxListRows: Int

    private func dotColorFor(index: Int) -> Color {
        let palette = [
            PanelTheme.accent,
            Color(red: 0.761, green: 0.659, blue: 0.471),
            Color(red: 0.541, green: 0.608, blue: 0.659),
            PanelTheme.sage
        ]
        return palette[index % palette.count]
    }

    private var headerRow: some View {
        HStack(spacing: 5) {
            Text("预估费用（人民币）")
                .font(PanelTheme.sys(size: 11.5, weight: .medium))
                .foregroundColor(PanelTheme.text2)
            Image(systemName: "info.circle")
                .font(PanelTheme.sys(size: 10.5))
                .foregroundColor(PanelTheme.text4)
                .help("按 2026 官方公开 API 输入 / 缓存读取 / 输出刊例价及参考汇率折算为人民币")
            Spacer()
            if snap.savedByCacheUSD > 0 {
                HStack(spacing: 5) {
                    Text("缓存节省 \(formatCNY(snap.savedByCacheUSD))")
                        .font(PanelTheme.sys(size: 10.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(PanelTheme.text2)
                    Text(String(format: "省 %.0f%%", snap.savedRatePct))
                        .font(PanelTheme.sys(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(PanelTheme.sage)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(PanelTheme.sage.opacity(0.14)))
                }
            }
        }
    }

    private var costSummaryRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(formatCNY(snap.totalCostUSD))
                .font(PanelTheme.sys(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(PanelTheme.text)
                .contentTransition(.numericText())

            Text("≈ \(formatUSD(snap.totalCostUSD))")
                .font(PanelTheme.sys(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(PanelTheme.text2)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(PanelTheme.bg))
                .overlay(Capsule().strokeBorder(PanelTheme.border, lineWidth: 1))

            Spacer()
        }
    }

    private var breakdownList: some View {
        let dotSize: CGFloat = 6
        let costColW: CGFloat = 66
        let rowH: CGFloat = 20
        return VStack(spacing: 4) {
            ForEach(Array(snap.modelBreakdown.prefix(maxListRows).enumerated()), id: \.element.id) { idx, item in
                HStack(spacing: 7) {
                    Circle()
                        .fill(dotColorFor(index: idx))
                        .frame(width: dotSize, height: dotSize)
                    Text(item.displayName)
                        .font(PanelTheme.sys(size: 11.5))
                        .foregroundColor(PanelTheme.text)
                        .lineLimit(1)
                    Spacer()
                    Text(formatCompactTokens(item.totalTokens))
                        .font(PanelTheme.sys(size: 10.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(PanelTheme.text4)
                    Text(formatCNY(item.costUSD))
                        .font(PanelTheme.sys(size: 11.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(PanelTheme.text)
                        .frame(width: costColW, alignment: .trailing)
                }
                .frame(height: rowH)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow
            costSummaryRow

            if !snap.modelBreakdown.isEmpty {
                Rectangle().fill(PanelTheme.separator).frame(height: 0.75)
                breakdownList
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous).fill(PanelTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous).strokeBorder(PanelTheme.border, lineWidth: 1))
    }
}

struct TokenInspectorView: View {
    @ObservedObject var store: TokenMetricsStore
    let onClose: () -> Void
    @State private var isSpinning = false

    private var snap: TokenSnapshot { store.snapshot }

    private var headerSubtitle: String {
        if snap.scope == .currentSession {
            return snap.sessionTitle
        }
        return "统计覆盖 \(snap.conversationCount) 个会话"
    }

    private var scopePicker: some View {
        let segH: CGFloat = 22
        let segRadius: CGFloat = 5
        let boxRadius: CGFloat = 7
        return HStack(spacing: 2) {
            ForEach(MetricsScope.allCases) { s in
                let selected = (store.scope == s)
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        store.scope = s
                    }
                } label: {
                    Text(s.rawValue)
                        .font(PanelTheme.sys(size: 10.5, weight: selected ? .medium : .regular))
                        .foregroundColor(selected ? PanelTheme.text : PanelTheme.text2)
                        .padding(.horizontal, 8)
                        .frame(height: segH)
                        .background(
                            RoundedRectangle(cornerRadius: segRadius, style: .continuous)
                                .fill(selected ? PanelTheme.border : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: boxRadius, style: .continuous).fill(PanelTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: boxRadius, style: .continuous).strokeBorder(PanelTheme.border, lineWidth: 1))
    }

    private var refreshButton: some View {
        let btnSize: CGFloat = 24
        return Button {
            withAnimation(.easeInOut(duration: 0.45)) { isSpinning.toggle() }
            store.refresh(force: true)
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(PanelTheme.sys(size: 11, weight: .medium))
                .foregroundColor(PanelTheme.text2)
                .frame(width: btnSize, height: btnSize)
                .background(Circle().fill(PanelTheme.surface))
                .overlay(Circle().strokeBorder(PanelTheme.border, lineWidth: 1))
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
        }
        .buttonStyle(.plain)
        .help("刷新统计")
    }

    private var metricsGrid: some View {
        let tileH: CGFloat = (snap.scope == .today) ? 62 : 54
        let gridSpacing: CGFloat = 8
        let columns = [
            GridItem(.flexible(), spacing: gridSpacing),
            GridItem(.flexible(), spacing: gridSpacing)
        ]
        return LazyVGrid(columns: columns, spacing: gridSpacing) {
            UnifiedMetricTileView(
                icon: "arrow.down",
                title: "新输入",
                value: formatCompactTokens(snap.inputTokens),
                subtitle: formatCommaNumber(snap.inputTokens),
                tileHeight: tileH
            )
            UnifiedMetricTileView(
                icon: "arrow.up",
                title: "模型输出",
                value: formatCompactTokens(snap.outputTokens),
                subtitle: formatCommaNumber(snap.outputTokens),
                tileHeight: tileH
            )
            UnifiedMetricTileView(
                icon: "bolt",
                title: "缓存命中",
                value: formatCompactTokens(snap.cacheReadTokens),
                subtitle: formatCommaNumber(snap.cacheReadTokens),
                badgeText: String(format: "命中 %.1f%%", snap.cacheHitRatePct),
                tileHeight: tileH
            )
            UnifiedMetricTileView(
                icon: "sum",
                title: "总计用量",
                value: formatCompactTokens(snap.totalTokens),
                subtitle: formatCommaNumber(snap.totalTokens),
                isAccentValue: true,
                tileHeight: tileH
            )
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            InspectorHeaderBar(
                title: "用量统计",
                subtitle: headerSubtitle,
                onClose: onClose
            ) {
                scopePicker
                refreshButton
            }

            Rectangle().fill(PanelTheme.border).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if snap.scope == .currentSession {
                        CompactSpeedometerCardView(snap: snap)
                    } else if snap.scope == .allTime {
                        DailyTokenBarChartView(points: snap.dailySeries)
                    }

                    metricsGrid

                    UnifiedPricingCardView(
                        snap: snap,
                        maxListRows: snap.scope == .today ? 6 : 10
                    )
                }
                .padding(.horizontal, PanelTheme.pad)
                .padding(.top, 10)
                .padding(.bottom, 14)
            }
        }
    }
}
