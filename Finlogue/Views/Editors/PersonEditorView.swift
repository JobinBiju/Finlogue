//
//  PersonEditorView.swift
//  Finlogue
//
//  Add / edit a person: name, a photo (cropped and compressed) or an
//  avatar colour for their initials.
//

import SwiftUI
import PhotosUI

struct PersonEditorView: View {
    var person: Person?

    @EnvironmentObject private var store: TransactionStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var colorHex = Person.palette[0]
    @FocusState private var nameFocused: Bool

    @State private var photoData: Data?
    @State private var photoChanged = false
    @State private var pickedItem: PhotosPickerItem?
    @State private var imageToCrop: UIImage?
    @State private var showPicker = false

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first }.map(String.init)
        return letters.isEmpty ? "?" : letters.joined().uppercased()
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 8)

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(FinTheme.line)
                .frame(width: 38, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 2)

            HStack {
                Button("Cancel") { dismiss() }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(FinTheme.ink600)
                Spacer()
                Text(person == nil ? "New person" : "Edit person")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(FinTheme.ink)
                Spacer()
                Button("Save") { save() }
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(canSave ? FinTheme.coral : FinTheme.ink400)
                    .disabled(!canSave)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)

            ScrollView {
                VStack(spacing: 24) {
                    avatarPicker
                        .padding(.top, 8)

                    TextField("Name", text: $name)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(FinTheme.ink)
                        .multilineTextAlignment(.center)
                        .focused($nameFocused)
                        .padding(.vertical, 16)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .finCard(radius: 16)

                    if photoData == nil {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Colour")
                            .finSectionLabel()
                            .padding(.leading, 4)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(Person.palette, id: \.self) { hex in
                                let isSelected = hex == colorHex
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(height: 32)
                                    .overlay {
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 13, weight: .bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    .overlay(
                                        Circle().strokeBorder(
                                            FinTheme.ink.opacity(isSelected ? 0.25 : 0), lineWidth: 2
                                        )
                                    )
                                    .onTapGesture {
                                        FinHaptics.selection()
                                        colorHex = hex
                                    }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity)
                        .finCard(radius: 16)
                    }
                    .blurSwapTransition()
                    }
                }
                .animation(FinMotion.surface, value: photoData == nil)
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .background(FinTheme.canvas)
        .fontDesign(.rounded)
        .onAppear(perform: populate)
        .photosPicker(isPresented: $showPicker, selection: $pickedItem, matching: .images)
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    imageToCrop = image
                }
                pickedItem = nil
            }
        }
        .fullScreenCover(item: $imageToCrop) { image in
            AvatarCropView(image: image) { data in
                photoData = data
                photoChanged = true
            }
        }
    }

    // MARK: Avatar

    private var avatarPicker: some View {
        VStack(spacing: 10) {
            Button {
                FinHaptics.tap()
                showPicker = true
            } label: {
                PersonAvatar(photoData: photoData, initials: initials, colorHex: colorHex, size: 88)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(FinTheme.ink)
                            .frame(width: 28, height: 28)
                            .background(FinTheme.paper, in: Circle())
                            .overlay(Circle().strokeBorder(FinTheme.line, lineWidth: 1))
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.pressableIcon)
            .accessibilityLabel(photoData == nil ? "Add photo" : "Change photo")

            if photoData == nil {
                Text("Add a photo")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FinTheme.ink400)
            } else {
                Button {
                    FinHaptics.tap()
                    photoData = nil
                    photoChanged = true
                } label: {
                    Text("Remove photo")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FinTheme.red)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func populate() {
        guard let person else {
            nameFocused = true
            return
        }
        name = person.name
        colorHex = person.colorHex
        photoData = person.photoData
    }

    private func save() {
        let photo: TransactionStore.PhotoChange
        if !photoChanged {
            photo = .keep
        } else if let photoData {
            photo = .set(photoData)
        } else {
            photo = .remove
        }
        store.savePerson(
            person, name: name.trimmingCharacters(in: .whitespaces), colorHex: colorHex, photo: photo
        )
        FinHaptics.success()
        dismiss()
    }
}

extension UIImage: @retroactive Identifiable {
    public var id: ObjectIdentifier { ObjectIdentifier(self) }
}
