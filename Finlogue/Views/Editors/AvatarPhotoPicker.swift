//
//  AvatarPhotoPicker.swift
//  Finlogue
//
//  The system photo picker with its built-in "Move and Scale" square crop
//  (`UIImagePickerController` with `allowsEditing`). The edited square is
//  then downscaled and compressed by `AvatarPhoto`.
//

import SwiftUI
import UIKit

struct AvatarPhotoPicker: UIViewControllerRepresentable {
    let onPick: (Data) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.allowsEditing = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: AvatarPhotoPicker

        init(_ parent: AvatarPhotoPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage
            if let image, let data = AvatarPhoto.encode(image) {
                FinHaptics.success()
                parent.onPick(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
