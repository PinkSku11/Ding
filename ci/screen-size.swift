// Sets the main screen to 1024x768, the size the tests expect. The Intel build machines start with a bigger one.
import CoreGraphics
import Foundation

let display = CGMainDisplayID()
let modes = CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? []
print("Screen: \(CGDisplayPixelsWide(display))x\(CGDisplayPixelsHigh(display)); it can also be",
      Set(modes.map { "\($0.width)x\($0.height)" }).sorted().joined(separator: ", "))
guard let mode = modes.first(where: { $0.width == 1024 && $0.height == 768 }) else {
    print("1024x768 isn't one of them")
    exit(1)
}
var change: CGDisplayConfigRef?
CGBeginDisplayConfiguration(&change)
CGConfigureDisplayWithDisplayMode(change, display, mode, nil)
let result = CGCompleteDisplayConfiguration(change, .forSession)
sleep(2)
print("Now \(CGDisplayPixelsWide(display))x\(CGDisplayPixelsHigh(display)) (\(result.rawValue))")
exit(CGDisplayPixelsWide(display) == 1024 ? 0 : 1)
