import AppKit
import SwiftUI

// MARK: - Shared Section Card

struct PanelSectionCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        let borderW: CGFloat = 1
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
                    .strokeBorder(PanelTheme.border, lineWidth: borderW)
            )
            .clipShape(RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous))
        }
    }
}

// MARK: - Preset Mode Control

private struct CompactPresetModeControl: View {
    let isCustomMode: Bool
    let onSelectMode: (String) -> Void

    var body: some View {
        let rowPadH: CGFloat = 12
        let rowPadV: CGFloat = 7
        let pillRadius: CGFloat = 7
        let borderWidth: CGFloat = 1
        let innerBorderW: CGFloat = 0.8

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("总控模式")
                    .font(PanelTheme.sys(size: 12, weight: .medium))
                    .foregroundColor(PanelTheme.text2)

                Spacer()

                HStack(spacing: 2) {
                    modePill(
                        icon: "slider.horizontal.3",
                        title: "定制配置",
                        selected: isCustomMode,
                        mode: "custom"
                    )
                    modePill(
                        icon: "arrow.counterclockwise",
                        title: "默认外观",
                        selected: !isCustomMode,
                        mode: "default"
                    )
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: pillRadius, style: .continuous)
                        .fill(PanelTheme.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: pillRadius, style: .continuous)
                        .strokeBorder(PanelTheme.border, lineWidth: innerBorderW)
                )
            }
            .padding(.horizontal, rowPadH)
            .padding(.vertical, rowPadV)
            .background(
                RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                    .fill(PanelTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                    .strokeBorder(PanelTheme.border, lineWidth: borderWidth)
            )

            if !isCustomMode {
                Text("已启用默认外观 · 切回「定制配置」即可恢复下方主题、字体与终端宽窄设置")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text3)
                    .padding(.leading, 4)
            }
        }
    }

    private func modePill(icon: String, title: String, selected: Bool, mode: String) -> some View {
        let pillH: CGFloat = 22
        let itemRadius: CGFloat = 5
        let borderW: CGFloat = 0.8
        return Button {
            onSelectMode(mode)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(PanelTheme.sys(size: 10, weight: .medium))
                Text(title)
                    .font(PanelTheme.sys(size: 11, weight: selected ? .semibold : .regular))
            }
            .foregroundColor(selected ? PanelTheme.accent : PanelTheme.text2)
            .padding(.horizontal, 9)
            .frame(height: pillH)
            .background(
                RoundedRectangle(cornerRadius: itemRadius, style: .continuous)
                    .fill(selected ? PanelTheme.accentSoft : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: itemRadius, style: .continuous)
                    .strokeBorder(selected ? PanelTheme.accent.opacity(0.45) : Color.clear, lineWidth: borderW)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Theme Swatch Card & Palette Preview

private struct ThemeSwatchCard: View {
    let themeId: ThemeID
    let isSelected: Bool
    let ns: Namespace.ID
    let onTap: () -> Void

    private var theme: AppTheme { themeId.theme }
    private var previewBg: Color { Color(nsColor: theme.terminalBackground) }
    private var previewFg: Color { Color(nsColor: theme.terminalForeground) }
    private var previewCursor: Color { Color(nsColor: theme.caretColor) }
    private var previewAccent: Color { Color(nsColor: theme.accentColor) }
    private var previewBorder: Color { Color(nsColor: theme.borderColor) }
    private var modeSymbol: String { theme.isDark ? "moon.fill" : "sun.max.fill" }

    var body: some View {
        let previewHeight: CGFloat = 54
        let borderW: CGFloat = 1
        let selBorderW: CGFloat = 1.6
        let cursorW: CGFloat = 5
        let cursorH: CGFloat = 11
        let dotSize: CGFloat = 6

        Button(action: onTap) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                        .fill(previewBg)
                        .frame(height: previewHeight)
                        .overlay(
                            RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                                .strokeBorder(previewBorder, lineWidth: borderW)
                        )

                    HStack(spacing: 3) {
                        Text("~ $ agy")
                            .font(PanelTheme.sys(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(previewFg)
                        Rectangle()
                            .fill(previewCursor)
                            .frame(width: cursorW, height: cursorH)
                    }

                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: modeSymbol)
                                .font(PanelTheme.sys(size: 8.5, weight: .semibold))
                                .foregroundColor(previewAccent.opacity(0.85))
                                .padding(5)
                        }
                        Spacer()
                    }

                    if isSelected {
                        RoundedRectangle(cornerRadius: PanelTheme.innerRadius, style: .continuous)
                            .strokeBorder(PanelTheme.accent, lineWidth: selBorderW)
                            .frame(height: previewHeight)
                            .matchedGeometryEffect(id: "themeSwatchSel", in: ns)
                    }
                }

                HStack(spacing: 4) {
                    Circle()
                        .fill(previewAccent)
                        .frame(width: dotSize, height: dotSize)
                    Text(themeId.displayName)
                        .font(PanelTheme.sys(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text2)
                        .lineLimit(1)
                }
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
        let swatchSize: CGFloat = 12
        let swatchRadius: CGFloat = 3.5
        let borderW: CGFloat = 0.75

        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: swatchRadius, style: .continuous)
                .fill(Color(rgbHex: item.rgbHex))
                .frame(width: swatchSize, height: swatchSize)
                .overlay(
                    RoundedRectangle(cornerRadius: swatchRadius, style: .continuous)
                        .strokeBorder(PanelTheme.border, lineWidth: borderW)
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
                .strokeBorder(PanelTheme.border.opacity(0.8), lineWidth: borderW)
        )
    }
}

