import AppKit
import ApplicationServices
import Foundation

let targets = [
    ("Claude Desktop", "com.anthropic.claudefordesktop"),
    ("Codex", "com.openai.codex"),
    ("Cursor", "com.todesktop.230313mzl4w4u92"),
]

func walk(_ element: AXUIElement, depth: Int, nodes: inout Int, found: inout Bool) {
    if depth > 16 || nodes > 400 { return }
    nodes += 1
    var role: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    if (role as? String) == (kAXTextAreaRole as String) { found = true }
    var children: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
       let array = children as? [AXUIElement] {
        for child in array {
            walk(child, depth: depth + 1, nodes: &nodes, found: &found)
        }
    }
}

print("Jarvis AX spike")
print("trusted=\(AXIsProcessTrusted())")
for (name, bundle) in targets {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
    guard let app = apps.first else {
        print("\(name): not running")
        continue
    }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    var found = false
    var nodes = 0
    walk(element, depth: 0, nodes: &nodes, found: &found)
    print("\(name): pid=\(app.processIdentifier) nodes=\(nodes) textArea=\(found)")
}
