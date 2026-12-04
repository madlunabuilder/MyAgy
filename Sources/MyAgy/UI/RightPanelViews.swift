import AppKit
import SwiftUI

enum RightInspectorTab: Equatable {
    case tokens
    case appearance
}

final class RightInspectorState: ObservableObject {
    @Published var activeTab: RightInspectorTab = .tokens
    @Published var presetMode: String = "custom"
    @Published var barStyle: String = "full"
    @Published var selectedThemeId: ThemeID = .claudeCode
    @Published var terminalFontSize: Int = 13
    @Published var uiFontFamily: String = ""
    @Published var uiFontSize: Int = 13
    @Published var terminalFontFamily: String = ""
    @Published var activeTheme: AppTheme = ThemeID.claudeCode.theme {
        didSet {
            PanelTheme.current = activeTheme
        }
    }

    var onClose: (() -> Void)?
    var onSetPresetMode: ((String) -> Void)?
    var onSetBarStyle: ((String) -> Void)?
    var onSelectTheme: ((ThemeID) -> Void)?
    var onAdjustFontSize: ((Int) -> Void)?
    var onSetUIFontFamily: ((String) -> Void)?
    var onAdjustUIFontSize: ((Int) -> Void)?
    var onSetTerminalFontFamily: ((String) -> Void)?
}

// MARK: - Panel Palette (Follows Active AppTheme)

private enum PanelTheme {
    static var current: AppTheme = ThemeID.claudeCode.theme

    static var bg: Color         { Color(nsColor: current.sidebarBackground) }
    static var surface: Color    { Color(nsColor: current.cardBackground) }
    static var border: Color     { Color(nsColor: current.borderColor) }
    static var separator: Color  { border.opacity(0.75) }
    static var accent: Color     { Color(nsColor: current.accentColor) }
    static var accentSoft: Color { accent.opacity(0.14) }
    static var text: Color       { Color(nsColor: current.primaryText) }
    static var text2: Color      { Color(nsColor: current.secondaryText) }
    static var text3: Color      { Color(nsColor: current.secondaryText).opacity(0.65) }
    static var text4: Color      { Color(nsColor: current.idleColor) }
    static var barNeutral: Color { Color(nsColor: current.borderColor) }
    static var sage: Color       { Color(nsColor: current.runningColor) }
    static var amber: Color      { Color(nsColor: current.exitedColor) }
    static var danger: Color {
        current.isDark
            ? Color(red: 229.0 / 255.0, green: 83.0 / 255.0, blue: 75.0 / 255.0)
            : Color(red: 198.0 / 255.0, green: 59.0 / 255.0, blue: 50.0 / 255.0)
    }
    static var hover: Color      { Color(nsColor: current.primaryText).opacity(0.05) }

    static let cardRadius: CGFloat = 10
    static let innerRadius: CGFloat = 6
    static let pad: CGFloat = 16
    static let sectionGap: CGFloat = 16

    static func sys(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        let s = (size * AppFonts.scale * 2).rounded() / 2
        if design == .default, !AppFonts.uiFamily.isEmpty {
            return Font.custom(AppFonts.uiFamily, size: s).weight(weight)
        }
        return .system(size: s, weight: weight, design: design)
    }
}

// MARK: - Root Right Inspector View

struct RightInspectorRootView: View {
    @ObservedObject var state: RightInspectorState
    @ObservedObject var metricsStore: TokenMetricsStore

    var body: some View {
        ZStack {
            switch state.activeTab {
            case .tokens:
                TokenInspectorView(store: metricsStore, onClose: { state.onClose?() })
            case .appearance:
                AppearanceInspectorView(state: state)
            }
        }
        .id("\(state.activeTheme.id.rawValue)|\(state.presetMode)|\(state.uiFontFamily)|\(state.uiFontSize)")
        .environment(\.colorScheme, state.activeTheme.isDark ? .dark : .light)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PanelTheme.bg)
    }
}

// MARK: - Token Dashboard (Ported from menubar/AgyMenuBar.swift)

