import Foundation

/// One place that turns raw transport, Rust and Foundation errors from the terminal module into
/// short Chinese messages. Messages that are already localized pass through unchanged.
enum BluelanderError {
  static func userMessage(_ error: Error) -> String {
    if error is CancellationError { return "请求已取消" }
    if let url = error as? URLError, let message = message(for: url.code) { return message }
    let ns = error as NSError
    if ns.domain == NSOSStatusErrorDomain {
      switch ns.code {
      case -25308: return "设备已锁定，解锁后重试"
      case -34018: return "无法访问钥匙串（缺少钥匙串权限，代码 -34018）"
      default: return "钥匙串操作失败（代码 \(ns.code)）"
      }
    }
    return userMessage(error.localizedDescription)
  }

  private static func message(for code: URLError.Code) -> String? {
    switch code {
    case .cancelled: return "请求已取消"
    case .timedOut: return "连接超时"
    case .networkConnectionLost: return "网络连接中断"
    case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return "网络已离线"
    case .cannotFindHost, .dnsLookupFailed: return "网络域名解析失败"
    case .cannotConnectToHost: return "暂时无法连接服务器"
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
         .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
      return "安全连接中断"
    case .clientCertificateRejected, .clientCertificateRequired:
      return "中继需要有效的 mTLS 设备证书，请在「设备与身份」中检查终端证书"
    default: return nil
    }
  }

  static func userMessage(_ message: String) -> String {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = trimmed.lowercased()
    switch lower {
    case "disconnected", "connection closed", "closed", "connection reset by peer", "broken pipe":
      return "连接已断开"
    case "connection refused":
      return "连接被拒绝"
    case "connection timed out", "timed out", "timeout", "the request timed out.":
      return "连接超时"
    case "network is unreachable", "no route to host":
      return "网络不可达"
    case "not connected":
      return "尚未连接"
    case "request cancelled", "upload cancelled", "cancelled":
      return "请求已取消"
    case "websocket closed":
      return "中继已关闭连接"
    case "websocket session reset":
      return "加密会话已重置，请重试"
    case "no tmux sessions available for this account":
      return "此账号下还没有 tmux 会话"
    case "session list was refused":
      return "终端主机拒绝读取会话列表"
    case "session not found", "session was not found":
      return "会话不存在或已结束"
    case "remote tmux did not start":
      return "终端主机上的 tmux 未能启动"
    case "remote pty or command acknowledgment timed out", "remote pty or shell request failed":
      return "终端主机没有响应，请稍后重试"
    default:
      break
    }
    if lower.hasPrefix("websocket closed (") {
      let code = lower.dropFirst("websocket closed (".count).prefix { $0.isNumber }
      return code.isEmpty ? "中继已关闭连接" : "中继已关闭连接（代码 \(code)）"
    }
    if lower.contains("unauthorized phone identity key") || lower.contains("phone key rejected") {
      return "终端主机未授权这台 iPhone 的 SSH 公钥，请重新配对"
    }
    if lower.contains("device authentication required") || lower.contains("client certificate") {
      return "中继需要有效的 mTLS 设备证书，请在「设备与身份」中检查终端证书"
    }
    if lower.contains("pairing") {
      if lower.contains("expired") || lower.contains("not found") || lower.contains("consumed")
        || lower.contains("unknown")
      {
        return "配对链接已过期或已使用，请在终端主机上重新生成"
      }
      if lower.contains("invalid") { return "配对凭据无效，请复制完整的配对链接" }
    }
    if lower.contains("fingerprint") || lower.contains("host key") {
      return "SSH 主机指纹不匹配，请核对终端主机后重新配对"
    }
    if lower.contains("host offline") || lower.contains("currently offline")
      || lower.contains("no healthy host tunnel") || lower.contains("waiting for host tunnel")
    {
      return "终端主机离线，请确认主机端 (bluelander agent) 正在运行"
    }
    if lower.contains("tls error") || lower.contains("secure connection") {
      return "安全连接中断"
    }
    if lower.contains("network connection was lost") {
      return "网络连接中断"
    }
    if lower.contains("appears to be offline") {
      return "网络已离线"
    }
    if lower.contains("could not connect to the server") || lower.contains("cannot connect to host") {
      return "暂时无法连接服务器"
    }
    if lower.contains("hostname could not be found") || lower.contains("specified hostname") {
      return "网络域名解析失败"
    }
    return trimmed.isEmpty ? "未知错误" : message
  }
}
