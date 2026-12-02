import SwiftUI
import UIKit

struct FullChapterReaderView: View {
    let strips: [TranslatedChapterStrip]
    let chapterTitle: String
    let onClose: () -> Void

    @State private var showChrome: Bool = true
    @State private var showOriginal: Bool = false
    @State private var showTranscriptSheet: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var saveToast: String?

    private var totalBubbles: Int {
        strips.reduce(0) { $0 + $1.bubbleCount }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(strips) { strip in
                        Image(uiImage: showOriginal ? strip.originalImage : strip.translatedImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity)
                    }
                }
                .scaleEffect(zoomScale)
            }
            .gesture(
                MagnifyGesture()
                    .onChanged { val in
                        zoomScale = max(1.0, min(3.2, lastZoomScale * val.magnification))
                    }
                    .onEnded { _ in
                        lastZoomScale = zoomScale
                    }
            )
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showChrome.toggle()
                }
            }

            if showChrome {
                VStack {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }

            if let saveToast {
                VStack {
                    Spacer()
                    Text(saveToast)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .adaptiveGlassCapsule(interactive: false)
                        .padding(.bottom, 84)
                }
            }
        }
        .sheet(isPresented: $showTranscriptSheet) {
            NavigationStack {
                List {
                    ForEach(strips) { strip in
                        if !strip.pairs.isEmpty {
                            Section("Đoạn #\(strip.index + 1) (\(strip.pairs.count) thoại)") {
                                ForEach(Array(strip.pairs.enumerated()), id: \.offset) { _, p in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(p.original)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(p.translated)
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                    }
                }
                .navigationTitle("Toàn bộ lời thoại (\(totalBubbles))")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Đóng") { showTranscriptSheet = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var topBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 10) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 36, height: 36)
                        .adaptiveGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 1) {
                    Text(chapterTitle)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Text("\(strips.count) dải ghép · \(totalBubbles) khung thoại")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .adaptiveGlassCapsule(interactive: false)

                Spacer()

                Button {
                    saveAllStripsToPhotos()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 14.5, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .adaptiveGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
        }
    }

    private var bottomBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: showOriginal ? "eye.fill" : "eye")
                        .font(.system(size: 13))
                    Text(showOriginal ? "Đang xem ảnh gốc" : "Giữ để xem gốc")
                        .font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .adaptiveGlassCapsule(tint: showOriginal ? Color.orange : nil, interactive: true)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in showOriginal = true }
                        .onEnded { _ in showOriginal = false }
                )

                Button {
                    showTranscriptSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 13))
                        Text("Xem lời thoại")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                }
                .buttonStyle(.plain)

                if zoomScale > 1.05 {
                    Button {
                        withAnimation(.spring()) {
                            zoomScale = 1.0
                            lastZoomScale = 1.0
                        }
                    } label: {
                        Text("1x")
                            .font(.caption.bold())
                            .frame(width: 36, height: 42)
                            .adaptiveGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 16)
        }
    }

    private func saveAllStripsToPhotos() {
        for strip in strips {
            UIImageWriteToSavedPhotosAlbum(strip.translatedImage, nil, nil, nil)
        }
        saveToast = "Đã lưu \(strips.count) ảnh đã dịch vào Ảnh"
        Task {
            try? await Task.sleep(for: .seconds(3))
            saveToast = nil
        }
    }
}

#Preview("Đọc toàn chương") {
    let makeSampleStrip: (Int, UIColor, String, String) -> TranslatedChapterStrip = { idx, bg, orig, trans in
        let size = CGSize(width: 390, height: 520)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let render: (String) -> UIImage = { caption in
            UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                bg.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                let bubbleRect = CGRect(x: 45, y: 120, width: 300, height: 150)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: bubbleRect).fill()
                UIColor.black.setStroke()
                let stroke = UIBezierPath(ovalIn: bubbleRect)
                stroke.lineWidth = 3
                stroke.stroke()
                let p = NSMutableParagraphStyle()
                p.alignment = .center
                NSAttributedString(
                    string: caption,
                    attributes: [
                        .font: UIFont.boldSystemFont(ofSize: 22),
                        .foregroundColor: UIColor.black,
                        .paragraphStyle: p,
                    ]
                ).draw(in: bubbleRect.insetBy(dx: 24, dy: 44))
            }
        }
        return TranslatedChapterStrip(
            index: idx,
            originalImage: render(orig),
            translatedImage: render(trans),
            bubbleCount: 1,
            pairs: [TranslatedBubblePair(original: orig, translated: trans)]
        )
    }

    FullChapterReaderView(
        strips: [
            makeSampleStrip(0, UIColor(red: 0.14, green: 0.22, blue: 0.36, alpha: 1), "それは本当ですか！？", "CHUYỆN ĐÓ LÀ THẬT SAO?!"),
            makeSampleStrip(1, UIColor(red: 0.22, green: 0.16, blue: 0.30, alpha: 1), "絶対に許さない！", "KHÔNG ĐỜI NÀO THA THỨ!"),
        ],
        chapterTitle: "Chapter 12 — Preview",
        onClose: {}
    )
    .preferredColorScheme(.dark)
}
