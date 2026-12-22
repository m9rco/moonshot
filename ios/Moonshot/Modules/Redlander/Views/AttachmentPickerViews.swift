import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Utilities for loading images from PhotosPicker / clipboard and arbitrary files from `.fileImporter`.
enum AttachmentLoader {
    static let maxFileBytes = 8 * 1024 * 1024
    /// Raw bytes allowed across all attachments of one message. Base64 inflates
    /// this by 4/3, which keeps the request under the 12 MiB E2E frame limit.
    static let maxTotalBytes = 8 * 1024 * 1024
    static let maxImageDimension: CGFloat = 2048

    static func attachmentError(_ message: String, code: Int) -> NSError {
        NSError(domain: "RedlanderAttachment", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// A user-facing message when the attachments exceed the per-message budget, else nil.
    static func budgetError(for attachments: [PendingAttachment]) -> String? {
        let total = attachments.reduce(0) { $0 + $1.data.count }
        guard total > maxTotalBytes else { return nil }
        return "附件总大小 \(sizeText(total)) 超过每条消息 \(sizeText(maxTotalBytes)) 的上限，请移除部分附件后再发送。"
    }

    /// Appends `file` only if the running total stays within the per-message budget.
    static func append(_ file: PendingAttachment, to files: inout [PendingAttachment]) throws {
        let total = files.reduce(0) { $0 + $1.data.count } + file.data.count
        guard total <= maxTotalBytes else {
            throw attachmentError(
                "添加「\(file.filename)」后附件总大小为 \(sizeText(total))，超过每条消息 \(sizeText(maxTotalBytes)) 的上限。",
                code: 3
            )
        }
        files.append(file)
    }

    static func fromUIImage(_ image: UIImage, filename: String = "image.jpg") -> PendingAttachment? {
        let resized = resizeIfNeeded(image, maxDimension: maxImageDimension)
        guard let jpeg = resized.jpegData(compressionQuality: 0.84) else { return nil }
        return PendingAttachment(
            filename: filename,
            mimeType: "image/jpeg",
            data: jpeg,
            thumbnail: resized
        )
    }

    static func fromPhotosItem(_ item: PhotosPickerItem, index: Int) async throws -> PendingAttachment? {
        let ts = Int(Date().timeIntervalSince1970)
        // Videos arrive as a file so the size can be checked before anything is read into memory.
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }),
           let movie = try await item.loadTransferable(type: PickedMovie.self)
        {
            defer { try? FileManager.default.removeItem(at: movie.url) }
            let ext = movie.url.pathExtension.isEmpty ? "mp4" : movie.url.pathExtension.lowercased()
            let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? (ext == "mov" ? "video/quicktime" : "video/mp4")
            return try await Task.detached(priority: .userInitiated) {
                let data = try Data(contentsOf: movie.url)
                return PendingAttachment(
                    filename: "media-\(ts)-\(index).\(ext)",
                    mimeType: mime,
                    data: data,
                    thumbnail: videoThumbnail(at: movie.url)
                )
            }.value
        }
        guard let raw = try await item.loadTransferable(type: Data.self), !raw.isEmpty else {
            return nil
        }
        let ut = item.supportedContentTypes.first
        return try await Task.detached(priority: .userInitiated) { () throws -> PendingAttachment? in
            if let img = ImageDownsampler.image(data: raw, maxPixel: maxImageDimension) {
                return fromUIImage(img, filename: "photo-\(ts)-\(index).jpg")
            }
            guard raw.count <= maxFileBytes else {
                throw attachmentError(
                    "所选视频或文件 \(sizeText(raw.count)) 超过单个附件 8 MB 的上限。",
                    code: 2
                )
            }
            let ext = ut?.preferredFilenameExtension ?? "mp4"
            let mime = ut?.preferredMIMEType ?? (ext == "mov" ? "video/quicktime" : "video/mp4")
            let thumb: UIImage? = mime.hasPrefix("video/") ? videoThumbnail(from: raw, ext: ext) : nil
            return PendingAttachment(
                filename: "media-\(ts)-\(index).\(ext)",
                mimeType: mime,
                data: raw,
                thumbnail: thumb
            )
        }.value
    }

