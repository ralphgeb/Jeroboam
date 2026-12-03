import SwiftUI

/// A picture chosen for the profile, waiting to be cropped.
struct CropItem: Identifiable { let id = UUID(); let image: UIImage }

/// Crop a profile picture to a square (owner, 2 Dec 2026): drag to move, pinch to zoom; the square always stays covered.
struct SquareCropView: View {
    let image: UIImage
    let onDone: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var side: CGFloat = 300

    /// Points per image point at zoom 1: the picture's short side fills the square.
    private var base: CGFloat { side / max(1, min(image.size.width, image.size.height)) }
    private var shown: CGSize { CGSize(width: image.size.width * base * zoom, height: image.size.height * base * zoom) }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let s = max(100, min(geo.size.width, geo.size.height) - 32)
                // the picture sits in an overlay so zooming never changes the layout: the dimmed frame and the square stay put
                // (owner, 3 Dec: the borders grew with the picture)
                Color.black
                    .frame(width: geo.size.width, height: geo.size.height)
                    .overlay {
                        Image(uiImage: image).resizable()
                            .frame(width: shown.width, height: shown.height)
                            .offset(offset)
                    }
                    .clipped()
                    .overlay {
                        ZStack {
                            // everything outside the square is dimmed
                            Path { p in
                                p.addRect(CGRect(origin: .zero, size: geo.size))
                                p.addRect(CGRect(x: (geo.size.width - s) / 2, y: (geo.size.height - s) / 2, width: s, height: s))
                            }
                            .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                            Rectangle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5).frame(width: s, height: s)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                    }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { v in
                            offset = clamp(CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height))
                        }
                        .onEnded { _ in lastOffset = offset }
                        .simultaneously(with: MagnifyGesture()
                            .onChanged { v in
                                zoom = min(5, max(1, lastZoom * v.magnification))
                                offset = clamp(offset)
                            }
                            .onEnded { _ in lastZoom = zoom; lastOffset = offset })
                )
                .onAppear { side = s }
                .onChange(of: s) { _, n in side = n; offset = clamp(offset); lastOffset = offset }
            }
            .ignoresSafeArea(edges: .bottom)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Move and scale").navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Choose") { onDone(cropped()); dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }

    /// Keeps the picture covering the whole square.
    private func clamp(_ o: CGSize) -> CGSize {
        let mx = max(0, (shown.width - side) / 2), my = max(0, (shown.height - side) / 2)
        return CGSize(width: min(mx, max(-mx, o.width)), height: min(my, max(-my, o.height)))
    }

    /// The square as a 512 px picture.
    private func cropped() -> UIImage {
        let out: CGFloat = 512
        let k = out / side
        let w = shown.width * k, h = shown.height * k
        let x = out / 2 + offset.width * k - w / 2, y = out / 2 + offset.height * k - h / 2
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: out, height: out), format: fmt).image { _ in
            image.draw(in: CGRect(x: x, y: y, width: w, height: h))
        }
    }
}
