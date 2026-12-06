import AppKit
import SwiftUI

struct ExchangeRateToolboxView: View {
    @ObservedObject var store: ExchangeRateStore
    @State private var copiedResult: Bool = false
    @State private var copyResetWorkItem: DispatchWorkItem? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                topActionBar
                if let err = store.errorMessage {
                    errorBanner(err)
                }
                converterCard
                cnyBenchmarkCard
                footerNote
            }
            .padding(.horizontal, PanelTheme.pad)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .onAppear {
            store.onPanelOpened()
        }
        .onDisappear {
            copyResetWorkItem?.cancel()
            copyResetWorkItem = nil
        }
    }

    // MARK: - Top Refresh Bar

    private var topActionBar: some View {
        let radius: CGFloat = 7
        let borderW: CGFloat = 0.8
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("上次更新：\(store.formattedUpdatedAt())")
                    .font(PanelTheme.sys(size: 11, weight: .medium))
                    .foregroundColor(PanelTheme.text2)
                Text("仅手动更新，已有缓存不自动联网")
                    .font(PanelTheme.sys(size: 10))
                    .foregroundColor(PanelTheme.text3)
            }

            Spacer()

            Button {
                store.refreshRates()
            } label: {
                HStack(spacing: 5) {
                    if store.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(PanelTheme.sys(size: 10.5, weight: .semibold))
                    }
                    Text(store.isLoading ? "更新中…" : "更新汇率")
                        .font(PanelTheme.sys(size: 11.5, weight: .medium))
                }
                .foregroundColor(store.isLoading ? PanelTheme.text3 : PanelTheme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(PanelTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(store.isLoading ? PanelTheme.border : PanelTheme.accent.opacity(0.45), lineWidth: borderW)
                )
            }
            .buttonStyle(.plain)
            .disabled(store.isLoading)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        let radius: CGFloat = 8
        let borderW: CGFloat = 0.8
        return HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(PanelTheme.sys(size: 11.5))
                .foregroundColor(PanelTheme.amber)
            Text(message)
                .font(PanelTheme.sys(size: 11))
                .foregroundColor(PanelTheme.text)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(PanelTheme.amber.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(PanelTheme.amber.opacity(0.45), lineWidth: borderW)
        )
    }

    // MARK: - Bidirectional Converter Card

    private var converterCard: some View {
        let borderW: CGFloat = 1
        let sourceBinding = Binding<String>(
            get: { store.sourceAmountText },
            set: { store.updateSourceAmount($0) }
        )
        let targetBinding = Binding<String>(
            get: { store.targetAmountText },
            set: { store.updateTargetAmount($0) }
        )
        let sourceCurrencyBinding = Binding<CurrencyCode>(
            get: { store.sourceCurrency },
            set: { store.selectSourceCurrency($0) }
        )
        let targetCurrencyBinding = Binding<CurrencyCode>(
            get: { store.targetCurrency },
            set: { store.selectTargetCurrency($0) }
        )

        return VStack(alignment: .leading, spacing: 10) {
            Text("自定义数量双向换算")
                .font(PanelTheme.sys(size: 11, weight: .semibold))
                .foregroundColor(PanelTheme.text2)

            currencyInputRow(
                currency: sourceCurrencyBinding,
                amountText: sourceBinding,
                placeholder: "输入源金额",
                showCopy: false
            )

            HStack {
                Rectangle().fill(PanelTheme.separator).frame(height: 1)
                swapButton
                Rectangle().fill(PanelTheme.separator).frame(height: 1)
            }

            currencyInputRow(
                currency: targetCurrencyBinding,
                amountText: targetBinding,
                placeholder: store.cache == nil ? "等待汇率" : "输入目标金额",
                showCopy: true
            )

            if let summary = store.referenceRateSummary() {
                Text(summary)
                    .font(PanelTheme.sys(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(PanelTheme.text2)
                    .lineLimit(2)
                    .padding(.top, 2)
            } else {
                Text(store.isLoading ? "正在首次获取最新汇率…" : "点击「更新汇率」获取 8 种常用货币参考汇率")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text3)
                    .padding(.top, 2)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .strokeBorder(PanelTheme.border, lineWidth: borderW)
        )
    }

    private func currencyInputRow(
        currency: Binding<CurrencyCode>,
        amountText: Binding<String>,
        placeholder: String,
        showCopy: Bool
    ) -> some View {
        let pickerW: CGFloat = 132
        let boxH: CGFloat = 34
        let radius: CGFloat = 7
        let borderW: CGFloat = 0.8

        return HStack(spacing: 8) {
            Picker("", selection: currency) {
                ForEach(CurrencyCode.allCases) { code in
                    Text(code.pickerLabel).tag(code)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: pickerW)

            HStack(spacing: 6) {
                TextField(placeholder, text: amountText)
                    .textFieldStyle(.plain)
                    .font(PanelTheme.sys(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundColor(PanelTheme.text)
                    .multilineTextAlignment(.trailing)

                if showCopy && !store.targetAmountText.isEmpty {
                    Button {
                        copyTargetResult()
                    } label: {
                        Image(systemName: copiedResult ? "checkmark" : "doc.on.doc")
                            .font(PanelTheme.sys(size: 10.5, weight: .medium))
                            .foregroundColor(copiedResult ? PanelTheme.sage : PanelTheme.text3)
                    }
                    .buttonStyle(.plain)
                    .help(copiedResult ? "已复制" : "复制换算结果")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: boxH)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(PanelTheme.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(PanelTheme.border, lineWidth: borderW)
            )
        }
    }

    private var swapButton: some View {
        let btnW: CGFloat = 34
        let btnH: CGFloat = 24
        let radius: CGFloat = 12
        let borderW: CGFloat = 0.8
        return Button {
            store.swapCurrencies()
        } label: {
            Text("⇄")
                .font(PanelTheme.sys(size: 12, weight: .semibold))
                .foregroundColor(PanelTheme.accent)
                .frame(width: btnW, height: btnH)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(PanelTheme.accentSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(PanelTheme.accent.opacity(0.45), lineWidth: borderW)
                )
        }
        .buttonStyle(.plain)
        .help("一键互换源货币与目标货币")
    }

    // MARK: - CNY Benchmark Table

    private var cnyBenchmarkCard: some View {
        let borderW: CGFloat = 1
        let foreignList = CurrencyCode.foreignCurrencies
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("人民币基准汇率一览（点击填入目标货币）")
                    .font(PanelTheme.sys(size: 11, weight: .semibold))
                    .foregroundColor(PanelTheme.text2)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle().fill(PanelTheme.separator).frame(height: 1)

            ForEach(Array(foreignList.enumerated()), id: \.element.id) { idx, code in
                benchmarkRow(for: code)
                if idx < foreignList.count - 1 {
                    Rectangle()
                        .fill(PanelTheme.separator.opacity(0.6))
                        .frame(height: 1)
                        .padding(.leading, 12)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .strokeBorder(PanelTheme.border, lineWidth: borderW)
        )
    }

    private func benchmarkRow(for code: CurrencyCode) -> some View {
        let isTarget = (store.targetCurrency == code)
        let rateFromCNY = store.cache?.rate(for: code)
        let hundredText: String = {
            guard let r = rateFromCNY else { return "--" }
            return "100 CNY = \(ExchangeRateStore.formatAmount(r * 100.0)) \(code.rawValue)"
        }()
        let inverseText: String = {
            guard let r = rateFromCNY, r > 0 else { return "1 \(code.rawValue) = -- CNY" }
            return "1 \(code.rawValue) = \(ExchangeRateStore.formatRate(1.0 / r)) CNY"
        }()

        return Button {
            store.selectForeignCurrencyAsTarget(code)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(code.rawValue)
                            .font(PanelTheme.sys(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundColor(isTarget ? PanelTheme.accent : PanelTheme.text)
                        Text(code.chineseName)
                            .font(PanelTheme.sys(size: 11.5))
                            .foregroundColor(PanelTheme.text2)
                    }
                    Text(inverseText)
                        .font(PanelTheme.sys(size: 10, design: .monospaced))
                        .foregroundColor(PanelTheme.text3)
                }

                Spacer(minLength: 4)

                Text(hundredText)
                    .font(PanelTheme.sys(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundColor(isTarget ? PanelTheme.accent : PanelTheme.text)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isTarget ? PanelTheme.accentSoft.opacity(0.6) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer Attribution

    private var footerNote: some View {
        let provider = store.cache?.providerName ?? "ExchangeRate-API"
        return Text("Rates by \(provider) · ARS 为央行官方中间价")
            .font(PanelTheme.sys(size: 10))
            .foregroundColor(PanelTheme.text3)
            .padding(.horizontal, 4)
    }

    private func copyTargetResult() {
        let value = store.targetAmountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)

        copiedResult = true
        copyResetWorkItem?.cancel()
        let wi = DispatchWorkItem { copiedResult = false }
        copyResetWorkItem = wi
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: wi)
    }
}
