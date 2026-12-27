import SwiftUI
import UIKit

extension View {
    /// Attach once on the stable root of the same scene as the nested editors.
    @MainActor func workspacePhotoHost(_ session: WorkspacePhotoSession) -> some View {
        background {
            WorkspacePhotoBridge(session: session)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct WorkspacePhotoBridge: UIViewRepresentable {
    let session: WorkspacePhotoSession

    func makeUIView(context: Context) -> WorkspacePhotoAnchor {
        let anchor = WorkspacePhotoAnchor()
        anchor.bind(session)
        return anchor
    }

    func updateUIView(_ uiView: WorkspacePhotoAnchor, context: Context) {
        uiView.bind(session)
    }

    static func dismantleUIView(_ uiView: WorkspacePhotoAnchor, coordinator: Void) {
        uiView.bind(nil)
    }
}

@MainActor final class WorkspacePhotoAnchor: UIView {
    private weak var session: WorkspacePhotoSession?
    private weak var sceneWindow: UIWindow?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // A full-screen cover can temporarily remove the underlying view.
        if let window { sceneWindow = window }
    }

    func bind(_ value: WorkspacePhotoSession?) {
        guard session !== value else { return }
        session?.detach(self)
        session = value
        value?.attach(self)
    }

    var presenter: UIViewController? {
        guard let window = sceneWindow, !window.isHidden, window.isKeyWindow,
              window.windowScene?.activationState == .foregroundActive,
              var current = window.rootViewController else { return nil }
        while let next = current.presentedViewController {
            guard !next.isBeingDismissed else { return nil }
            current = next
        }
        guard !current.isBeingPresented, !current.isBeingDismissed,
              !(current is UIAlertController), current.viewIfLoaded?.window === window else { return nil }
        return current
    }
}

@MainActor final class WorkspacePhotoController: UIHostingController<WorkspacePhotoSheet> {
    var closed: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { closed?() }
    }
}
