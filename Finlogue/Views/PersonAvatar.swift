//
//  PersonAvatar.swift
//  Finlogue
//
//  The one way a person is drawn: their photo in a circle, or coloured
//  initials when they have none. Every size derives from `size` so the
//  18pt row badge and the 80pt editor preview stay in proportion.
//

import SwiftUI
import UIKit

struct PersonAvatar: View {
    let photoData: Data?
    let initials: String
    let colorHex: String
    var size: CGFloat = 34

    init(person: Person, size: CGFloat = 34) {
        self.photoData = person.photoData
        self.initials = person.initials
        self.colorHex = person.colorHex
        self.size = size
    }

    init(photoData: Data?, initials: String, colorHex: String, size: CGFloat = 34) {
        self.photoData = photoData
        self.initials = initials
        self.colorHex = colorHex
        self.size = size
    }

    var body: some View {
        Group {
            if let photoData, let image = UIImage(data: photoData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                    .frame(width: size, height: size)
                    .background(Color(hex: colorHex))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// Avatar photos are stored small: a square crop, downscaled and JPEG
/// compressed, so a person costs tens of kilobytes rather than a full photo.
enum AvatarPhoto {
    static let side: CGFloat = 320

    /// Renders the image's centre square as a `side`×`side` JPEG. Drawing
    /// through a renderer bakes in EXIF orientation. The system picker's
    /// edited image is already square, so the centre crop is a no-op there.
    static func encode(_ image: UIImage) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let square = min(image.size.width, image.size.height)
        let scale = side / square
        let output = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            .image { _ in
                let drawRect = CGRect(
                    x: -(image.size.width - square) / 2 * scale,
                    y: -(image.size.height - square) / 2 * scale,
                    width: image.size.width * scale, height: image.size.height * scale
                )
                image.draw(in: drawRect)
            }
        return output.jpegData(compressionQuality: 0.82)
    }
}