private struct AnsiPaletteEntry {
    let index: Int
    let hex: String
    let rgbHex: UInt32
    let note: String
}

private struct ThemePaletteSpec {
    let title: String
    let badge: String
    let exportHeader: String
    let exportLines: [String]
    let coreTitle: String
    let coreTokens: [PaletteTokenItem]
    let semanticTitle: String
    let semanticTokens: [PaletteTokenItem]
    let ansiEntries: [AnsiPaletteEntry]
    let footerNote: String

    static func forTheme(_ themeId: ThemeID) -> ThemePaletteSpec {
        switch themeId {
        case .claudeCode:
            return ThemePaletteSpec(
                title: "Claude Code 暖暗配色方案",
                badge: "CLI: terminal 色板",
                exportHeader: "# Claude Code Warm Dark (sRGB + CLI: terminal)",
                exportLines: [
                    "Background:     #1F1E1D",
                    "Foreground:     #F4F3EE",
                    "Bold:           #FAF9F5",
                    "Cursor:         #D97757",
                    "Selection:      #4A3228",
                ],
                coreTitle: "核心界面色",
                coreTokens: [
                    PaletteTokenItem(label: "画布底色", hex: "#1F1E1D", rgbHex: 0x1F1E1D),
                    PaletteTokenItem(label: "主文本色", hex: "#F4F3EE", rgbHex: 0xF4F3EE),
                    PaletteTokenItem(label: "品牌陶土 / 光标", hex: "#D97757", rgbHex: 0xD97757),
                    PaletteTokenItem(label: "选区高亮", hex: "#4A3228", rgbHex: 0x4A3228),
                ],
                semanticTitle: "CLI 语义与语法色板",
                semanticTokens: [
                    PaletteTokenItem(label: "提示符 / 代码", hex: "#E08363", rgbHex: 0xE08363),
                    PaletteTokenItem(label: "用户提问", hex: "#E8C4A8", rgbHex: 0xE8C4A8),
                    PaletteTokenItem(label: "成功 / 新增", hex: "#4EBA65", rgbHex: 0x4EBA65),
                    PaletteTokenItem(label: "工具动作", hex: "#D9A45B", rgbHex: 0xD9A45B),
                    PaletteTokenItem(label: "错误 / 删除", hex: "#E5534B", rgbHex: 0xE5534B),
                    PaletteTokenItem(label: "思考 / 分隔", hex: "#ADA79E", rgbHex: 0xADA79E),
                ],
                ansiEntries: [
                    AnsiPaletteEntry(index: 0, hex: "#2B2A27", rgbHex: 0x2B2A27, note: ""),
                    AnsiPaletteEntry(index: 1, hex: "#E5534B", rgbHex: 0xE5534B, note: ""),
                    AnsiPaletteEntry(index: 2, hex: "#4EBA65", rgbHex: 0x4EBA65, note: ""),
                    AnsiPaletteEntry(index: 3, hex: "#D9A45B", rgbHex: 0xD9A45B, note: ""),
                    AnsiPaletteEntry(index: 4, hex: "#E8C4A8", rgbHex: 0xE8C4A8, note: ""),
                    AnsiPaletteEntry(index: 5, hex: "#C98296", rgbHex: 0xC98296, note: ""),
                    AnsiPaletteEntry(index: 6, hex: "#5BA8A0", rgbHex: 0x5BA8A0, note: ""),
                    AnsiPaletteEntry(index: 7, hex: "#ADA79E", rgbHex: 0xADA79E, note: ""),
                    AnsiPaletteEntry(index: 8, hex: "#7A756D", rgbHex: 0x7A756D, note: ""),
                    AnsiPaletteEntry(index: 9, hex: "#D97757", rgbHex: 0xD97757, note: ""),
                    AnsiPaletteEntry(index: 10, hex: "#68CC7E", rgbHex: 0x68CC7E, note: ""),
                    AnsiPaletteEntry(index: 11, hex: "#E8BA6B", rgbHex: 0xE8BA6B, note: ""),
                    AnsiPaletteEntry(index: 12, hex: "#E08363", rgbHex: 0xE08363, note: ""),
                    AnsiPaletteEntry(index: 13, hex: "#D99AAA", rgbHex: 0xD99AAA, note: ""),
                    AnsiPaletteEntry(index: 14, hex: "#73BFB7", rgbHex: 0x73BFB7, note: ""),
                    AnsiPaletteEntry(index: 15, hex: "#FAF9F5", rgbHex: 0xFAF9F5, note: ""),
                ],
                footerNote: "新开 agy 会话自动绑定 colorScheme: terminal 映射完整 16 色"
            )
        case .amberLight:
            return ThemePaletteSpec(
                title: "中国传统色 · 琥珀",
                badge: "NO.542 · light",
                exportHeader: "# 中国传统色 · 琥珀 #CA6924 · NO.542 · 亮色 (CLI: light)",
                exportLines: [
                    "Anchor:         #CA6924  (琥珀)",
                    "Background:     #FFE6CC  (落英淡粉 · 素地)",
                    "Foreground:     #331B0C  (缁絇繶纯 · 素地)",
                    "Card:           #FFEDDC  (荷花白 · 素地)",
                    "Cursor:         #5C3719  (古铜褐)",
                    "Selection:      #D99B77  (缊 · 素地)",
                ],
                coreTitle: "核心界面色",
                coreTokens: [
                    PaletteTokenItem(label: "画布 · 落英淡粉", hex: "#FFE6CC", rgbHex: 0xFFE6CC),
                    PaletteTokenItem(label: "主文 · 缁絇繶纯", hex: "#331B0C", rgbHex: 0x331B0C),
                    PaletteTokenItem(label: "锚色 · 琥珀", hex: "#CA6924", rgbHex: 0xCA6924),
                    PaletteTokenItem(label: "光标 · 古铜褐", hex: "#5C3719", rgbHex: 0x5C3719),
                    PaletteTokenItem(label: "选区 · 缊", hex: "#D99B77", rgbHex: 0xD99B77),
                    PaletteTokenItem(label: "卡片 · 荷花白", hex: "#FFEDDC", rgbHex: 0xFFEDDC),
                ],
                semanticTitle: "传统色 ANSI 语义",
                semanticTokens: [
                    PaletteTokenItem(label: "柳苍 · 绿", hex: "#3E6A3D", rgbHex: 0x3E6A3D),
                    PaletteTokenItem(label: "橄榄绿 · 黄", hex: "#5E5314", rgbHex: 0x5E5314),
                    PaletteTokenItem(label: "苍碧 · 蓝", hex: "#2A52BE", rgbHex: 0x2A52BE),
                    PaletteTokenItem(label: "桔梗紫 · 紫", hex: "#813C85", rgbHex: 0x813C85),
                    PaletteTokenItem(label: "玉鈫蓝 · 青", hex: "#126E82", rgbHex: 0x126E82),
                    PaletteTokenItem(label: "皮弁 · 亮褐", hex: "#8B5D33", rgbHex: 0x8B5D33),
                ],
                ansiEntries: [
                    AnsiPaletteEntry(index: 0, hex: "#391904", rgbHex: 0x391904, note: "缁絇繶纯 · 素地"),
                    AnsiPaletteEntry(index: 1, hex: "#5C3719", rgbHex: 0x5C3719, note: "古铜褐"),
                    AnsiPaletteEntry(index: 2, hex: "#3E6A3D", rgbHex: 0x3E6A3D, note: "柳苍"),
                    AnsiPaletteEntry(index: 3, hex: "#5E5314", rgbHex: 0x5E5314, note: "橄榄绿"),
                    AnsiPaletteEntry(index: 4, hex: "#2A52BE", rgbHex: 0x2A52BE, note: "苍碧"),
                    AnsiPaletteEntry(index: 5, hex: "#813C85", rgbHex: 0x813C85, note: "桔梗紫"),
                    AnsiPaletteEntry(index: 6, hex: "#126E82", rgbHex: 0x126E82, note: "玉鈫蓝"),
                    AnsiPaletteEntry(index: 7, hex: "#6E472F", rgbHex: 0x6E472F, note: "中红灰 · 亮底深调"),
                    AnsiPaletteEntry(index: 8, hex: "#8A5D42", rgbHex: 0x8A5D42, note: "中红灰 · 素地"),
                    AnsiPaletteEntry(index: 9, hex: "#8B5D33", rgbHex: 0x8B5D33, note: "皮弁"),
                    AnsiPaletteEntry(index: 10, hex: "#3E6A3D", rgbHex: 0x3E6A3D, note: "柳苍 · 微调"),
                    AnsiPaletteEntry(index: 11, hex: "#74692E", rgbHex: 0x74692E, note: "橄榄绿 · 微调"),
                    AnsiPaletteEntry(index: 12, hex: "#355ECC", rgbHex: 0x355ECC, note: "苍碧 · 微调"),
                    AnsiPaletteEntry(index: 13, hex: "#8E4791", rgbHex: 0x8E4791, note: "桔梗紫 · 微调"),
                    AnsiPaletteEntry(index: 14, hex: "#136E82", rgbHex: 0x136E82, note: "玉鈫蓝 · 微调"),
                    AnsiPaletteEntry(index: 15, hex: "#331B0C", rgbHex: 0x331B0C, note: "缁絇繶纯 · 亮底适配"),
                ],
                footerNote: "新开 agy 会话自动绑定 colorScheme: light 适配亮色暖纸终端"
            )
        case .celadonLight:
            return ThemePaletteSpec(
                title: "中国传统色 · 天青",
                badge: "青瓷柔光 · light",
                exportHeader: "# 中国传统色 · 天青 #2A7B6F · 柔光青瓷亮色 (CLI: light)",
                exportLines: [
                    "Anchor:         #2A7B6F  (翠微 · 碧青)",
                    "Background:     #DFECE6  (天青 · 素地)",
                    "Foreground:     #132925  (松烟深墨)",
                    "Card:           #EBF4EF  (月白青)",
                    "Cursor:         #1F6359  (深碧青)",
                    "Selection:      #8DC4B7  (青碧浅晕)",
                ],
                coreTitle: "核心界面色",
                coreTokens: [
                    PaletteTokenItem(label: "画布 · 天青素地", hex: "#DFECE6", rgbHex: 0xDFECE6),
                    PaletteTokenItem(label: "主文 · 松烟深墨", hex: "#132925", rgbHex: 0x132925),
                    PaletteTokenItem(label: "锚色 · 翠微碧青", hex: "#2A7B6F", rgbHex: 0x2A7B6F),
                    PaletteTokenItem(label: "光标 · 深碧青", hex: "#1F6359", rgbHex: 0x1F6359),
                    PaletteTokenItem(label: "选区 · 青碧浅晕", hex: "#8DC4B7", rgbHex: 0x8DC4B7),
                    PaletteTokenItem(label: "卡片 · 月白青", hex: "#EBF4EF", rgbHex: 0xEBF4EF),
                ],
                semanticTitle: "传统色 ANSI 语义",
                semanticTokens: [
                    PaletteTokenItem(label: "竹青 · 绿", hex: "#2B7A4B", rgbHex: 0x2B7A4B),
                    PaletteTokenItem(label: "秋香 · 黄", hex: "#8A6116", rgbHex: 0x8A6116),
                    PaletteTokenItem(label: "靛蓝 · 蓝", hex: "#23559C", rgbHex: 0x23559C),
                    PaletteTokenItem(label: "紫檀 · 紫", hex: "#7C3F7E", rgbHex: 0x7C3F7E),
                    PaletteTokenItem(label: "石绿 · 青", hex: "#197278", rgbHex: 0x197278),
                    PaletteTokenItem(label: "绛红 · 红", hex: "#A8383B", rgbHex: 0xA8383B),
                ],
                ansiEntries: [
                    AnsiPaletteEntry(index: 0, hex: "#132925", rgbHex: 0x132925, note: "松烟深墨"),
                    AnsiPaletteEntry(index: 1, hex: "#A8383B", rgbHex: 0xA8383B, note: "绛红"),
                    AnsiPaletteEntry(index: 2, hex: "#2B7A4B", rgbHex: 0x2B7A4B, note: "竹青"),
                    AnsiPaletteEntry(index: 3, hex: "#8A6116", rgbHex: 0x8A6116, note: "秋香"),
                    AnsiPaletteEntry(index: 4, hex: "#23559C", rgbHex: 0x23559C, note: "靛蓝"),
                    AnsiPaletteEntry(index: 5, hex: "#7C3F7E", rgbHex: 0x7C3F7E, note: "紫檀"),
                    AnsiPaletteEntry(index: 6, hex: "#197278", rgbHex: 0x197278, note: "石绿"),
                    AnsiPaletteEntry(index: 7, hex: "#4D6B64", rgbHex: 0x4D6B64, note: "远山灰 · 亮底深调"),
                    AnsiPaletteEntry(index: 8, hex: "#5F7D76", rgbHex: 0x5F7D76, note: "青灰"),
                    AnsiPaletteEntry(index: 9, hex: "#C04542", rgbHex: 0xC04542, note: "茜红"),
                    AnsiPaletteEntry(index: 10, hex: "#256F44", rgbHex: 0x256F44, note: "翠竹"),
                    AnsiPaletteEntry(index: 11, hex: "#9A6B19", rgbHex: 0x9A6B19, note: "藤黄深"),
                    AnsiPaletteEntry(index: 12, hex: "#2B62B0", rgbHex: 0x2B62B0, note: "花青"),
                    AnsiPaletteEntry(index: 13, hex: "#8C498E", rgbHex: 0x8C498E, note: "雪青深"),
                    AnsiPaletteEntry(index: 14, hex: "#1D7D82", rgbHex: 0x1D7D82, note: "翠微"),
                    AnsiPaletteEntry(index: 15, hex: "#132925", rgbHex: 0x132925, note: "松烟深墨 · 亮底适配"),
                ],
                footerNote: "新开 agy 会话自动绑定 colorScheme: light 适配柔光青瓷终端"
            )
        }
    }
}