    static func videoThumbnail(from data: Data, ext: String) -> UIImage? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("thumb-\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? data.write(to: tmp)) != nil else { return nil }
        return videoThumbnail(at: tmp)
    }

    static func videoThumbnail(at url: URL) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 240)
        guard let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }

    /// Checks the size from file metadata first, then reads and builds the
    /// thumbnail off the main thread.
    static func fromFileURL(_ url: URL) async throws -> PendingAttachment {
        try await Task.detached(priority: .userInitiated) { try loadFile(url) }.value
    }

    private static func loadFile(_ url: URL) throws -> PendingAttachment {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let tooLarge = attachmentError("「\(url.lastPathComponent)」超过单个附件 8 MB 的上限。", code: 1)
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxFileBytes {
            throw tooLarge
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maxFileBytes else { throw tooLarge }
        let filename = url.lastPathComponent.isEmpty ? "file.bin" : url.lastPathComponent
        let utType = UTType(filenameExtension: url.pathExtension)
        let mime = utType?.preferredMIMEType ?? "application/octet-stream"
        let thumb: UIImage? = if mime.hasPrefix("image/") {
            ImageDownsampler.image(data: data, maxPixel: 240)
        } else if mime.hasPrefix("video/") {
            videoThumbnail(at: url)
        } else {
            nil
        }
        return PendingAttachment(
            filename: filename,
            mimeType: mime,
            data: data,
            thumbnail: thumb
        )
    }

    private static func resizeIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let newSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

/// A picked video copied to a temporary file. The size is checked before the
/// copy, so an oversized clip is rejected without being read into memory.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let source = received.file
            if let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > AttachmentLoader.maxFileBytes {
                throw AttachmentLoader.attachmentError(
                    "所选视频 \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) 超过单个附件 8 MB 的上限。",
                    code: 2
                )
            }
            let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("picked-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: source, to: destination)
            return PickedMovie(url: destination)
        }
    }
}

/// Horizontal preview strip of staged files/images above the composer or inside NewSessionSheet.
struct AttachmentPreviewStrip: View {
    let attachments: [PendingAttachment]
    let onRemove: (PendingAttachment) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { att in
                    HStack(spacing: 7) {
                        if let thumb = att.thumbnail {
                            ZStack {
                                Image(uiImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 34, height: 34)
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                if att.mimeType.lowercased().hasPrefix("video/") {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(4)
                                        .background(.black.opacity(0.55), in: Circle())
                                }
                            }
                        } else {
                            Image(systemName: iconName(for: att))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 34, height: 34)
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(att.filename)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .frame(maxWidth: 130, alignment: .leading)
                            Text(att.sizeLabel)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            Haptics.impact(.light)
                            onRemove(att)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 8)
                    .padding(.vertical, 5)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 11))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func iconName(for att: PendingAttachment) -> String {
        let lower = att.filename.lowercased()
        if lower.hasSuffix(".pdf") { return "doc.richtext.fill" }
        if lower.hasSuffix(".json") || lower.hasSuffix(".yaml") || lower.hasSuffix(".toml") || lower.hasSuffix(".xml") {
            return "curlybraces.square.fill"
        }
        if lower.hasSuffix(".swift") || lower.hasSuffix(".rs") || lower.hasSuffix(".py")
            || lower.hasSuffix(".ts") || lower.hasSuffix(".js") || lower.hasSuffix(".go")
        {
            return "chevron.left.forwardslash.chevron.right"
        }
        if lower.hasSuffix(".md") || lower.hasSuffix(".txt") || lower.hasSuffix(".log") || lower.hasSuffix(".csv") {
            return "doc.text.fill"
        }
        if lower.hasSuffix(".zip") || lower.hasSuffix(".tar") || lower.hasSuffix(".gz") {
            return "doc.zipper"
        }
        return "doc.fill"
    }
}
