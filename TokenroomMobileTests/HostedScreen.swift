import SwiftUI
import UIKit
import XCTest
@testable import TokenroomMobile

@MainActor
final class HostedScreen {
    private let window: UIWindow

    init(_ view: some View) async throws {
        let scene = try await Self.eventually { UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first }
        let windowScene = try XCTUnwrap(scene, "The test host has no window scene")
        window = UIWindow(windowScene: windowScene)
        window.frame = windowScene.coordinateSpace.bounds
        window.rootViewController = UIHostingController(rootView: view
            .environment(\.mobileAllowsExternalEffects, false)
            .environment(\.accessibilityEnabled, true))
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    var elements: [NSObject] {
        var seen: Set<ObjectIdentifier> = []
        var found: [NSObject] = []
        var pending: [NSObject] = [window]
        while let object = pending.popLast() {
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
            found.append(object)
            if let children = object.accessibilityElements {
                pending += children.compactMap { $0 as? NSObject }
            } else {
                let count = object.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    pending += (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
                }
            }
            if let view = object as? UIView { pending += view.subviews }
        }
        return found
    }

    var labels: [String] { elements.compactMap(\.accessibilityLabel).filter { !$0.isEmpty } }

    func tiles(_ names: [String]) -> [String] {
        elements.filter { ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier?.hasPrefix("tokenroom.tile.") == true }
            .sorted { ($0.accessibilityFrame.minY, $0.accessibilityFrame.minX) < ($1.accessibilityFrame.minY, $1.accessibilityFrame.minX) }
            .compactMap { tile in names.first { tile.accessibilityLabel?.contains($0) == true } }
    }

    func shows(_ label: String, within seconds: Double = 5) async throws -> Bool {
        try await Self.eventually(within: seconds) { self.labels.contains(label) ? true : nil } ?? false
    }

    func press(_ label: String) async throws {
        let button = try await Self.eventually { self.elements.last { $0.accessibilityLabel?.hasPrefix(label) == true && $0.accessibilityTraits.contains(.button) } }
        let found = try XCTUnwrap(button, "No button named \(label) in \(labels)")
        if !found.accessibilityActivate() { (found as? UIControl)?.sendActions(for: .touchUpInside) }
    }

    static func eventually<Value>(within seconds: Double = 5, _ read: () -> Value?) async throws -> Value? {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while true {
            if let value = read() { return value }
            guard ContinuousClock.now < deadline else { return nil }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
