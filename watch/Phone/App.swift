import SwiftUI

// A watch app has to arrive inside an iPhone app. This one only says so.
@main
struct PhoneApp: App {
    var body: some Scene {
        WindowGroup {
            Text("Open Wrist Test on your Apple Watch.").padding()
        }
    }
}
