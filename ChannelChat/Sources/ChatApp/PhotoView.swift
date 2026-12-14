import SwiftUI

struct ChatImage: View {
    @Bindable var model: ChatModel
    let path: String
    let full: Bool

    var body: some View {
        Group {
            switch model.images[model.imageKey(path: path, full: full)] {
            case .loaded(let data):
                if let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else { failure(.invalidResponse) }
            case .failed(let reason): failure(reason)
            default: ProgressView("image.loading").padding(24)
            }
        }
        .task(id: model.hasNetworkPath) { model.loadImage(path: path, full: full, retry: model.hasNetworkPath) }
    }

    private func failure(_ reason: ChatFailure) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
            Text(full && (reason == .offline || reason == .connection) ? "image.needsInternet" : "image.error")
            Button("retry") { model.loadImage(path: path, full: full, retry: true) }
                .buttonStyle(.bordered)
        }
        .padding().accessibilityIdentifier("imageError")
    }
}

struct PhotoView: View {
    @Bindable var model: ChatModel
    let selection: PhotoSelection

    var body: some View {
        NavigationStack {
            Group {
                if case .loaded(let data) = model.images[model.imageKey(path: selection.path, full: true)],
                   let image = UIImage(data: data) {
                    ZoomablePhoto(image: image)
                } else {
                    ChatImage(model: model, path: selection.path, full: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("image.title").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("close") { model.photo = nil }.accessibilityIdentifier("closeImage")
                }
            }
        }
        .accessibilityIdentifier("photoViewer")
    }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> PhotoScrollView {
        let view = PhotoScrollView()
        view.delegate = context.coordinator
        view.addSubview(view.imageView)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)
        return view
    }

    func updateUIView(_ view: PhotoScrollView, context: Context) {
        if view.imageView.image?.size != image.size { view.resetLayout() }
        view.imageView.image = image
        view.setNeedsLayout()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? PhotoScrollView)?.imageView }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { (scrollView as? PhotoScrollView)?.centerImage() }
        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? PhotoScrollView else { return }
            if view.zoomScale > view.minimumZoomScale * 1.1 {
                view.setZoomScale(view.minimumZoomScale, animated: true)
            } else {
                let point = gesture.location(in: view.imageView)
                let scale = view.minimumZoomScale * 2
                let size = CGSize(width: view.bounds.width / scale, height: view.bounds.height / scale)
                view.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                     width: size.width, height: size.height), animated: true)
            }
        }
    }
}

private final class PhotoScrollView: UIScrollView {
    let imageView = UIImageView()
    private var previousSize = CGSize.zero
    private var reframing = false

    func resetLayout() { previousSize = .zero }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !reframing, let image = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
        guard previousSize != bounds.size else { return }
        reframing = true
        defer { reframing = false }
        let relativeScale = previousSize == .zero ? 1 : zoomScale / minimumZoomScale
        let center = previousSize == .zero ? CGPoint(x: 0.5, y: 0.5) :
            CGPoint(x: (contentOffset.x + previousSize.width / 2) / max(1, contentSize.width),
                    y: (contentOffset.y + previousSize.height / 2) / max(1, contentSize.height))
        previousSize = bounds.size
        maximumZoomScale = max(1, maximumZoomScale)
        minimumZoomScale = min(1, minimumZoomScale)
        setZoomScale(1, animated: false)
        imageView.frame = CGRect(origin: .zero, size: image.size)
        contentSize = image.size
        let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
        maximumZoomScale = max(1, fit * 5)
        minimumZoomScale = fit
        maximumZoomScale = fit * 5
        setZoomScale(max(minimumZoomScale, min(maximumZoomScale, minimumZoomScale * relativeScale)), animated: false)
        centerImage()
        let x = contentSize.width * center.x - bounds.width / 2
        let y = contentSize.height * center.y - bounds.height / 2
        setContentOffset(CGPoint(x: max(-contentInset.left, min(x, contentSize.width - bounds.width + contentInset.right)),
                                 y: max(-contentInset.top, min(y, contentSize.height - bounds.height + contentInset.bottom))), animated: false)
    }

    func centerImage() {
        let horizontal = max(0, (bounds.width - contentSize.width) / 2)
        let vertical = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }
}
