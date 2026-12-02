import SwiftUI

struct ExtractedImagesSheetView: View {
    let images: [ExtractedWebImage]
    let onOpenCleanReader: () -> Void
    let onRescan: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Đã lọc bỏ Header, Nav, Footer, bình luận và banner dẹt. Khi dịch, app chụp vùng truyện ở giữa này (không dính thanh tiêu đề).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if images.isEmpty {
                    Section {
                        Text("Chưa phát hiện ảnh truyện ở giữa trang này. Hãy cuộn trang xuống để ảnh tải xong rồi bấm Quét lại.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    }
                } else {
                    Section("Ảnh truyện phần giữa (\(images.count))") {
                        ForEach(images) { item in
                            HStack(spacing: 10) {
                                Text("#\(item.index)")
                                    .font(.caption.bold())
                                    .frame(width: 32, height: 32)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Ảnh \(item.index) (\(item.width)×\(item.height))")
                                        .font(.subheadline.weight(.semibold))
                                    Text(item.url)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }

                    Section {
                        Button {
                            dismiss()
                            onOpenCleanReader()
                        } label: {
                            Label("Xem ở chế độ chỉ ảnh giữa", systemImage: "crop")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .navigationTitle("Ảnh giữa trang (\(images.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onRescan()
                        dismiss()
                    } label: {
                        Label("Quét lại", systemImage: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
