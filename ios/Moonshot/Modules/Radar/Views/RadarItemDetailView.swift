import SwiftUI

struct RadarItemDetailView: View {
    let sectionID: String
    let sectionTitle: String
    let items: [RadarItem]
    @State private var currentIndex: Int

    @EnvironmentObject private var store: RadarStore
    @EnvironmentObject private var magpie: MagpieStore
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    private let accent = Color(uiColor: .systemIndigo)

    init(sectionID: String, sectionTitle: String, items: [RadarItem], initialIndex: Int) {
        self.sectionID = sectionID
        self.sectionTitle = sectionTitle
        self.items = items
        _currentIndex = State(initialValue: max(0, min(items.count - 1, initialIndex)))
    }

    private var item: RadarItem {
        items[max(0, min(items.count - 1, currentIndex))]
    }

    private var sectionTint: Color {
        switch sectionID {
        case "aihot": return .red
        case "hackernews": return .orange
        case "github": return .purple
        case "papers_products": return .blue
        default: return accent
        }
    }

    var body: some View {
        let current = item
        let deepDive = store.deepDives[current]
        let isDeepLoading = store.loadingDeepDives.contains(current)
        let deepError = store.deepDiveErrors[current]

        List {
            // 1. Header & Core Takeaway
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        if !current.tag.isEmpty {
                            Text(current.tag)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(sectionTint.opacity(0.14), in: Capsule())
                                .foregroundStyle(sectionTint)
                        }
                        if current.score >= 5 {
                            Label("必读", systemImage: "flame.fill")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.red.opacity(0.14), in: Capsule())
                                .foregroundStyle(.red)
                        } else if current.score == 4 {
                            Label("重点", systemImage: "star.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 4)
                        if !current.meta.isEmpty {
                            Text(current.meta)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(current.title)
                        .font(.title3.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)

                    if !current.subtitle.isEmpty && current.subtitle != current.title {
                        Text(current.subtitle)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    if !current.entities.isEmpty {
                        MagpieFlowLayout(spacing: 6, rowSpacing: 5) {
                            ForEach(current.entities, id: \.self) { entity in
                                Text(entity)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.05), in: Capsule())
                            }
                        }
                    }

                    if !current.takeaway.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("一句话看懂", systemImage: "sparkles")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(accent)
                            Text(current.takeaway)
                                .font(.subheadline.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                }
                .padding(.vertical, 4)
            }

            // 2. Structured Key Points
            if !current.keyPoints.isEmpty {
                Section("核心要点拆解") {
                    ForEach(Array(current.keyPoints.enumerated()), id: \.offset) { idx, point in
                        HStack(alignment: .top, spacing: 9) {
                            Text("\(idx + 1)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(sectionTint)
                                .frame(width: 20, height: 20)
                                .background(sectionTint.opacity(0.13), in: Circle())
                                .padding(.top, 1)
                            Text(point)
                                .font(.subheadline)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            // 3. Deep Analysis Narrative
            if !current.analysis.isEmpty {
                Section("深度解读与技术背景") {
                    Text(current.analysis)
                        .font(.subheadline)
                        .lineSpacing(4.5)
                        .foregroundStyle(.primary.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.vertical, 3)
                }
            }

            // 4. Why It Matters / Practical Engineering Value
            if !current.whyItMatters.isEmpty {
                Section("为什么值得关注 · 工程启发") {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "lightbulb.max.fill")
                            .foregroundStyle(.green)
                            .padding(.top, 2)
                        Text(current.whyItMatters)
                            .font(.subheadline)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 3)
                }
            }

            // 5. Community Discussion / Controversy / Limitations
            if !current.discussion.isEmpty {
                Section(sectionID == "hackernews" ? "HN 评论区核心争议与共识" : "业界质疑与潜在局限") {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .foregroundStyle(.orange)
                            .padding(.top, 2)
                        Text(current.discussion)
                            .font(.subheadline)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 3)
                }
            }

            // 6. On-Demand Live Source Fetch & AI Deep-Dive
            Section {
                if let dd = deepDive {
                    if let lesson = dd.lesson {
                        NavigationLink {
                            RadarLessonView(lesson: lesson, model: dd.modelUsed)
                        } label: {
                            RadarLessonLabel(lesson: lesson)
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Label(dd.fetchedSource ? "基于抓取资料" : "仅基于简报", systemImage: "brain.head.profile")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.purple)
                            Spacer()
                            Text(dd.shortModelName)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }

                        if !dd.tldr.isEmpty {
                            Text(dd.tldr)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !dd.mechanism.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("技术机制与架构拆解")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(dd.mechanism)
                                    .font(.footnote)
                                    .lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }

                        if !dd.strengths.isEmpty {
                            bulletBlock(title: "核心优势", items: dd.strengths, tint: .green, icon: "checkmark.circle.fill")
                        }
                        if !dd.risksAndLimits.isEmpty {
                            bulletBlock(title: "风险与局限", items: dd.risksAndLimits, tint: .orange, icon: "exclamationmark.triangle.fill")
                        }
                        if !dd.actionableTakeaways.isEmpty {
                            bulletBlock(title: "可落地建议", items: dd.actionableTakeaways, tint: accent, icon: "wrench.and.screwdriver.fill")
                        }
                        if !dd.followUpQuestions.isEmpty {
                            bulletBlock(title: "延伸思考", items: dd.followUpQuestions, tint: .secondary, icon: "questionmark.circle")
                        }

                        if let deepError, !deepError.isEmpty {
                            Text(deepError).font(.caption).foregroundStyle(.red)
                        }
                        HStack {
                            Spacer()
                            Button {
                                Task { await store.loadDeepDive(for: current, using: magpie, force: true) }
                            } label: {
                                Label(isDeepLoading ? "正在深挖…" : "重新深挖", systemImage: "arrow.clockwise")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isDeepLoading)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            Task { await store.loadDeepDive(for: current, using: magpie) }
                        } label: {
                            HStack(spacing: 8) {
                                if isDeepLoading {
                                    ProgressView().controlSize(.small)
                                    Text("正在抓取原文并用 AI 深度拆解…")
                                        .font(.subheadline.weight(.medium))
                                } else {
                                    Image(systemName: "wand.and.stars")
                                        .foregroundStyle(.purple)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("AI 深挖 · 讲透这篇文章")
                                            .font(.subheadline.weight(.semibold))
                                        Text("尝试读取原文，结合例子、反例和自测讲解关键概念")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isDeepLoading)

                        if let deepError, !deepError.isEmpty {
                            Text(deepError)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("AI 扩展深挖")
            }

            // 7. Links & Share Actions
            Section("原文与操作") {
                if let primaryURL = current.validURL {
                    Button {
                        openURL(primaryURL)
                    } label: {
                        Label(current.primaryLinkLabel, systemImage: "safari.fill")
                            .font(.subheadline.weight(.medium))
                    }
                }

                if let secURL = current.validSecondaryURL {
                    Button {
                        openURL(secURL)
                    } label: {
                        Label(current.secondaryLinkLabel, systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.medium))
                    }
                }

                Button {
                    copyDigest(current)
                } label: {
                    Label(copied ? "已复制结构化摘要" : "复制结构化摘要", systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .foregroundStyle(copied ? .green : accent)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .navigationTitle("\(sectionTitle) · \(currentIndex + 1)/\(items.count)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    guard currentIndex > 0 else { return }
                    Haptics.selection()
                    copied = false
                    currentIndex -= 1
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(currentIndex <= 0)
                .accessibilityLabel("上一篇")

                Button {
                    guard currentIndex + 1 < items.count else { return }
                    Haptics.selection()
                    copied = false
                    currentIndex += 1
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(currentIndex + 1 >= items.count)
                .accessibilityLabel("下一篇")
            }
        }
    }

    private func bulletBlock(title: String, items: [String], tint: Color, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            ForEach(items, id: \.self) { text in
                Text("• \(text)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func copyDigest(_ item: RadarItem) {
        var lines: [String] = ["【\(item.title)】"]
        if !item.takeaway.isEmpty { lines.append("核心结论：\(item.takeaway)") }
        if !item.keyPoints.isEmpty {
            lines.append("要点：")
            lines.append(contentsOf: item.keyPoints.map { "- \($0)" })
        }
        if !item.analysis.isEmpty { lines.append("解读：\(item.analysis)") }
        if !item.discussion.isEmpty { lines.append("讨论：\(item.discussion)") }
        if !item.url.isEmpty { lines.append("链接：\(item.url)") }
        UIPasteboard.general.string = lines.joined(separator: "\n")
        copied = true
        Haptics.notify(.success)
    }
}
