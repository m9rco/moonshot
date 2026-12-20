import SwiftUI

struct IdentitySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private let publicKeyLine = IdentityKeychain.shared.publicKeyLine
    private let fingerprint = IdentityKeychain.shared.fingerprint
    private let enrolledHost = RelayClientCertificateStore.shared.enrolledHost
    private let hasIdentity = RelayClientCertificateStore.shared.hasActiveIdentity
    private let enrollmentError = RelayClientCertificateStore.shared.lastEnrollmentError

    var body: some View {
        NavigationStack {
            Form {
                Section("本机 Ed25519 身份") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("指纹")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(fingerprint)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("公钥")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(publicKeyLine)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }

                    Button {
                        UIPasteboard.general.string = publicKeyLine
                        copied = true
                    } label: {
                        Label(
                            copied ? "已复制" : "复制本机公钥",
                            systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc"
                        )
                    }
                }

                Section {
                    if let enrolledHost {
                        LabeledContent("mTLS 中继主机", value: enrolledHost)
                        if hasIdentity {
                            Label("设备证书可用", systemImage: "checkmark.shield.fill")
                                .foregroundStyle(.green)
                        } else {
                            Label("证书已保存，钥匙串中的身份不可用", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text("本机尚未登记证书。局域网直连无需登记。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let enrollmentError {
                        Text(enrollmentError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("中继服务设备证书")
                } footer: {
                    Text("若中继服务要求双向认证，请使用 `deploy/device-cert.py` 签发证书，再通过 `xcrun devicectl` 导入 `Documents/redlander-enrollment.json`。")
                }
            }
            .navigationTitle("设备身份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
