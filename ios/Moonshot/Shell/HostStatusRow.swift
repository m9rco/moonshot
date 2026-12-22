import SwiftUI

/// The shared host row used by the AI 会话 and 终端 tabs: name, status dot, address and a detail line.
struct HostStatusRow: View {
  let name: String
  let status: String
  let online: Bool
  let subtitle: String
  var detail: String?
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      let layout = typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
        : AnyLayout(HStackLayout(spacing: 8))
      layout {
        Text(name)
          .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 5) {
          Circle().fill(online ? Color.green : .secondary).frame(width: 6, height: 6)
          Text(status).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: true, vertical: false)
      }
      Text(subtitle)
        .font(.footnote).foregroundStyle(.secondary)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        .truncationMode(.middle)
      if let detail, !detail.isEmpty {
        Text(detail)
          .font(.caption).foregroundStyle(.secondary)
          .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
          .truncationMode(.middle)
      }
    }
    .privacySensitive()
  }
}