private struct ThemePaletteRecordView: View {
    let themeId: ThemeID

    @State private var copiedPalette: Bool = false
    @State private var resetCopyWorkItem: DispatchWorkItem? = nil

    private static let gridCols = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6)
    ]

    private var spec: ThemePaletteSpec {
        ThemePaletteSpec.forTheme(themeId)
    }

    private func copyPaletteSpec() {
        let currentSpec = spec
        var lines: [String] = [currentSpec.exportHeader]
        lines.append(contentsOf: currentSpec.exportLines)
        lines.append("")
        for entry in currentSpec.ansiEntries {
            if entry.note.isEmpty {
                lines.append(String(format: "Ansi %-2d:        %@", entry.index, entry.hex))
            } else {
                lines.append(String(format: "Ansi %-2d:        %@  (%@)", entry.index, entry.hex, entry.note))
            }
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

    private var paletteHeaderRow: some View {
        let btnRadius: CGFloat = 5
        let borderW: CGFloat = 0.75
        return HStack(spacing: 6) {
            Text(spec.title)
                .font(PanelTheme.sys(size: 11.5, weight: .semibold))
                .foregroundColor(PanelTheme.text)
                .lineLimit(1)

            Text(spec.badge)
                .font(PanelTheme.sys(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundColor(PanelTheme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(PanelTheme.accentSoft))
                .lineLimit(1)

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
                    RoundedRectangle(cornerRadius: btnRadius, style: .continuous)
                        .fill(PanelTheme.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: btnRadius, style: .continuous)
                        .strokeBorder(PanelTheme.border, lineWidth: borderW)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func tokenGridSection(title: String, items: [PaletteTokenItem]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(PanelTheme.sys(size: 10, weight: .medium))
                .foregroundColor(PanelTheme.text3)

            LazyVGrid(columns: Self.gridCols, spacing: 6) {
                ForEach(items) { item in
                    PaletteChipCell(item: item)
                }
            }
        }
    }

    private var ansiStripSection: some View {
        let stripH: CGFloat = 8
        let stripRadius: CGFloat = 4
        let borderW: CGFloat = 0.75
        let entries = spec.ansiEntries
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 0) {
                ForEach(entries, id: \.index) { entry in
                    Rectangle()
                        .fill(Color(rgbHex: entry.rgbHex))
                        .frame(maxWidth: .infinity, minHeight: stripH, maxHeight: stripH)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: stripRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: stripRadius, style: .continuous)
                    .strokeBorder(PanelTheme.border, lineWidth: borderW)
            )

            Text(spec.footerNote)
                .font(PanelTheme.sys(size: 10))
                .foregroundColor(PanelTheme.text3)
        }
    }

    var body: some View {
        let sepH: CGFloat = 1
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(PanelTheme.separator).frame(height: sepH)
            paletteHeaderRow
            tokenGridSection(title: spec.coreTitle, items: spec.coreTokens)
            tokenGridSection(title: spec.semanticTitle, items: spec.semanticTokens)
            ansiStripSection
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}

// MARK: - Searchable WYSIWYG Font Picker

private struct FontPickerRowItem: View {
    let choice: FontChoice
    let isSelected: Bool
    let isTerminal: Bool
    let onSelect: () -> Void

    @State private var isHovered: Bool = false

    private var secondaryFamilyHint: String? {
        guard choice.isInstalled,
              !choice.familyName.isEmpty,
              choice.familyName.caseInsensitiveCompare(choice.label) != .orderedSame else {
            return nil
        }
        return choice.familyName
    }

    var body: some View {
        let radius: CGFloat = 6
        let minH: CGFloat = 30
        let checkW: CGFloat = 14

        Button(action: onSelect) {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark" : (choice.isInstalled ? "" : "exclamationmark.triangle"))
                    .font(PanelTheme.sys(size: 10, weight: .semibold))
                    .foregroundColor(choice.isInstalled ? PanelTheme.accent : PanelTheme.amber)
                    .frame(width: checkW, alignment: .center)

                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.label)
                        .font(AppFonts.previewFont(for: choice, size: 12.5, isTerminal: isTerminal))
                        .foregroundColor(choice.isInstalled ? (isSelected ? PanelTheme.accent : PanelTheme.text) : PanelTheme.amber)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let hint = secondaryFamilyHint {
                        Text(hint)
                            .font(PanelTheme.sys(size: 9.5))
                            .foregroundColor(PanelTheme.text3)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: minH, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(isSelected ? PanelTheme.accentSoft : (isHovered ? PanelTheme.hover : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct FontPickerPopoverContent: View {
    let title: String
    let isTerminal: Bool
    let selectedFamily: String
    let catalogRevision: Int
    let isDark: Bool
    let onSelect: (String) -> Void

    @State private var searchText: String = ""
    @State private var showAllTerminalFonts: Bool = false

    private var allChoices: [FontChoice] {
        _ = catalogRevision
        if isTerminal {
            return FontCatalog.terminalChoices(
                includeAllFonts: showAllTerminalFonts,
                selectedFamily: selectedFamily
            )
        }
        return FontCatalog.uiChoices(selectedFamily: selectedFamily)
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matchesQuery(_ choice: FontChoice, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return choice.label.localizedCaseInsensitiveContains(query)
            || choice.familyName.localizedCaseInsensitiveContains(query)
            || choice.id.localizedCaseInsensitiveContains(query)
    }

    private var missingChoice: FontChoice? {
        allChoices.first(where: { !$0.isInstalled })
    }

    private var recommendedChoices: [FontChoice] {
        let q = trimmedQuery
        return allChoices.filter { $0.isInstalled && $0.isRecommended && matchesQuery($0, query: q) }
    }

    private var installedChoices: [FontChoice] {
        let q = trimmedQuery
        return allChoices.filter { $0.isInstalled && !$0.isRecommended && matchesQuery($0, query: q) }
    }

    private var searchBar: some View {
        let radius: CGFloat = 7
        let borderW: CGFloat = 0.8
        let boxH: CGFloat = 30
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(PanelTheme.sys(size: 11, weight: .medium))
                .foregroundColor(PanelTheme.text3)

            TextField("搜索中英文名称…", text: $searchText)
                .textFieldStyle(.plain)
                .font(PanelTheme.sys(size: 12))
                .foregroundColor(PanelTheme.text)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(PanelTheme.sys(size: 11))
                        .foregroundColor(PanelTheme.text3)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: boxH)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(PanelTheme.border, lineWidth: borderW)
        )
    }

    private var terminalFilterToggle: some View {
        HStack(spacing: 6) {
            Text(showAllTerminalFonts ? "已显示本机全部字体" : "已自动筛选本机等宽字体")
                .font(PanelTheme.sys(size: 10.5))
                .foregroundColor(PanelTheme.text3)
                .lineLimit(1)

            Spacer(minLength: 4)

            Toggle(isOn: $showAllTerminalFonts) {
                Text("显示全部字体")
                    .font(PanelTheme.sys(size: 10.5, weight: .medium))
                    .foregroundColor(PanelTheme.text2)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
        }
    }

    private func sectionHeader(_ text: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(PanelTheme.sys(size: 10.5, weight: .semibold))
                .foregroundColor(PanelTheme.text3)
            Text("(\(count))")
                .font(PanelTheme.sys(size: 10, design: .monospaced))
                .foregroundColor(PanelTheme.text4)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    var body: some View {
        let popW: CGFloat = 304
        let popH: CGFloat = 368
        let sepH: CGFloat = 1
        let recList = recommendedChoices
        let instList = installedChoices

        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(PanelTheme.sys(size: 12, weight: .semibold))
                .foregroundColor(PanelTheme.text)

            searchBar

            if isTerminal {
                terminalFilterToggle
            }

            Rectangle()
                .fill(PanelTheme.separator)
                .frame(height: sepH)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let missing = missingChoice {
                        FontPickerRowItem(
                            choice: missing,
                            isSelected: selectedFamily == missing.id,
                            isTerminal: isTerminal,
                            onSelect: { onSelect(missing.id) }
                        )
                    }

                    if !recList.isEmpty {
                        sectionHeader("推荐", count: recList.count)
                        ForEach(recList) { choice in
                            FontPickerRowItem(
                                choice: choice,
                                isSelected: selectedFamily == choice.id,
                                isTerminal: isTerminal,
                                onSelect: { onSelect(choice.id) }
                            )
                        }
                    }

                    if !instList.isEmpty {
                        sectionHeader("本机已安装", count: instList.count)
                        ForEach(instList) { choice in
                            FontPickerRowItem(
                                choice: choice,
                                isSelected: selectedFamily == choice.id,
                                isTerminal: isTerminal,
                                onSelect: { onSelect(choice.id) }
                            )
                        }
                    }

                    if recList.isEmpty && instList.isEmpty {
                        Text("未找到匹配的字体")
                            .font(PanelTheme.sys(size: 11.5))
                            .foregroundColor(PanelTheme.text3)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                    }
                }
                .padding(.bottom, 6)
            }
        }
        .padding(12)
        .frame(width: popW, height: popH)
        .background(PanelTheme.bg)
        .environment(\.colorScheme, isDark ? .dark : .light)
    }
}

private struct SearchableFontPickerRow: View {
    let title: String
    let isTerminal: Bool
    let selectedFamily: String
    let catalogRevision: Int
    let isDark: Bool
    let onSelect: (String) -> Void

    @State private var isPopoverPresented: Bool = false

    private var currentChoice: FontChoice {
        _ = catalogRevision
        let installed = FontCatalog.isInstalled(family: selectedFamily)
        let label = FontCatalog.displayLabel(for: selectedFamily, isTerminal: isTerminal)
        return FontChoice(
            id: selectedFamily,
            label: label,
            familyName: selectedFamily,
            isRecommended: false,
            isInstalled: installed
        )
    }

    var body: some View {
        let rowHeight: CGFloat = 44
        let btnW: CGFloat = 236
        let btnH: CGFloat = 28
        let radius: CGFloat = 6
        let borderW: CGFloat = 0.8
        let choice = currentChoice

        HStack {
            Text(title)
                .font(PanelTheme.sys(size: 13))
                .foregroundColor(PanelTheme.text)

            Spacer(minLength: 8)

            Button {
                isPopoverPresented.toggle()
            } label: {
                HStack(spacing: 6) {
                    if !choice.isInstalled {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(PanelTheme.sys(size: 10))
                            .foregroundColor(PanelTheme.amber)
                    }
                    Text(choice.label)
                        .font(AppFonts.previewFont(for: choice, size: 12, isTerminal: isTerminal))
                        .foregroundColor(choice.isInstalled ? PanelTheme.text : PanelTheme.amber)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(PanelTheme.sys(size: 9.5, weight: .medium))
                        .foregroundColor(PanelTheme.text3)
                }
                .padding(.horizontal, 9)
                .frame(width: btnW, height: btnH)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(PanelTheme.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(choice.isInstalled ? PanelTheme.border : PanelTheme.amber.opacity(0.6), lineWidth: borderW)
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                FontPickerPopoverContent(
                    title: "选择\(title)",
                    isTerminal: isTerminal,
                    selectedFamily: selectedFamily,
                    catalogRevision: catalogRevision,
                    isDark: isDark,
                    onSelect: { picked in
                        onSelect(picked)
                        isPopoverPresented = false
                    }
                )
            }
        }
        .padding(.horizontal, 12)
        .frame(height: rowHeight)
    }
}

// MARK: - Font Size Stepper & Settings Card

private struct FontSizeStepper: View {
    let value: Int
    let minValue: Int
    let maxValue: Int
    let onAdjust: (Int) -> Void

    var body: some View {
        let btnW: CGFloat = 28
        let btnH: CGFloat = 24
        let labelW: CGFloat = 48
        let radius: CGFloat = 6

        HStack(spacing: 4) {
            Button {
                onAdjust(-1)
            } label: {
                Text("A−")
                    .font(PanelTheme.sys(size: 11.5, weight: .medium))
                    .foregroundColor(value <= minValue ? PanelTheme.text3 : PanelTheme.text)
                    .frame(width: btnW, height: btnH)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(PanelTheme.bg)
                    )
            }
            .buttonStyle(.plain)
            .disabled(value <= minValue)

            Text("\(value) pt")
                .font(PanelTheme.sys(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(PanelTheme.text)
                .frame(width: labelW, alignment: .center)
                .contentTransition(.numericText())

            Button {
                onAdjust(1)
            } label: {
                Text("A+")
                    .font(PanelTheme.sys(size: 11.5, weight: .medium))
                    .foregroundColor(value >= maxValue ? PanelTheme.text3 : PanelTheme.text)
                    .frame(width: btnW, height: btnH)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(PanelTheme.bg)
                    )
            }
            .buttonStyle(.plain)
            .disabled(value >= maxValue)
        }
    }
}

private struct FontSettingsSectionView: View {
    @ObservedObject var state: SettingsState

    private let rowHeight: CGFloat = 44

    var body: some View {
        let sepH: CGFloat = 1
        PanelSectionCard(title: "字体") {
            VStack(spacing: 0) {
                SearchableFontPickerRow(
                    title: "界面字体",
                    isTerminal: false,
                    selectedFamily: state.uiFontFamily,
                    catalogRevision: state.fontCatalogRevision,
                    isDark: state.activeTheme.isDark,
                    onSelect: { state.onSetUIFontFamily?($0) }
                )
                stepperRow(
                    title: "界面字号",
                    value: state.uiFontSize,
                    minValue: 11,
                    maxValue: 16,
                    onAdjust: { state.onAdjustUIFontSize?($0) }
                )

                Rectangle()
                    .fill(PanelTheme.separator)
                    .frame(height: sepH)

                SearchableFontPickerRow(
                    title: "终端字体",
                    isTerminal: true,
                    selectedFamily: state.terminalFontFamily,
                    catalogRevision: state.fontCatalogRevision,
                    isDark: state.activeTheme.isDark,
                    onSelect: { state.onSetTerminalFontFamily?($0) }
                )
                stepperRow(
                    title: "终端字号",
                    value: state.terminalFontSize,
                    minValue: 9,
                    maxValue: 28,
                    onAdjust: { state.onAdjustFontSize?($0) }
                )
            }
        }
    }

    private func stepperRow(
        title: String,
        value: Int,
        minValue: Int,
        maxValue: Int,
        onAdjust: @escaping (Int) -> Void
    ) -> some View {
        HStack {
            Text(title)
                .font(PanelTheme.sys(size: 13))
                .foregroundColor(PanelTheme.text)

            Spacer()

            FontSizeStepper(
                value: value,
                minValue: minValue,
                maxValue: maxValue,
                onAdjust: onAdjust
            )
        }
        .padding(.horizontal, 12)
        .frame(height: rowHeight)
    }
}

// MARK: - Appearance & Theme Settings Page

struct AppearanceInspectorView: View {
    @ObservedObject var state: SettingsState
    @Namespace private var thumbNS

    private var isCustomMode: Bool {
        state.presetMode != "default"
    }

    private static let swatchCols = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    private var themeSectionCard: some View {
        PanelSectionCard(title: "配色主题") {
            VStack(spacing: 0) {
                LazyVGrid(columns: Self.swatchCols, spacing: 8) {
                    ForEach(ThemeID.allCases, id: \.self) { id in
                        ThemeSwatchCard(
                            themeId: id,
                            isSelected: state.selectedThemeId == id,
                            ns: thumbNS,
                            onTap: { state.onSelectTheme?(id) }
                        )
                    }
                }
                .padding(10)
                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: state.selectedThemeId)

                ThemePaletteRecordView(themeId: state.selectedThemeId)
            }
        }
    }

    var body: some View {
        let disabledOpacity: Double = isCustomMode ? 1.0 : 0.38
        let sepH: CGFloat = 1
        let horizPad: CGFloat = 20

        VStack(spacing: 0) {
            SettingsPageHeader(
                title: "外观与主题",
                subtitle: "修改会实时同步到主窗口内置终端与工作台界面"
            )

            Rectangle().fill(PanelTheme.border).frame(height: sepH)

            ScrollView {
                VStack(alignment: .leading, spacing: PanelTheme.sectionGap) {
                    CompactPresetModeControl(
                        isCustomMode: isCustomMode,
                        onSelectMode: { state.onSetPresetMode?($0) }
                    )

                    VStack(alignment: .leading, spacing: PanelTheme.sectionGap) {
                        themeSectionCard
                        FontSettingsSectionView(state: state)
                    }
                    .opacity(disabledOpacity)
                    .allowsHitTesting(isCustomMode)
                }
                .padding(.horizontal, horizPad)
                .padding(.top, 14)
                .padding(.bottom, 20)
            }
        }
    }
}
