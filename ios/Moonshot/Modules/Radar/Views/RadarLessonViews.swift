import SwiftUI

/// Keep the briefing short. Each concept opens a self-contained lesson with its original articles.
struct RadarClassroomSection: View {
    let edition: RadarEdition

    var body: some View {
        let lessons = edition.lessons
        let model = edition.situation?.lessonModel ?? ""
        Section {
            ForEach(lessons) { lesson in
                NavigationLink {
                    RadarLessonView(lesson: lesson, model: model, sections: edition.sections)
                } label: {
                    RadarLessonLabel(lesson: lesson)
                }
            }
            RadarRazorGuideLink()
        } header: {
            Label(lessons.isEmpty ? "思维工具" : "今日课堂", systemImage: "book")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
        }
    }
}

struct RadarLessonLabel: View {
    let lesson: RadarLesson

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(lesson.concept)
                .font(.subheadline.weight(.semibold))
            Text(lesson.intuition)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .lineLimit(2)
        }
        .frame(minHeight: 44, alignment: .leading)
        .padding(.vertical, 2)
    }
}

struct RadarLessonView: View {
    let lesson: RadarLesson
    let model: String
    var sections: [RadarSection] = []

    var body: some View {
        let readings = lesson.readings(in: sections)
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(lesson.concept)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(lesson.intuition)
                        .font(.subheadline.weight(.medium))
                        .lineSpacing(3)
                    let name = model.split(separator: "/").last.map(String.init) ?? ""
                    Label(name.isEmpty ? "AI 讲解" : "AI 讲解 · \(name)", systemImage: "sparkles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("原理") {
                explanation(lesson.mechanism)
            }
            if !lesson.example.isEmpty || !lesson.counterexample.isEmpty {
                Section("换个条件，结论还成立吗？") {
                    if !lesson.example.isEmpty {
                        explanation(lesson.example, title: "例子")
                    }
                    if !lesson.counterexample.isEmpty {
                        explanation(lesson.counterexample, title: "反例与边界")
                    }
                }
            }
            if !lesson.perspectives.isEmpty {
                Section("换个角度看") {
                    ForEach(Array(lesson.perspectives.enumerated()), id: \.offset) { _, view in
                        explanation(view.insight, title: view.angle)
                    }
                }
            }
            if !lesson.experiment.isEmpty {
                Section("动手验证") {
                    explanation(lesson.experiment)
                }
            }
            if lesson.hasQuiz {
                RadarQuiz(question: lesson.question, answer: lesson.answer)
                    .id(lesson.question)
            }
            if !readings.isEmpty {
                Section("回看本期文章") {
                    ForEach(readings) { reading in
                        NavigationLink {
                            RadarItemDetailView(
                                sectionID: reading.section.id, sectionTitle: reading.section.title,
                                items: reading.section.items, initialIndex: reading.index
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(reading.section.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(reading.item.title)
                                    .font(.subheadline.weight(.medium))
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .navigationTitle("今日课堂")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func explanation(_ body: String, title: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let title {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.indigo)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(body)
                .font(.subheadline)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

// This comparison is editorial material. Keep it available even on editions without AI lessons.
struct RadarRazorGuideLink: View {
    var body: some View {
        NavigationLink {
            RadarRazorGuide()
        } label: {
            Label("三把剃刀怎么选？", systemImage: "books.vertical")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.indigo)
        }
    }
}

private struct RadarRazorGuide: View {
    var body: some View {
        List {
            Section("同一个案例，三个问题") {
                Text("假设 AI 助手更新后第一次回答变慢，有人说服务商故意给免费用户限速。你会怎么查？")
                    .font(.subheadline.weight(.medium))
            }
            principle(
                "奥卡姆剃刀", prompt: "解释力相当时，哪种说法需要的额外假设更少？",
                example: "如果只有第一次慢，缓存重建就可能解释这个现象。先对比首次和重复请求的耗时，再考虑服务商同时改了策略。",
                limit: "缓存命中后仍慢，就要继续查。简单的解释也得符合证据。",
                reference: "斯坦福哲学百科 · 简洁性", url: "https://plato.stanford.edu/entries/simplicity/"
            )
            principle(
                "汉隆剃刀", prompt: "疏漏足以解释结果吗？",
                example: "先查更新是否误清了缓存，或某个套餐的配置是否漏了迁移。只凭变慢，很难断定对方有意为之。",
                limit: "发现明确的策略记录后就要更新判断。修复用户损失也无需等到动机查清。",
                reference: "Universal Principles of Design · Hanlon’s Razor",
                url: "https://www.oreilly.com/library/view/universal-principles-of/9780760375174/xhtml/ch88.xhtml"
            )
            principle(
                "希钦斯剃刀", prompt: "谁提出了主张，证据在哪里？",
                example: "声称免费用户被限速的人应提供可比较的记录，例如同模型、同时间、同网络下两个套餐的延迟差异。",
                limit: "证据不足时可以暂不采信。仅凭现有信息也无法断言限速一定不存在。",
                reference: "Christopher Hitchens · 原文摘录", url: "https://wist.info/hitchens-christopher/46998/"
            )
            RadarQuiz(
                question: "两种套餐都慢，第二次请求又都恢复正常。现在能得出什么结论？下一步测什么？",
                answer: "这组观察削弱了只对免费用户限速的说法。缓存和模型冷启动都能解释它。固定输入与模型，记录缓存命中状态和推理启动时间，看慢在哪一段。"
            )
        }
        .font(.subheadline)
        .lineSpacing(3)
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .navigationTitle("三把剃刀")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func principle(_ title: String, prompt: String, example: String, limit: String,
                           reference: String, url: String) -> some View {
        Section(title) {
            VStack(alignment: .leading, spacing: 7) {
                Text(prompt).fontWeight(.semibold)
                Text(example)
                Text(limit).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            if let link = URL(string: url) {
                Link(destination: link) {
                    Label(reference, systemImage: "arrow.up.right")
                        .font(.footnote)
                }
            }
        }
    }
}

private struct RadarQuiz: View {
    let question: String
    let answer: String
    @State private var revealed = false

    var body: some View {
        Section("考考自己") {
            Text(question)
                .font(.subheadline.weight(.medium))
                .lineSpacing(3)
            DisclosureGroup(isExpanded: $revealed) {
                Text(answer)
                    .font(.subheadline)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            } label: {
                Text(revealed ? "收起解析" : "查看解析")
                    .font(.subheadline)
            }
        }
    }
}
