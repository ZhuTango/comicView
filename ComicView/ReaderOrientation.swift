import SwiftUI
import UIKit

@MainActor
final class ComicAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application:UIApplication,handleEventsForBackgroundURLSession identifier:String,completionHandler:@escaping () -> Void) {
        Transfers.shared.finished = completionHandler
        Transfers.shared.connect()
    }
    static var readerOrientations: [String: UIInterfaceOrientationMask] = [:]

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let scene = window?.windowScene else { return .all }
        return Self.readerOrientations[scene.session.persistentIdentifier] ?? .all
    }
}

struct ReaderWindowProbe: UIViewRepresentable {
    var onWindow: (UIWindow?) -> Void

    final class Probe: UIView {
        var onWindow: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindow?(window)
        }
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.onWindow = onWindow
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.onWindow = onWindow }
}

extension UIWindow {
    var readerOrientation: UIInterfaceOrientation {
        guard let scene = windowScene else { return .unknown }
        if #available(iOS 26, *) { return scene.effectiveGeometry.interfaceOrientation }
        return scene.interfaceOrientation
    }

    func updateReaderOrientation(_ mask: UIInterfaceOrientationMask?, request: UIInterfaceOrientationMask?,
                                 onError: ((any Error) -> Void)? = nil) {
        guard let scene = windowScene else { return }
        ComicAppDelegate.readerOrientations[scene.session.persistentIdentifier] = mask
        var controller = rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
        if let request {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: request), errorHandler: onError)
        }
    }
}

extension UIInterfaceOrientation {
    var readerMask: UIInterfaceOrientationMask? {
        switch self {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: nil
        }
    }
}