private struct NeedleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let cx = rect.midX
        let cy = rect.midY
        let len = min(rect.width, rect.height) * 0.40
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
        snap.avgTokS.map { "\(String(format: "%.1f", $0)) tok/s" } ?? "-- tok/s"
    }

    private var peakText: String {
        snap.peakTokS.map { "\(String(format: "%.1f", $0)) tok/s" } ?? "-- tok/s"
    }

    private var contextLabelText: String {
        "\(snap.contextUsedFmt) / \(snap.contextSizeFmt) · \(String(format: "%.1f", snap.contextUsedPct))%"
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
        let maxText = "\(Int(maxScale))"
        let trimEnd = (240.0 / 360.0) * curProg
        let needleDeg = 150.0 + curProg * 240.0

        return ZStack {
            Circle()
                .trim(from: 0, to: 240.0 / 360.0)
                .stroke(PanelTheme.border, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(150))
                .frame(width: 118, height: 118)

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
                    style: StrokeStyle(lineWidth: 8, lineCap: .round)
                )
                .rotationEffect(.degrees(150))
                .frame(width: 118, height: 118)
                .animation(.spring(response: 0.45, dampingFraction: 0.8), value: curProg)

            GeometryReader { geo in
                let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                ZStack {
                    gaugeTicks(center: center)
                    gaugeMarkers(center: center, avgProg: avgProg, peakProg: peakProg)
                }
            }
            .frame(width: 118, height: 118)

            NeedleShape()
                .fill(PanelTheme.text)
                .rotationEffect(.degrees(needleDeg))
                .frame(width: 118, height: 118)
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
                Text("tok/s")
                    .font(PanelTheme.sys(size: 9.5, weight: .medium, design: .monospaced))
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
        VStack(spacing: 5) {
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
                        .frame(height: 6)
                        .overlay(Capsule().strokeBorder(PanelTheme.border, lineWidth: 0.8))
                    if fillW > 0 {
                        Capsule()
                            .fill(contextBarColor)
                            .frame(width: fillW, height: 6)
                    }
                }
            }
            .frame(height: 6)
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
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }

    private var hoveredPoint: DailyTokenPoint? {
        guard let hid = hoveredId else { return nil }
        return points.first(where: { $0.id == hid })
    }

    private var peakPoint: DailyTokenPoint? {
        points.max(by: { $0.totalTokens < $1.totalTokens })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("每日消耗趋势")
                    .font(PanelTheme.sys(size: 12, weight: .semibold))
                    .foregroundColor(PanelTheme.text)
                Spacer()
                if let pt = hoveredPoint {
                    Text("\(pt.dateLabel) · \(formatCompactTokens(pt.totalTokens)) · \(formatUSD(pt.costUSD))")
                        .font(PanelTheme.sys(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(PanelTheme.accent)
                        .lineLimit(1)
                } else if let pk = peakPoint, pk.totalTokens > 0 {
                    Text("近 \(points.count) 日峰值 \(pk.dateLabel) · \(formatCompactTokens(pk.totalTokens))")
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

            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    Rectangle().fill(PanelTheme.border.opacity(0.65)).frame(height: 0.75)
                    Spacer()
                    Rectangle().fill(PanelTheme.border.opacity(0.45)).frame(height: 0.75)
                    Spacer()
                    Rectangle().fill(PanelTheme.border.opacity(0.85)).frame(height: 0.75)
                }
                .frame(height: 92)
                .padding(.top, 12)

                Text(formatCompactTokens(maxTokens))
                    .font(PanelTheme.sys(size: 8.5, design: .monospaced))
                    .foregroundColor(PanelTheme.text4)
                    .padding(.top, 0)

                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(Array(points.enumerated()), id: \.element.id) { idx, pt in
                        let isHovered = (hoveredId == pt.id)
                        let isToday = (pt.id == todayId)
                        let barHeight: CGFloat = pt.totalTokens > 0
                            ? max(6, CGFloat(pt.totalTokens) / CGFloat(maxTokens) * 88.0)
                            : 2.0
                        let barColor: Color = isHovered
                            ? PanelTheme.accent
                            : (isToday ? PanelTheme.accent.opacity(0.65) : PanelTheme.barNeutral)
                        let barOpacity: Double = (hoveredId != nil && !isHovered) ? 0.50 : 1.0
                        let showLabel = (points.count <= 7) || (idx % 2 == 0) || (idx == points.count - 1) || isHovered

                        VStack(spacing: 4) {
                            ZStack(alignment: .bottom) {
                                if isHovered {
                                    Rectangle()
                                        .fill(PanelTheme.border)
                                        .frame(width: 0.75, height: 96)
                                }
                                RoundedRectangle(cornerRadius: pt.totalTokens > 0 ? 3.5 : 1, style: .continuous)
                                    .fill(pt.totalTokens > 0 ? barColor : PanelTheme.border)
                                    .opacity(barOpacity)
                                    .frame(height: barHeight)
                            }
                            .frame(height: 96, alignment: .bottom)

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
                }
                .padding(.top, 8)
            }
            .frame(height: 120)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text("官方刊例价折算")
                    .font(PanelTheme.sys(size: 11.5, weight: .medium))
                    .foregroundColor(PanelTheme.text2)
                Image(systemName: "info.circle")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text4)
                    .help("按 2026 官方公开 API 输入 / 缓存读取 / 输出刊例价估算折算")
                Spacer()
                if snap.savedByCacheUSD > 0 {
                    HStack(spacing: 5) {
                        Text("缓存节省 \(formatUSD(snap.savedByCacheUSD))")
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

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(formatUSD(snap.totalCostUSD))
                    .font(PanelTheme.sys(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(PanelTheme.text)
                    .contentTransition(.numericText())

                Text("≈ \(formatCNY(snap.totalCostUSD))")
                    .font(PanelTheme.sys(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(PanelTheme.text2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(PanelTheme.bg))
                    .overlay(Capsule().strokeBorder(PanelTheme.border, lineWidth: 1))

                Spacer()
            }

            if !snap.modelBreakdown.isEmpty {
                Rectangle().fill(PanelTheme.separator).frame(height: 0.75)

                VStack(spacing: 4) {
                    ForEach(Array(snap.modelBreakdown.prefix(maxListRows).enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: 7) {
                            Circle()
                                .fill(dotColorFor(index: idx))
                                .frame(width: 6, height: 6)
                            Text(item.displayName)
                                .font(PanelTheme.sys(size: 11.5))
                                .foregroundColor(PanelTheme.text)
                                .lineLimit(1)
                            Spacer()
                            Text(formatCompactTokens(item.totalTokens))
                                .font(PanelTheme.sys(size: 10.5, design: .monospaced))
                                .monospacedDigit()
                                .foregroundColor(PanelTheme.text4)
                            Text(formatUSD(item.costUSD))
                                .font(PanelTheme.sys(size: 11.5, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundColor(PanelTheme.text)
                                .frame(width: 58, alignment: .trailing)
                        }
                        .frame(height: 20)
                    }
                }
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Token 仪表盘")
                        .font(PanelTheme.sys(size: 15, weight: .semibold))
                        .foregroundColor(PanelTheme.text)
                    Text(headerSubtitle)
                        .font(PanelTheme.sys(size: 11))
                        .foregroundColor(PanelTheme.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 6)

                HStack(spacing: 2) {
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
                                .frame(height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(selected ? PanelTheme.border : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(PanelTheme.surface))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PanelTheme.border, lineWidth: 1))

                Button {
                    withAnimation(.easeInOut(duration: 0.45)) { isSpinning.toggle() }
                    store.refresh(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(PanelTheme.sys(size: 11, weight: .medium))
                        .foregroundColor(PanelTheme.text2)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(PanelTheme.surface))
                        .overlay(Circle().strokeBorder(PanelTheme.border, lineWidth: 1))
                        .rotationEffect(.degrees(isSpinning ? 360 : 0))
                }
                .buttonStyle(.plain)
                .help("刷新统计")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(PanelTheme.sys(size: 10.5, weight: .semibold))
                        .foregroundColor(PanelTheme.text2)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(PanelTheme.surface))
                        .overlay(Circle().strokeBorder(PanelTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("收起面板")
            }
            .frame(minHeight: 50)
            .padding(.horizontal, PanelTheme.pad)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle().fill(PanelTheme.border).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if snap.scope == .currentSession {
                        CompactSpeedometerCardView(snap: snap)
                    } else if snap.scope == .allTime {
                        DailyTokenBarChartView(points: snap.dailySeries)
                    }

                    let tileH: CGFloat = (snap.scope == .today) ? 62 : 54
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        UnifiedMetricTileView(
                            icon: "arrow.down",
                            title: "新输入 (Input)",
                            value: formatCompactTokens(snap.inputTokens),
                            subtitle: formatCommaNumber(snap.inputTokens),
                            tileHeight: tileH
                        )
                        UnifiedMetricTileView(
                            icon: "arrow.up",
                            title: "模型输出 (Output)",
                            value: formatCompactTokens(snap.outputTokens),
                            subtitle: formatCommaNumber(snap.outputTokens),
                            tileHeight: tileH
                        )
                        UnifiedMetricTileView(
                            icon: "bolt",
                            title: "缓存命中 (Cache)",
                            value: formatCompactTokens(snap.cacheReadTokens),
                            subtitle: formatCommaNumber(snap.cacheReadTokens),
                            badgeText: String(format: "命中 %.1f%%", snap.cacheHitRatePct),
                            tileHeight: tileH
                        )
                        UnifiedMetricTileView(
                            icon: "sum",
                            title: "总计吞吐 (Total)",
                            value: formatCompactTokens(snap.totalTokens),
                            subtitle: formatCommaNumber(snap.totalTokens),
                            isAccentValue: true,
                            tileHeight: tileH
                        )
                    }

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

// MARK: - Appearance & Theme Inspector (Ported from menubar/AgyMenuBar.swift)

private struct PanelSectionCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(PanelTheme.sys(size: 11, weight: .medium))
                .tracking(0.2)
                .foregroundColor(PanelTheme.text3)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                content()
            }
            .background(
                RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                    .fill(PanelTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                    .strokeBorder(PanelTheme.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous))
        }
    }
}

private struct ModeChoiceCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let isSelected: Bool
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(PanelTheme.sys(size: 12.5, weight: .medium))
                            .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text2)
                        Text(title)
                            .font(PanelTheme.sys(size: 12.5, weight: .semibold))
                            .foregroundColor(PanelTheme.text)
                            .lineLimit(1)
                    }
                    Spacer()
                    Circle()
                        .fill(isSelected ? PanelTheme.accent : Color.clear)
                        .frame(width: 10, height: 10)
                        .overlay(
                            Circle()
                                .strokeBorder(isSelected ? PanelTheme.accent : PanelTheme.border, lineWidth: 1.5)
                        )
                }

                Text(subtitle)
                    .font(PanelTheme.sys(size: 11))
                    .foregroundColor(PanelTheme.text2)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                    .fill(isHovered && !isSelected ? PanelTheme.hover : PanelTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                    .strokeBorder(isSelected ? PanelTheme.accent : PanelTheme.border, lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct BarStyleThumbnailCard: View {
    let styleId: String
    let label: String
    let isSelected: Bool
    let ns: Namespace.ID
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                        .fill(PanelTheme.bg)
                        .frame(height: 52)
                        .overlay(
                            RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                                .strokeBorder(PanelTheme.border, lineWidth: 1)
                        )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 1).fill(PanelTheme.text3.opacity(0.45)).frame(width: 34, height: 3)
                            RoundedRectangle(cornerRadius: 1).fill(PanelTheme.text3.opacity(0.25)).frame(width: 20, height: 3)
                        }
                        .padding(.bottom, styleId == "hidden" ? 8 : 6)

                        if styleId == "full" {
                            RoundedRectangle(cornerRadius: 1).fill(PanelTheme.accent).frame(maxWidth: .infinity, maxHeight: 2.5)
                            RoundedRectangle(cornerRadius: 1).fill(PanelTheme.text2.opacity(0.55)).frame(width: 68, height: 2.5)
                        } else if styleId == "compact" {
                            RoundedRectangle(cornerRadius: 1).fill(PanelTheme.accent).frame(maxWidth: .infinity, maxHeight: 2.5)
                        } else {
                            RoundedRectangle(cornerRadius: 1).fill(PanelTheme.text3.opacity(0.6)).frame(width: 5, height: 9)
                        }
                    }
                    .padding(8)

                    if isSelected {
                        RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                            .strokeBorder(PanelTheme.accent, lineWidth: 1.5)
                            .frame(height: 52)
                            .matchedGeometryEffect(id: "barStyleSel", in: ns)
                    }
                }

                Text(label)
                    .font(PanelTheme.sys(size: 11, weight: isSelected ? .medium : .regular))
                    .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text2)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

private struct ThemeSwatchCard: View {
    let themeId: ThemeID
    let label: String
    let cardBg: Color
    let fg: Color
    let cursorColor: Color
    let isSelected: Bool
    let ns: Namespace.ID
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                        .fill(cardBg)
                        .frame(height: 52)
                        .overlay(
                            RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                                .strokeBorder(PanelTheme.border, lineWidth: 1)
                        )

                    HStack(spacing: 3) {
                        Text("~ $ agy")
                            .font(PanelTheme.sys(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(fg)
                        Rectangle()
                            .fill(cursorColor)
                            .frame(width: 5, height: 11)
                    }

                    if isSelected {
                        RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                            .strokeBorder(PanelTheme.accent, lineWidth: 1.5)
                            .frame(height: 52)
                            .matchedGeometryEffect(id: "themeSwatchSel", in: ns)
                    }
                }

                Text(label)
                    .font(PanelTheme.sys(size: 11, weight: isSelected ? .medium : .regular))
                    .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

private extension Color {
    init(rgbHex: UInt32) {
        self.init(
            red: Double((rgbHex >> 16) & 0xFF) / 255.0,
            green: Double((rgbHex >> 8) & 0xFF) / 255.0,
            blue: Double(rgbHex & 0xFF) / 255.0
        )
    }
}

private struct PaletteTokenItem: Identifiable {
    let id: String
    let label: String
    let hex: String
    let rgbHex: UInt32

    init(label: String, hex: String, rgbHex: UInt32) {
        self.id = label + hex
        self.label = label
        self.hex = hex
        self.rgbHex = rgbHex
    }
}

private struct PaletteChipCell: View {
    let item: PaletteTokenItem

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(Color(rgbHex: item.rgbHex))
                .frame(width: 12, height: 12)
                .overlay(
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .strokeBorder(PanelTheme.border, lineWidth: 0.75)
                )

            Text(item.label)
                .font(PanelTheme.sys(size: 10.5))
                .foregroundColor(PanelTheme.text2)
                .lineLimit(1)

            Spacer(minLength: 2)

            Text(item.hex)
                .font(PanelTheme.sys(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(PanelTheme.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                .fill(PanelTheme.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                .strokeBorder(PanelTheme.border.opacity(0.8), lineWidth: 0.75)
        )
    }
}

private struct ThemePaletteRecordView: View {
    let themeId: ThemeID

    @State private var copiedPalette: Bool = false
    @State private var resetCopyWorkItem: DispatchWorkItem? = nil

    private static let coreTokens: [PaletteTokenItem] = [
        PaletteTokenItem(label: "画布底色", hex: "#1F1E1D", rgbHex: 0x1F1E1D),
        PaletteTokenItem(label: "主文本色", hex: "#F4F3EE", rgbHex: 0xF4F3EE),
        PaletteTokenItem(label: "品牌陶土 / 光标", hex: "#D97757", rgbHex: 0xD97757),
        PaletteTokenItem(label: "选区高亮", hex: "#4A3228", rgbHex: 0x4A3228)
    ]

    private static let semanticTokens: [PaletteTokenItem] = [
        PaletteTokenItem(label: "提示符 / 代码", hex: "#E08363", rgbHex: 0xE08363),
        PaletteTokenItem(label: "用户提问", hex: "#E8C4A8", rgbHex: 0xE8C4A8),
        PaletteTokenItem(label: "成功 / 新增", hex: "#4EBA65", rgbHex: 0x4EBA65),
        PaletteTokenItem(label: "工具动作", hex: "#D9A45B", rgbHex: 0xD9A45B),
        PaletteTokenItem(label: "错误 / 删除", hex: "#E5534B", rgbHex: 0xE5534B),
        PaletteTokenItem(label: "思考 / 分隔", hex: "#ADA79E", rgbHex: 0xADA79E)
    ]

    private static let ansiHexes: [(Int, String, UInt32)] = [
        (0, "#2B2A27", 0x2B2A27),
        (1, "#E5534B", 0xE5534B),
        (2, "#4EBA65", 0x4EBA65),
        (3, "#D9A45B", 0xD9A45B),
        (4, "#E8C4A8", 0xE8C4A8),
        (5, "#C98296", 0xC98296),
        (6, "#5BA8A0", 0x5BA8A0),
        (7, "#ADA79E", 0xADA79E),
        (8, "#7A756D", 0x7A756D),
        (9, "#D97757", 0xD97757),
        (10, "#68CC7E", 0x68CC7E),
        (11, "#E8BA6B", 0xE8BA6B),
        (12, "#E08363", 0xE08363),
        (13, "#D99AAA", 0xD99AAA),
        (14, "#73BFB7", 0x73BFB7),
        (15, "#FAF9F5", 0xFAF9F5)
    ]

    private static let gridCols = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6)
    ]

    private func copyPaletteSpec() {
        var lines = [
            "# Claude Code Warm Dark (sRGB + CLI: terminal)",
            "Background:     #1F1E1D",
            "Foreground:     #F4F3EE",
            "Bold:           #FAF9F5",
            "Cursor:         #D97757",
            "Selection:      #4A3228",
            ""
        ]
        for (idx, hex, _) in Self.ansiHexes {
            lines.append(String(format: "Ansi %-2d:        %@", idx, hex))
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lines.joined(separator: "\n"), forType: .string)

        copiedPalette = true
        resetCopyWorkItem?.cancel()
        let wi = DispatchWorkItem { copiedPalette = false }
        resetCopyWorkItem = wi
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: wi)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(PanelTheme.separator).frame(height: 1)

            if themeId == .claudeCode {
                HStack(spacing: 6) {
                    Text("Claude Code 暖暗配色方案")
                        .font(PanelTheme.sys(size: 11.5, weight: .semibold))
                        .foregroundColor(PanelTheme.text)

                    Text("CLI: terminal 色板")
                        .font(PanelTheme.sys(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(PanelTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(PanelTheme.accentSoft))

                    Spacer()

                    Button(action: copyPaletteSpec) {
                        HStack(spacing: 3) {
                            Image(systemName: copiedPalette ? "checkmark" : "doc.on.doc")
                                .font(PanelTheme.sys(size: 9.5, weight: .medium))
                            Text(copiedPalette ? "已复制" : "复制色值")
                                .font(PanelTheme.sys(size: 10, weight: .medium))
                        }
                        .foregroundColor(copiedPalette ? PanelTheme.sage : PanelTheme.text2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(PanelTheme.bg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(PanelTheme.border, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("核心界面色")
                        .font(PanelTheme.sys(size: 10, weight: .medium))
                        .foregroundColor(PanelTheme.text3)

                    LazyVGrid(columns: Self.gridCols, spacing: 6) {
                        ForEach(Self.coreTokens) { item in
                            PaletteChipCell(item: item)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("CLI 语义与语法色板")
                        .font(PanelTheme.sys(size: 10, weight: .medium))
                        .foregroundColor(PanelTheme.text3)

                    LazyVGrid(columns: Self.gridCols, spacing: 6) {
                        ForEach(Self.semanticTokens) { item in
                            PaletteChipCell(item: item)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 0) {
                        ForEach(Self.ansiHexes, id: \.0) { entry in
                            Rectangle()
                                .fill(Color(rgbHex: entry.2))
                                .frame(maxWidth: .infinity, minHeight: 8, maxHeight: 8)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(PanelTheme.border, lineWidth: 0.75)
                    )

                    Text("新开 agy 会话自动绑定 colorScheme: terminal 映射完整 16 色")
                        .font(PanelTheme.sys(size: 10))
                        .foregroundColor(PanelTheme.text3)
                }
            } else {
                let specText: String = {
                    switch themeId {
                    case .tokyoNight:
                        return "Tokyo Night · #1A1B26 / #C0CAF5 / 强调 #7AA2F7 · CLI: terminal"
                    case .pro:
                        return "Pro 纯黑深色 · #000000 / #F2F2F2 / 光标 #808080 · CLI: terminal"
                    case .basic:
                        return "Basic 经典浅色 · #FFFFFF / #1D1C1A / 光标 #7F7F7F · CLI: light"
                    case .claudeCode:
                        return ""
                    }
                }()
                Text(specText)
                    .font(PanelTheme.sys(size: 10.5, design: .monospaced))
                    .foregroundColor(PanelTheme.text2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}

private struct FontSizeStepper: View {
    let value: Int
    let minValue: Int
    let maxValue: Int
    let onAdjust: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button {
                onAdjust(-1)
            } label: {
                Text("A−")
                    .font(PanelTheme.sys(size: 11.5, weight: .medium))
                    .foregroundColor(value <= minValue ? PanelTheme.text3 : PanelTheme.text)
                    .frame(width: 28, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(PanelTheme.bg)
                    )
            }
            .buttonStyle(.plain)
            .disabled(value <= minValue)

            Text("\(value) pt")
                .font(PanelTheme.sys(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(PanelTheme.text)
                .frame(width: 48, alignment: .center)
                .contentTransition(.numericText())

            Button {
                onAdjust(1)
            } label: {
                Text("A+")
                    .font(PanelTheme.sys(size: 11.5, weight: .medium))
                    .foregroundColor(value >= maxValue ? PanelTheme.text3 : PanelTheme.text)
                    .frame(width: 28, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(PanelTheme.bg)
                    )
            }
            .buttonStyle(.plain)
            .disabled(value >= maxValue)
        }
    }
}

struct AppearanceInspectorView: View {
    @ObservedObject var state: RightInspectorState
    @Namespace private var thumbNS

    private var isCustomMode: Bool {
        state.presetMode != "default"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("外观与主题")
                        .font(PanelTheme.sys(size: 15, weight: .semibold))
                        .foregroundColor(PanelTheme.text)
                    Text("修改会实时同步到内置终端与工作台界面")
                        .font(PanelTheme.sys(size: 11))
                        .foregroundColor(PanelTheme.text2)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    state.onClose?()
                } label: {
                    Image(systemName: "xmark")
                        .font(PanelTheme.sys(size: 10.5, weight: .semibold))
                        .foregroundColor(PanelTheme.text2)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(PanelTheme.surface))
                        .overlay(Circle().strokeBorder(PanelTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("收起面板")
            }
            .frame(minHeight: 50)
            .padding(.horizontal, PanelTheme.pad)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle().fill(PanelTheme.border).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: PanelTheme.sectionGap) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("总控模式")
                            .font(PanelTheme.sys(size: 11, weight: .medium))
                            .tracking(0.2)
                            .foregroundColor(PanelTheme.text3)
                            .padding(.leading, 4)

                        HStack(spacing: 8) {
                            ModeChoiceCard(
                                icon: "slider.horizontal.3",
                                title: "使用定制配置",
                                subtitle: "应用下方自定义项",
                                isSelected: isCustomMode,
                                onTap: { state.onSetPresetMode?("custom") }
                            )
                            ModeChoiceCard(
                                icon: "arrow.counterclockwise",
                                title: "恢复全部默认",
                                subtitle: "回到系统默认外观",
                                isSelected: !isCustomMode,
                                onTap: { state.onSetPresetMode?("default") }
                            )
                        }

                        if !isCustomMode {
                            Text("已使用默认外观 · 你的定制已保留，切回「使用定制配置」即可恢复")
                                .font(PanelTheme.sys(size: 11))
                                .foregroundColor(PanelTheme.text3)
                                .padding(.leading, 4)
                                .padding(.top, 2)
                        }
                    }

                    VStack(alignment: .leading, spacing: PanelTheme.sectionGap) {
                        PanelSectionCard(title: "终端底部状态栏") {
                            HStack(spacing: 8) {
                                BarStyleThumbnailCard(
                                    styleId: "full",
                                    label: "双行完整",
                                    isSelected: state.barStyle == "full",
                                    ns: thumbNS,
                                    onTap: { state.onSetBarStyle?("full") }
                                )
                                BarStyleThumbnailCard(
                                    styleId: "compact",
                                    label: "单行精简",
                                    isSelected: state.barStyle == "compact",
                                    ns: thumbNS,
                                    onTap: { state.onSetBarStyle?("compact") }
                                )
                                BarStyleThumbnailCard(
                                    styleId: "hidden",
                                    label: "隐藏关闭",
                                    isSelected: state.barStyle == "hidden",
                                    ns: thumbNS,
                                    onTap: { state.onSetBarStyle?("hidden") }
                                )
                            }
                            .padding(10)
                            .animation(.spring(response: 0.25, dampingFraction: 0.85), value: state.barStyle)
                        }

                        PanelSectionCard(title: "Terminal 配色主题") {
                            VStack(spacing: 0) {
                                HStack(spacing: 8) {
                                    ThemeSwatchCard(
                                        themeId: .claudeCode,
                                        label: "Claude Code",
                                        cardBg: PanelTheme.bg,
                                        fg: PanelTheme.text,
                                        cursorColor: PanelTheme.accent,
                                        isSelected: state.selectedThemeId == .claudeCode,
                                        ns: thumbNS,
                                        onTap: { state.onSelectTheme?(.claudeCode) }
                                    )
                                    ThemeSwatchCard(
                                        themeId: .tokyoNight,
                                        label: "Tokyo Night",
                                        cardBg: Color(rgbHex: 0x1A1B26),
                                        fg: Color(rgbHex: 0xC0CAF5),
                                        cursorColor: Color(rgbHex: 0x7AA2F7),
                                        isSelected: state.selectedThemeId == .tokyoNight,
                                        ns: thumbNS,
                                        onTap: { state.onSelectTheme?(.tokyoNight) }
                                    )
                                    ThemeSwatchCard(
                                        themeId: .pro,
                                        label: "Pro",
                                        cardBg: Color.black,
                                        fg: Color(white: 0.85),
                                        cursorColor: Color(white: 0.65),
                                        isSelected: state.selectedThemeId == .pro,
                                        ns: thumbNS,
                                        onTap: { state.onSelectTheme?(.pro) }
                                    )
                                    ThemeSwatchCard(
                                        themeId: .basic,
                                        label: "Basic",
                                        cardBg: Color.white,
                                        fg: Color.black,
                                        cursorColor: Color.gray,
                                        isSelected: state.selectedThemeId == .basic,
                                        ns: thumbNS,
                                        onTap: { state.onSelectTheme?(.basic) }
                                    )
                                }
                                .padding(10)
                                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: state.selectedThemeId)

                                ThemePaletteRecordView(themeId: state.selectedThemeId)
                            }
                        }

                        PanelSectionCard(title: "字体") {
                            let uiChoices = FontCatalog.uiChoices()
                            let terminalChoices = FontCatalog.terminalChoices()
                            let uiSelection = Binding<String>(
                                get: {
                                    uiChoices.contains(where: { $0.id == state.uiFontFamily }) ? state.uiFontFamily : ""
                                },
                                set: { state.onSetUIFontFamily?($0) }
                            )
                            let terminalSelection = Binding<String>(
                                get: {
                                    terminalChoices.contains(where: { $0.id == state.terminalFontFamily }) ? state.terminalFontFamily : ""
                                },
                                set: { state.onSetTerminalFontFamily?($0) }
                            )

                            VStack(spacing: 0) {
                                HStack {
                                    Text("界面字体")
                                        .font(PanelTheme.sys(size: 13))
                                        .foregroundColor(PanelTheme.text)

                                    Spacer()

                                    Picker("", selection: uiSelection) {
                                        ForEach(uiChoices) { choice in
                                            Text(choice.label).tag(choice.id)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .labelsHidden()
                                    .frame(width: 170)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 44)

                                HStack {
                                    Text("界面字号")
                                        .font(PanelTheme.sys(size: 13))
                                        .foregroundColor(PanelTheme.text)

                                    Spacer()

                                    FontSizeStepper(
                                        value: state.uiFontSize,
                                        minValue: 11,
                                        maxValue: 16,
                                        onAdjust: { state.onAdjustUIFontSize?($0) }
                                    )
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 44)

                                Rectangle()
                                    .fill(PanelTheme.separator)
                                    .frame(height: 1)

                                HStack {
                                    Text("终端字体")
                                        .font(PanelTheme.sys(size: 13))
                                        .foregroundColor(PanelTheme.text)

                                    Spacer()

                                    Picker("", selection: terminalSelection) {
                                        ForEach(terminalChoices) { choice in
                                            Text(choice.label).tag(choice.id)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .labelsHidden()
                                    .frame(width: 170)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 44)

                                HStack {
                                    Text("终端字号")
                                        .font(PanelTheme.sys(size: 13))
                                        .foregroundColor(PanelTheme.text)

                                    Spacer()

                                    FontSizeStepper(
                                        value: state.terminalFontSize,
                                        minValue: 9,
                                        maxValue: 28,
                                        onAdjust: { state.onAdjustFontSize?($0) }
                                    )
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 44)
                            }
                        }
                    }
                    .opacity(isCustomMode ? 1.0 : 0.38)
                    .allowsHitTesting(isCustomMode)
                }
                .padding(.horizontal, PanelTheme.pad)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
        }
    }
}
