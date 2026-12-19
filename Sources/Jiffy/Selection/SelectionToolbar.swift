import SwiftUI

/// 选区底部的玻璃工具栏（对标系统截屏工具栏）。
struct SelectionToolbar: View {
    @Bindable var state: SelectionState
    var onConfirm: () -> Void
    var onCancel: () -> Void
    /// 模式或比例变化后，让覆盖层重画。
    var onChanged: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(SelectionMode.allCases) { m in
                        Button {
                            state.mode = m
                            onChanged()
                        } label: {
                            Image(systemName: m.symbol)
                                .frame(width: 30, height: 24)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(state.mode == m ? Color.accentColor : .primary)
                        .help("录制\(m.title)")
                        .accessibilityLabel("录制\(m.title)")
                        .accessibilityAddTraits(state.mode == m ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)

                HStack(spacing: 12) {
                    Text(state.sizeText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 84)

                    if state.mode == .region {
                        Menu {
                            Picker("比例", selection: $state.aspect) {
                                ForEach(AspectRatio.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label(state.aspect.title, systemImage: "aspectratio")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .onChange(of: state.aspect) { state.applyAspect(); onChanged() }
                    }

                    Menu {
                        Picker("帧率", selection: $state.fps) {
                            ForEach([10, 12, 15, 20, 24, 30], id: \.self) { Text("\($0) fps").tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text("\(state.fps) fps").monospacedDigit()
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("导出帧率")

                    Divider().frame(height: 18)

                    Toggle(isOn: $state.trackCursor) { Image(systemName: "cursorarrow").accessibilityLabel("记录指针") }
                        .help("记录鼠标指针（录完还能调整）")
                    Toggle(isOn: $state.clicks) { Image(systemName: "cursorarrow.click.2").accessibilityLabel("显示点击") }
                        .help("显示点击效果")
                        .disabled(!state.trackCursor)
                    Toggle(isOn: $state.recordKeys) { Image(systemName: "command").accessibilityLabel("显示快捷键") }
                        .help("显示快捷键（需要辅助功能权限）")
                        .disabled(!state.trackCursor)
                    Toggle(isOn: $state.countdown) { Image(systemName: "timer").accessibilityLabel("倒计时") }
                        .help("3 秒倒计时")
                }
                .toggleStyle(.button)
                .buttonStyle(.borderless)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)

                Button("取消", systemImage: "xmark", action: onCancel)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .help("取消（Esc）")

                Button(action: onConfirm) {
                    Label("录制", systemImage: "record.circle")
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(!state.canConfirm)
                .help("开始录制（↩）")
            }
            .padding(8)
        }
        .fixedSize()
    }
}
