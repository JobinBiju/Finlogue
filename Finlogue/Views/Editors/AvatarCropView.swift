//
//  AvatarCropView.swift
//  Finlogue
//
//  Crop a picked photo to a circle: drag to move, pinch to zoom, then
//  "Choose" hands back the compressed square (see `AvatarPhoto`).
//

import SwiftUI
import UIKit

struct AvatarCropView: View {
    let image: UIImage
    let onChoose: (Data) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var scaleAtGestureStart: CGFloat = 1
    @State private var offsetAtGestureStart: CGSize = .zero

    private let viewport: CGFloat = 300

    /// The cover hides the status bar, so the layout reports no top inset;
    /// read the window's so the header clears the Dynamic Island.
    private var topInset: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow }?.safeAreaInsets.top ?? 20
    }

    /// Scale that makes the image just cover the viewport at `scale == 1`.
    private var fillScale: CGFloat {
        max(viewport / image.size.width, viewport / image.size.height)
    }

    private var displayedSize: CGSize {
        CGSize(width: image.size.width * fillScale * scale,
               height: image.size.height * fillScale * scale)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") { dismiss() }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(FinTheme.cream.opacity(0.8))
                Spacer()
                Text("Move and scale")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(FinTheme.cream)
                Spacer()
                Button("Choose") { choose() }
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(FinTheme.coral)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.top, max(topInset, 20) + 8)

            Spacer()

            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: displayedSize.width, height: displayedSize.height)
                    .offset(offset)
                    .frame(width: viewport, height: viewport)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(drag.simultaneously(with: magnify))

                // Everything outside the circle is dimmed, without blocking
                // the gestures underneath.
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: viewport, height: viewport)
                    .mask {
                        Rectangle()
                            .overlay(Circle().blendMode(.destinationOut))
                            .compositingGroup()
                    }
                    .allowsHitTesting(false)
                Circle()
                    .strokeBorder(FinTheme.cream.opacity(0.6), lineWidth: 1)
                    .frame(width: viewport, height: viewport)
                    .allowsHitTesting(false)
            }

            Spacer()

            Text("Pinch to zoom, drag to move")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FinTheme.cream.opacity(0.6))
                .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea()
        .fontDesign(.rounded)
        .onAppear { clamp() }
    }

    // MARK: Gestures

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(
                    width: offsetAtGestureStart.width + value.translation.width,
                    height: offsetAtGestureStart.height + value.translation.height
                )
                clamp(animated: false)
            }
            .onEnded { _ in
                offsetAtGestureStart = offset
            }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(max(scaleAtGestureStart * value.magnification, 1), 5)
                clamp(animated: false)
            }
            .onEnded { _ in
                scaleAtGestureStart = scale
                offsetAtGestureStart = offset
            }
    }

    /// Keeps the image covering the whole viewport.
    private func clamp(animated: Bool = true) {
        let maxX = max((displayedSize.width - viewport) / 2, 0)
        let maxY = max((displayedSize.height - viewport) / 2, 0)
        let clamped = CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
        if animated {
            withAnimation(FinMotion.surface) { offset = clamped }
        } else {
            offset = clamped
        }
        offsetAtGestureStart = clamped
    }

    // MARK: Output

    private func choose() {
        let pointsPerPixel = 1 / (fillScale * scale)
        let side = viewport * pointsPerPixel
        let origin = CGPoint(
            x: (displayedSize.width / 2 - viewport / 2 - offset.width) * pointsPerPixel,
            y: (displayedSize.height / 2 - viewport / 2 - offset.height) * pointsPerPixel
        )
        let rect = CGRect(origin: origin, size: CGSize(width: side, height: side))
        guard let data = AvatarPhoto.encode(image, cropping: rect) else { return }
        FinHaptics.success()
        onChoose(data)
        dismiss()
    }
}
