import Contacts
import ContactsUI
import SwiftUI

struct ContactPicker: UIViewControllerRepresentable {
    enum Outcome: Equatable {
        case selectedName(String)
        case missingName
        case cancelled
    }

    var isPresented = false
    var completion: (Outcome) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ presenter: UIViewController, context: Context) {
        context.coordinator.completion = completion
        if isPresented { context.coordinator.present(from: presenter) }
    }

    final class Coordinator: NSObject, CNContactPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var completion: (Outcome) -> Void
        private weak var activePicker: CNContactPickerViewController?
        private var finishing = false

        init(completion: @escaping (Outcome) -> Void) {
            self.completion = completion
        }

        func present(from presenter: UIViewController) {
            guard activePicker == nil, presenter.viewIfLoaded?.window != nil else { return }
            // Contacts manages its own dismissal. Give it a separate UIKit presentation.
            let picker = CNContactPickerViewController()
            picker.predicateForSelectionOfContact = NSPredicate(value: true)
            picker.delegate = self
            picker.presentationController?.delegate = self
            activePicker = picker
            presenter.present(picker, animated: true)
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            finish(.cancelled, from: picker)
        }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            finish(Self.displayName(for: contact).map(Outcome.selectedName) ?? .missingName, from: picker)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard let picker = presentationController.presentedViewController as? CNContactPickerViewController else { return }
            finish(.cancelled, from: picker)
        }

        private func finish(_ outcome: Outcome, from picker: CNContactPickerViewController) {
            guard !finishing else { return }
            finishing = true
            let deliver = {
                self.activePicker = nil
                self.finishing = false
                self.completion(outcome)
            }
            if let transition = picker.transitionCoordinator, picker.isBeingDismissed {
                transition.animate(alongsideTransition: nil) { _ in deliver() }
            } else if picker.presentingViewController != nil {
                picker.dismiss(animated: true, completion: deliver)
            } else {
                deliver()
            }
        }

        private static func displayName(for contact: CNContact) -> String? {
            func namePart(_ key: String, _ property: KeyPath<CNContact, String>) -> String? {
                guard contact.isKeyAvailable(key) else { return nil }
                let value = contact[keyPath: property].trimmingCharacters(in: .whitespacesAndNewlines)
                guard value.contains(where: \.isLetter), !value.contains("@") else { return nil }
                return value
            }

            // Format personal name fields without the Contacts display fallback for unnamed cards.
            var name = PersonNameComponents()
            name.givenName = namePart(CNContactGivenNameKey, \.givenName)
            name.middleName = namePart(CNContactMiddleNameKey, \.middleName)
            name.familyName = namePart(CNContactFamilyNameKey, \.familyName)
            guard name.givenName != nil || name.middleName != nil || name.familyName != nil else {
                return namePart(CNContactNicknameKey, \.nickname)
            }
            name.namePrefix = namePart(CNContactNamePrefixKey, \.namePrefix)
            name.nameSuffix = namePart(CNContactNameSuffixKey, \.nameSuffix)

            let formatter = PersonNameComponentsFormatter()
            formatter.style = .long
            let formatted = formatter.string(from: name).trimmingCharacters(in: .whitespacesAndNewlines)
            return formatted.isEmpty ? nil : formatted
        }
    }
}
